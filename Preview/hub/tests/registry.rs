//! The real Hub registration and PostgreSQL with loopback object storage.
use axum::{
    body::{to_bytes, Body, Bytes},
    extract::Path,
    http::{HeaderMap, Request, StatusCode},
    routing::put,
    Router,
};
use b4hub_db::{devices, orgs, settings, Db};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use std::sync::{
    atomic::{AtomicBool, AtomicUsize, Ordering},
    Arc,
};
use std::time::Duration;
use tokio::{net::TcpListener, sync::Notify};
use tower::ServiceExt;
use url::Url;
use uuid::Uuid;

const TOKEN: &str = "local-storage-test-only-0123456789";

#[derive(Default)]
struct Store {
    puts: AtomicUsize,
    fail: AtomicBool,
    block: AtomicBool,
    entered: Notify,
    release: Notify,
}

struct Test {
    admin: Db,
    app: Db,
    device: devices::Enrolled,
    id: Uuid,
    store: Arc<Store>,
    router: Router,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Test {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn enroll(admin: &Db, app: &Db, org: &str, name: &str, platform: &str) -> devices::Enrolled {
    let seeded = orgs::seed(admin, org, org, name, name, &format!("{name}@example.test"))
        .await
        .unwrap();
    let code = devices::create_enrollment_code(
        admin,
        seeded.org_id,
        seeded.user_id,
        Duration::from_secs(120),
    )
    .await
    .unwrap();
    devices::redeem(app, &code, "Fixture", platform)
        .await
        .unwrap()
}

impl Test {
    async fn new(pool: PgPool) -> Self {
        let mut admin_url = Url::parse(&std::env::var("DATABASE_URL").unwrap()).unwrap();
        // Hub migration also configures a cluster-wide login. Run only on
        // the disposable local test cluster or the CI container.
        assert!(matches!(
            admin_url.host_str(),
            Some("localhost" | "127.0.0.1")
        ));
        assert!(admin_url.query().is_none());
        admin_url.set_path(pool.connect_options().get_database().unwrap());
        let mut app_url = admin_url.clone();
        app_url.set_username("b4hub_app").unwrap();
        app_url.set_password(Some("pw-test")).unwrap();
        b4hub_db::migrate::run(admin_url.as_str(), app_url.as_str())
            .await
            .unwrap();
        sqlx::raw_sql(include_str!("../schema.sql"))
            .execute(&pool)
            .await
            .unwrap();
        let admin = Db { pool };
        let app = Db::connect(app_url.as_str()).await.unwrap();
        let device = enroll(&admin, &app, "fixture", "user", "macos").await;
        let id = Uuid::new_v4();
        let prefix = format!("{}/{}/{id}/", device.org_id, device.user_id);
        let store = Arc::new(Store::default());
        let storage = store.clone();
        let stub = Router::new().route(
            "/v1/objects/{*file}",
            put(
                move |Path(path): Path<String>, h: HeaderMap, bytes: Bytes| async move {
                    assert_eq!(path, format!("{prefix}{:x}", Sha256::digest(&bytes)));
                    assert_eq!(h["authorization"], format!("Bearer {TOKEN}"));
                    storage.puts.fetch_add(1, Ordering::SeqCst);
                    if storage.block.swap(false, Ordering::SeqCst) {
                        storage.entered.notify_one();
                        storage.release.notified().await;
                    }
                    if storage.fail.load(Ordering::SeqCst) {
                        StatusCode::INTERNAL_SERVER_ERROR
                    } else {
                        StatusCode::NO_CONTENT
                    }
                },
            ),
        );
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin = format!("http://{}", listener.local_addr().unwrap());
        let task = tokio::spawn(async move { axum::serve(listener, stub).await.unwrap() });
        let router = b4_project_hub::router(app.clone(), &origin, TOKEN.to_owned()).unwrap();
        Self {
            admin,
            app,
            device,
            id,
            store,
            router,
            task,
        }
    }

    async fn send(&self, action: &str, body: &Value, token: &str, protocol: u32) -> (u16, Value) {
        let request = Request::builder()
            .method(if action == "status" { "GET" } else { "POST" })
            .uri(format!("/v1/projects/{}/{action}", self.id))
            .header("B4-Protocol", protocol.to_string())
            .header("Authorization", format!("Bearer {token}"))
            .header("Content-Type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap();
        let response = self.router.clone().oneshot(request).await.unwrap();
        let code = response.status().as_u16();
        let data = to_bytes(response.into_body(), 4096).await.unwrap();
        (code, serde_json::from_slice(&data).unwrap())
    }

    async fn check(&self, action: &str, body: &Value, code: u16) -> Value {
        let (actual, data) = self.send(action, body, &self.device.token, 2).await;
        assert_eq!(actual, code, "{action}: {data}");
        data
    }

    async fn authorized(&self) -> Vec<i64> {
        let mut tx = self.admin.tenant_tx(self.device.org_id).await.unwrap();
        let rows = sqlx::query_scalar("SELECT generation FROM b4projects.authorized_jobs")
            .fetch_all(&mut *tx)
            .await
            .unwrap();
        tx.commit().await.unwrap();
        rows
    }
}

fn payload(generation: i64, preview: bool, text: &str) -> Value {
    let mut files = vec![];
    let mut tree = Sha256::new();
    tree.update("b4-project-tree-v1\n");
    let mut blobs = json!({});
    for (path, data) in [
        ("b4.config.ts", "export default {}"),
        ("package-lock.json", "{}"),
        ("package.json", "{}"),
        ("src/app/agent/index.ts", text),
    ] {
        let sha = format!("{:x}", Sha256::digest(data));
        files.push(json!({"path":path,"sha256":sha,"size":data.len(),"executable":false}));
        tree.update(format!("{path}\t{sha}\t{}\t0\n", data.len()));
        blobs[sha] = json!(STANDARD.encode(data));
    }
    json!({"baseGeneration":generation,"preview":preview,"requestId":Uuid::new_v4(),
      "treeSha256":format!("{:x}",tree.finalize()),"files":files,"blobs":blobs})
}

fn metadata(body: &Value) -> Value {
    let mut plan = body.clone();
    plan.as_object_mut().unwrap().remove("blobs");
    plan
}

#[sqlx::test(migrations = false)]
async fn upload_only_missing_then_preserve_original_receipt(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("status", &Value::Null, 404).await;
    let first = payload(0, true, "version 1");
    let need = f.check("plan", &metadata(&first), 200).await;
    assert_eq!(need["missing"].as_array().unwrap().len(), 3);
    let saved = f.check("commit", &first, 200).await;
    assert_eq!(saved["previewState"], "queued");
    assert_eq!(f.authorized().await, [1]);
    assert_eq!(
        f.check("plan", &metadata(&first), 200).await,
        json!({"missing":[]})
    );
    let mut replay = first.clone();
    replay["blobs"] = json!({});
    assert_eq!(f.check("commit", &replay, 200).await, saved);
    replay["blobs"] = json!({"unknown":"not content"});
    f.check("commit", &replay, 400).await;
    let mut second = payload(1, true, "version 2");
    let changed = second["files"][3]["sha256"].clone();
    assert_eq!(
        f.check("plan", &metadata(&second), 200).await,
        json!({"missing":[changed]})
    );
    f.check("commit", &second, 400).await; // Includes two already stored objects.
    second["blobs"]
        .as_object_mut()
        .unwrap()
        .retain(|key, _| key == changed.as_str().unwrap());
    let current = f.check("commit", &second, 200).await;
    assert_eq!(current["generation"], 2);
    assert_eq!(f.authorized().await, [2]);
    assert_eq!(f.check("commit", &first, 200).await, saved);
    assert_eq!(f.check("status", &Value::Null, 200).await, current);
    let mut same = payload(2, true, "version 2");
    same["blobs"] = json!({});
    assert_eq!(f.check("commit", &same, 200).await, current);
    same["preview"] = json!(false);
    f.check("commit", &same, 409).await;
    same["requestId"] = json!(Uuid::new_v4());
    assert_eq!(
        f.check("commit", &same, 200).await["previewState"],
        "disabled"
    );
    f.check("commit", &payload(1, true, "stale"), 409).await;
    assert_eq!(f.store.puts.load(Ordering::SeqCst), 4);
    assert!(f.authorized().await.is_empty());
    let states: Vec<String> =
        sqlx::query_scalar("SELECT state FROM b4projects.jobs ORDER BY generation")
            .fetch_all(&f.admin.pool)
            .await
            .unwrap();
    assert_eq!(states, ["superseded", "superseded"]);
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM public.changes")
        .fetch_one(&f.admin.pool)
        .await
        .unwrap();
    assert_eq!(count, 0);
}

#[sqlx::test(migrations = false)]
async fn wrong_writer_stale_registration_and_other_accounts_cannot_use_a_project(pool: PgPool) {
    let f = Test::new(pool).await;
    let body = payload(0, true, "version 1");
    assert_eq!(f.send("commit", &body, "invalid", 2).await.0, 401);
    let phone = enroll(&f.admin, &f.app, "fixture", "user", "ios").await;
    assert_eq!(f.send("commit", &body, &phone.token, 2).await.0, 403);
    f.check("commit", &body, 200).await;
    let mac = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    assert_eq!(
        f.send("pause", &pause_request(), &mac.token, 2).await.0,
        403
    );
    for org in ["fixture", "other"] {
        let stranger = enroll(&f.admin, &f.app, org, "unknown", "macos").await;
        assert_eq!(
            f.send("status", &Value::Null, &stranger.token, 2).await.0,
            404
        );
        let plan = f.send("plan", &metadata(&body), &stranger.token, 2).await;
        assert_eq!(plan.1["missing"].as_array().unwrap().len(), 3);
    }
    assert_eq!(f.authorized().await, [1]);
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM b4projects.projects")
        .fetch_one(&f.app.pool)
        .await
        .unwrap();
    assert_eq!(count, 0);
    sqlx::query("UPDATE public.devices SET revision=gen_random_uuid() WHERE id=$1")
        .bind(f.device.device_id)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    f.check("pause", &pause_request(), 403).await;
    assert!(f.authorized().await.is_empty());
    devices::end_session(&f.app, &f.device.token).await.unwrap();
    f.check("status", &Value::Null, 401).await;
}

fn pause_request() -> Value {
    json!({"requestId": Uuid::new_v4()})
}

#[sqlx::test(migrations = false)]
async fn retried_pause_never_disables_resumed_work(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("pause", &json!({}), 400).await;
    let first = payload(0, true, "one");
    f.check("commit", &first, 200).await;
    let pause = pause_request();
    let (a, b) = tokio::join!(f.check("pause", &pause, 200), f.check("pause", &pause, 200));
    assert_eq!(a, b);
    assert_eq!(a["generation"], 2);
    assert_eq!(a["previewState"], "disabled");
    assert!(f.authorized().await.is_empty());
    let mut resume = payload(2, true, "one");
    resume["blobs"] = json!({});
    let head = f.check("commit", &resume, 200).await;
    assert_eq!(head["generation"], 3);
    assert_eq!(f.check("pause", &pause, 200).await, a);
    assert_eq!(f.check("status", &Value::Null, 200).await, head);
    assert_eq!(f.authorized().await, [3]);
    assert_eq!(
        f.check("pause", &pause_request(), 200).await["generation"],
        4
    );
}

#[sqlx::test(migrations = false)]
async fn pause_and_commit_cannot_share_a_request_id(pool: PgPool) {
    let f = Test::new(pool).await;
    let first = payload(0, false, "one");
    let head = f.check("commit", &first, 200).await;
    let mut noop = payload(1, false, "one");
    noop["blobs"] = json!({});
    assert_eq!(f.check("commit", &noop, 200).await, head);
    for commit in [first, noop.clone()] {
        let reused = json!({"requestId":commit["requestId"]});
        f.check("pause", &reused, 409).await;
    }
    let pause = pause_request();
    let paused = f.check("pause", &pause, 200).await;
    assert_eq!(paused["generation"], 2);
    // Even the same tree, base and disabled preview intent cannot replay a pause as a save.
    noop["requestId"] = pause["requestId"].clone();
    f.check("plan", &metadata(&noop), 409).await;
    f.check("commit", &noop, 409).await;
    assert_eq!(f.check("status", &Value::Null, 200).await, paused);
}

#[sqlx::test(migrations = false)]
async fn paused_first_transfer_cannot_enable_a_preview(pool: PgPool) {
    let f = Test::new(pool).await;
    let body = payload(0, true, "version 1");
    f.store.block.store(true, Ordering::SeqCst);
    let upload = f.check("commit", &body, 409);
    let pause = async {
        tokio::time::timeout(Duration::from_secs(8), f.store.entered.notified())
            .await
            .unwrap();
        let stopped = f.check("pause", &pause_request(), 200).await;
        assert_eq!(stopped["generation"], 1);
        f.store.release.notify_one();
    };
    tokio::join!(upload, pause);
    assert!(f.authorized().await.is_empty());
    let resume = payload(1, true, "version 1");
    f.check("commit", &resume, 200).await;
    assert_eq!(f.authorized().await, [2]);
    f.check("pause", &pause_request(), 200).await;
    assert!(f.authorized().await.is_empty());
    let mut backup = payload(3, false, "version 1");
    backup["blobs"] = json!({});
    assert_eq!(f.check("commit", &backup, 200).await["generation"], 4);
}

#[sqlx::test(migrations = false)]
async fn malformed_or_unstored_content_never_advances_head(pool: PgPool) {
    let f = Test::new(pool).await;
    let body = payload(0, true, "version 1");
    for file in [
        json!({"executable":true}),
        json!({"path":"src/../.env"}),
        json!({"size":2097153}),
    ] {
        let mut bad = body.clone();
        bad["files"][0]
            .as_object_mut()
            .unwrap()
            .extend(file.as_object().unwrap().clone());
        f.check("commit", &bad, 400).await;
    }
    let mut bad = body.clone();
    let digest = bad["files"][3]["sha256"].as_str().unwrap().to_string();
    bad["blobs"][digest] = json!(STANDARD.encode("version 2"));
    f.check("commit", &bad, 400).await;
    f.check("commit", &payload(0, true, "apiKey = 'secret'"), 400)
        .await;
    assert_eq!(f.store.puts.load(Ordering::SeqCst), 0);
    f.store.fail.store(true, Ordering::SeqCst);
    f.check("commit", &body, 503).await;
    f.check("status", &Value::Null, 404).await;
    f.store.fail.store(false, Ordering::SeqCst);
    settings::raise_protocol_floor(&f.admin, 2).await.unwrap();
    assert_eq!(f.send("commit", &body, &f.device.token, 1).await.0, 409);
    settings::set_maintenance(&f.admin, Some(&settings::Maintenance::read_only(None)))
        .await
        .unwrap();
    f.check("commit", &body, 503).await;
    settings::set_maintenance(&f.admin, None).await.unwrap();
    assert_eq!(f.check("commit", &body, 200).await["generation"], 1);
}

#[sqlx::test(migrations = false)]
async fn interrupted_registration_and_stale_jobs_are_fenced(pool: PgPool) {
    let f = Test::new(pool).await;
    let body = payload(0, true, "first registration");
    f.store.block.store(true, Ordering::SeqCst);
    let upload = f.check("commit", &body, 401);
    let rotate = async {
        tokio::time::timeout(Duration::from_secs(8), f.store.entered.notified())
            .await
            .unwrap();
        sqlx::query("UPDATE public.devices SET revision=gen_random_uuid() WHERE id=$1")
            .bind(f.device.device_id)
            .execute(&f.admin.pool)
            .await
            .unwrap();
        f.store.release.notify_one();
    };
    tokio::join!(upload, rotate);
    f.check("status", &Value::Null, 404).await;
    assert!(f.authorized().await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn head_and_events_are_atomic_and_deletion_cascades(pool: PgPool) {
    let f = Test::new(pool).await;
    let first = payload(0, true, "one");
    let second = payload(0, true, "two");
    let (a, b) = tokio::join!(
        f.send("commit", &first, &f.device.token, 2),
        f.send("commit", &second, &f.device.token, 2)
    );
    assert!(matches!((a.0, b.0), (200, 409) | (409, 200)));
    assert_eq!(f.authorized().await, [1]);
    settings::set_maintenance(&f.admin, Some(&settings::Maintenance::read_only(None)))
        .await
        .unwrap();
    assert!(f.authorized().await.is_empty());
    settings::set_maintenance(&f.admin, None).await.unwrap();
    assert_eq!(f.authorized().await, [1]);
    devices::end_session(&f.app, &f.device.token).await.unwrap();
    assert!(f.authorized().await.is_empty());
    sqlx::query("DELETE FROM public.enrollment_codes WHERE org_id=$1")
        .bind(f.device.org_id)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    sqlx::query("DELETE FROM public.devices WHERE id=$1")
        .bind(f.device.device_id)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    for table in ["projects", "revisions", "receipts", "jobs"] {
        let n: i64 = sqlx::query_scalar(&format!("SELECT count(*) FROM b4projects.{table}"))
            .fetch_one(&f.admin.pool)
            .await
            .unwrap();
        assert_eq!(n, 0);
    }
}
