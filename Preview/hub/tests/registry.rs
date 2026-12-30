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
use std::collections::BTreeMap;
use std::sync::{
    atomic::{AtomicBool, AtomicUsize, Ordering},
    Arc, Mutex,
};
use std::time::Duration;
use tokio::{net::TcpListener, sync::Notify};
use tower::ServiceExt;
use url::Url;
use uuid::Uuid;

const TOKEN: &str = "local-storage-test-only-0123456789";

const RESTORE: &str = "local-restore-test-only-0123456789";

#[derive(Default)]
struct Store {
    project: Mutex<Uuid>,
    objects: Mutex<BTreeMap<String, Bytes>>,
    gets: AtomicUsize,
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
        Self::with_restore(pool, Some(RESTORE.into())).await
    }

    async fn with_restore(pool: PgPool, restore_token: Option<String>) -> Self {
        Self::configured(pool, restore_token, false).await
    }

    async fn configured(pool: PgPool, restore_token: Option<String>, phone: bool) -> Self {
        Self::setup(pool, restore_token, phone, false).await
    }

    async fn setup(
        pool: PgPool,
        restore_token: Option<String>,
        phone: bool,
        invited: bool,
    ) -> Self {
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
        let prefix = format!("{}/{}/", device.org_id, device.user_id);
        let store = Arc::new(Store::default());
        let storage = store.clone();
        let reader = store.clone();
        let stub = Router::new().route(
            "/v1/objects/{*file}",
            put(
                move |Path(path): Path<String>, h: HeaderMap, bytes: Bytes| async move {
                    let project = *storage.project.lock().unwrap();
                    assert_eq!(
                        path,
                        format!("{prefix}{project}/{:x}", Sha256::digest(&bytes))
                    );
                    assert_eq!(h["authorization"], format!("Bearer {TOKEN}"));
                    storage.puts.fetch_add(1, Ordering::SeqCst);
                    if storage.block.swap(false, Ordering::SeqCst) {
                        storage.entered.notify_one();
                        storage.release.notified().await;
                    }
                    if storage.fail.load(Ordering::SeqCst) {
                        StatusCode::INTERNAL_SERVER_ERROR
                    } else {
                        storage.objects.lock().unwrap().insert(path, bytes);
                        StatusCode::NO_CONTENT
                    }
                },
            )
            .get(move |Path(path): Path<String>, h: HeaderMap| async move {
                assert_eq!(h["authorization"], format!("Bearer {RESTORE}"));
                reader.gets.fetch_add(1, Ordering::SeqCst);
                if reader.block.swap(false, Ordering::SeqCst) {
                    reader.entered.notify_one();
                    reader.release.notified().await;
                }
                reader
                    .objects
                    .lock()
                    .unwrap()
                    .get(&path)
                    .cloned()
                    .ok_or(StatusCode::NOT_FOUND)
            }),
        );
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let origin = format!("http://{}", listener.local_addr().unwrap());
        let task = tokio::spawn(async move { axum::serve(listener, stub).await.unwrap() });
        let build = if phone {
            b4_project_hub::router_with_phone_status
        } else {
            b4_project_hub::router
        };
        let router = if invited {
            b4_project_hub::invited_router(
                app.clone(),
                &origin,
                TOKEN.to_owned(),
                restore_token,
                (device.org_id, device.user_id),
            )
        } else {
            build(app.clone(), &origin, TOKEN.to_owned(), restore_token)
        }
        .unwrap();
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
        *self.store.project.lock().unwrap() = self.id;
        let path = if action.starts_with("backups") {
            format!("/v1/projects/{action}")
        } else {
            format!("/v1/projects/{}/{action}", self.id)
        };
        let request = Request::builder()
            .method(if body.is_null() { "GET" } else { "POST" })
            .uri(path)
            .header("B4-Protocol", protocol.to_string())
            .header("Authorization", format!("Bearer {token}"))
            .header("Content-Type", "application/json")
            .body(if body.is_null() {
                Body::empty()
            } else {
                Body::from(body.to_string())
            })
            .unwrap();
        let response = self.router.clone().oneshot(request).await.unwrap();
        if body.is_null() {
            assert_eq!(response.headers()["cache-control"], "no-store");
        }
        let code = response.status().as_u16();
        let data = to_bytes(response.into_body(), 16384).await.unwrap();
        (code, serde_json::from_slice(&data).unwrap())
    }

    async fn check(&self, action: &str, body: &Value, code: u16) -> Value {
        self.check_as(&self.device, action, body, code).await
    }

    async fn check_as(
        &self,
        mac: &devices::Enrolled,
        action: &str,
        body: &Value,
        code: u16,
    ) -> Value {
        let (actual, data) = self.send(action, body, &mac.token, 2).await;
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
async fn invited_writer_can_bind_one_reviewed_backup_and_pause_fences_reuse(pool: PgPool) {
    let mut f = Test::setup(pool, Some(RESTORE.to_owned()), true, true).await;
    let outsider = enroll(&f.admin, &f.app, "outside", "stranger", "macos").await;
    f.check_as(&outsider, "commit", &payload(0, false, "private"), 403)
        .await;
    sqlx::raw_sql(include_str!("../beta-offer.sql"))
        .execute(&f.admin.pool)
        .await
        .unwrap();
    let first = payload(0, false, "starter");
    let saved = f.check("commit", &first, 200).await;
    let tree = saved["treeSha256"].as_str().unwrap();
    let terms = "b4run-us-release-notes-v1";
    let body = json!({"treeSha256":tree,"terms":terms});
    let route = "preview-consent";
    f.check(route, &body, 409).await;
    let mut tx = f.admin.tenant_tx(f.device.org_id).await.unwrap();
    sqlx::query(
        "INSERT INTO b4beta.offer(grant_id,org_id,owner_id,terms,tree_sha256,expires_at)
      VALUES ($1,$2,$3,$4,$5,now()+interval '30 min')",
    )
    .bind(Uuid::new_v4())
    .bind(f.device.org_id)
    .bind(f.device.user_id)
    .bind(terms)
    .bind(tree)
    .execute(&mut *tx)
    .await
    .unwrap();
    tx.commit().await.unwrap();
    let other = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    f.check_as(&other, route, &body, 403).await;
    f.check(route, &json!({"treeSha256":tree,"terms":"older"}), 409)
        .await;
    f.check(
        route,
        &json!({"treeSha256":"0".repeat(64),"terms":terms}),
        409,
    )
    .await;
    let accepted = f.check(route, &body, 200).await;
    assert_eq!(accepted["projectId"], json!(f.id));
    assert_eq!(accepted, f.check(route, &body, 200).await);
    assert!(f.authorized().await.is_empty());
    let id = f.id;
    f.id = Uuid::new_v4();
    f.check("commit", &first, 200).await;
    f.check(route, &body, 409).await;
    f.id = id;
    let mut enable = payload(1, true, "starter");
    enable["blobs"] = json!({});
    assert_eq!(
        f.check("commit", &enable, 200).await["previewState"],
        "queued"
    );
    f.check(route, &body, 409).await;
    for expected in [true, false] {
        let mut tx = f.admin.tenant_tx(f.device.org_id).await.unwrap();
        let active: bool =
            sqlx::query_scalar("SELECT active FROM b4beta.binding WHERE project_id=$1")
                .bind(id)
                .fetch_one(&mut *tx)
                .await
                .unwrap();
        assert_eq!(active, expected);
        tx.commit().await.unwrap();
        if expected {
            f.check("pause", &pause_request(), 200).await;
            let mut resumed = payload(3, true, "starter");
            resumed["blobs"] = json!({});
            assert_eq!(
                f.check("commit", &resumed, 200).await["previewState"],
                "failed"
            );
            assert!(f.authorized().await.is_empty());
        }
    }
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

fn handoff(head: &Value) -> Value {
    json!({
        "requestId": Uuid::new_v4(),
        "baseGeneration": head["generation"],
        "treeSha256": head["treeSha256"],
    })
}

#[sqlx::test(migrations = false)]
async fn release_and_claim_fence_both_writers_and_keep_source_history(pool: PgPool) {
    let f = Test::new(pool).await;
    let mac = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let first = payload(0, true, "one");
    let head = f.check("commit", &first, 200).await;
    let mut state = json!({"state":"current", "generation":1, "savedGeneration":1,
                           "writerGeneration":0, "treeSha256":head["treeSha256"]});
    assert_eq!(f.check("writer", &Value::Null, 200).await, state);
    state["state"] = json!("active");
    assert_eq!(f.check_as(&mac, "writer", &Value::Null, 200).await, state);
    let release = handoff(&head);
    f.check_as(&mac, "release", &release, 403).await;
    f.check_as(&mac, "claim", &release, 409).await;
    f.check("claim", &release, 409).await;
    assert_eq!(f.authorized().await, [1]);

    let (released, retry) = tokio::join!(
        f.check("release", &release, 200),
        f.check("release", &release, 200)
    );
    assert_eq!(released, retry);
    assert_eq!(
        released,
        json!({"generation":2,"treeSha256":head["treeSha256"],"previewState":"disabled"})
    );
    state["generation"] = json!(2);
    state["state"] = json!("released");
    assert_eq!(f.check("writer", &Value::Null, 200).await, state);
    assert_eq!(f.check_as(&mac, "writer", &Value::Null, 200).await, state);
    f.check("pause", &pause_request(), 403).await;
    f.check("commit", &first, 403).await;
    f.check("status", &Value::Null, 403).await;
    assert!(f.authorized().await.is_empty());
    let claim = handoff(&released);
    let claimed = f.check_as(&mac, "claim", &claim, 200).await;
    assert_eq!(
        claimed,
        json!({"generation":3,"treeSha256":head["treeSha256"],"previewState":"disabled"})
    );
    assert_eq!(f.check_as(&mac, "status", &Value::Null, 200).await, claimed);
    state["generation"] = json!(3);
    state["writerGeneration"] = json!(3);
    state["state"] = json!("current");
    assert_eq!(f.check_as(&mac, "writer", &Value::Null, 200).await, state);
    f.check("plan", &metadata(&first), 403).await;
    f.check("commit", &first, 403).await;
    f.check("pause", &pause_request(), 403).await;
    let history = f.check("history", &Value::Null, 200).await;
    assert_eq!(history["revisions"].as_array().unwrap().len(), 1);
    assert_eq!(history["revisions"][0]["previewState"], "superseded");
    f.check("revisions/2", &Value::Null, 404).await;
    f.check("revisions/3", &Value::Null, 404).await;
    assert!(f.authorized().await.is_empty());
    assert_eq!(f.store.puts.load(Ordering::SeqCst), 3);
    assert_eq!(f.store.gets.load(Ordering::SeqCst), 0);

    let mut next = payload(3, true, "one");
    next["blobs"] = json!({});
    f.check_as(&mac, "plan", &metadata(&next), 409).await;
    f.check_as(&mac, "commit", &next, 409).await;
    f.check_as(&mac, "pause", &pause_request(), 409).await;
    next["writerGeneration"] = json!(3);
    f.check_as(&mac, "plan", &metadata(&next), 200).await;
    let saved = f.check_as(&mac, "commit", &next, 200).await;
    assert_eq!(saved["generation"], 4);
    assert_eq!(f.check("release", &release, 200).await, released);
    assert_eq!(f.check_as(&mac, "claim", &claim, 200).await, claimed);
    assert_eq!(f.check_as(&mac, "status", &Value::Null, 200).await, saved);
    assert_eq!(f.authorized().await, [4]);
    let pause = json!({"requestId":Uuid::new_v4(),"writerGeneration":3});
    f.check_as(&mac, "pause", &pause, 200).await;
    assert!(f.authorized().await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn handoffs_require_a_saved_head_and_an_admitted_mac(pool: PgPool) {
    let f = Test::new(pool).await;
    let first = payload(0, false, "one");
    let missing =
        json!({"requestId":Uuid::new_v4(),"baseGeneration":1,"treeSha256":first["treeSha256"]});
    f.check("writer", &Value::Null, 404).await;
    f.check("claim", &missing, 404).await;
    f.check("pause", &pause_request(), 200).await;
    f.check("writer", &Value::Null, 404).await;
    f.check("release", &missing, 404).await;
    let saved = f.check("commit", &payload(1, true, "two"), 200).await;
    let head = f.check("pause", &pause_request(), 200).await;
    let release = handoff(&head);
    assert_eq!(
        f.check("writer", &Value::Null, 200).await["savedGeneration"],
        2
    );
    f.check("release", &handoff(&saved), 409).await;
    let mut changed = release.clone();
    changed["treeSha256"] = first["treeSha256"].clone();
    f.check("release", &changed, 409).await;
    changed["treeSha256"] = json!("bogus");
    f.check("release", &changed, 400).await;
    changed = release.clone();
    changed["preview"] = json!(true);
    f.check("claim", &changed, 400).await;

    let phone = enroll(&f.admin, &f.app, "fixture", "user", "ios").await;
    let neighbor = enroll(&f.admin, &f.app, "fixture", "other", "macos").await;
    let outsider = enroll(&f.admin, &f.app, "other", "other", "macos").await;
    settings::raise_protocol_floor(&f.admin, 2).await.unwrap();
    for (action, body) in [
        ("writer", &Value::Null),
        ("release", &release),
        ("claim", &release),
    ] {
        f.check_as(&phone, action, body, 403).await;
        f.check_as(&neighbor, action, body, 404).await;
        f.check_as(&outsider, action, body, 404).await;
        assert_eq!(f.send(action, body, &f.device.token, 1).await.0, 409);
    }
    settings::set_maintenance(&f.admin, Some(&settings::Maintenance::read_only(None)))
        .await
        .unwrap();
    f.check("writer", &Value::Null, 200).await;
    f.check("release", &release, 503).await;
    f.check("claim", &release, 503).await;
    assert_eq!(f.check("status", &Value::Null, 200).await, head);
}

#[sqlx::test(migrations = false)]
async fn reclaim_fences_delayed_requests_even_on_the_same_registration(pool: PgPool) {
    let f = Test::new(pool).await;
    let mut first = payload(0, true, "one");
    f.check("commit", &first, 200).await;
    let mut pause = pause_request();
    let head = f.check("pause", &pause, 200).await;
    let release = handoff(&head);
    for request in [&pause, &first] {
        let mut reused = release.clone();
        reused["requestId"] = request["requestId"].clone();
        f.check("release", &reused, 409).await;
    }
    let released = f.check("release", &release, 200).await;
    f.check("claim", &release, 409).await;
    let claim = handoff(&released);
    let claimed = f.check("claim", &claim, 200).await;
    let mut changed = release.clone();
    changed["baseGeneration"] = json!(3);
    f.check("release", &changed, 409).await;
    f.check("pause", &pause_request(), 409).await;
    f.check("pause", &pause, 409).await;
    f.check("commit", &first, 409).await;
    // Merely refreshing the writer generation cannot revive an old receipt.
    pause["writerGeneration"] = json!(4);
    first["writerGeneration"] = json!(4);
    f.check("commit", &first, 409).await;
    for request in [&pause, &release, &claim] {
        let reused = json!({"requestId":request["requestId"], "writerGeneration":4});
        f.check("pause", &reused, 409).await;
    }
    let released_again = f.check("release", &handoff(&claimed), 200).await;
    let current = f.check("claim", &handoff(&released_again), 200).await;
    assert_eq!(current["generation"], 6);
    assert_eq!(f.check("claim", &claim, 200).await, claimed);
    assert_eq!(f.check("release", &release, 200).await, released);
    f.check(
        "pause",
        &json!({"requestId":Uuid::new_v4(),"writerGeneration":4}),
        409,
    )
    .await;
    assert_eq!(f.check("status", &Value::Null, 200).await, current);
    assert_eq!(
        f.check("writer", &Value::Null, 200).await["writerGeneration"],
        6
    );
    assert!(f.authorized().await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn only_one_concurrent_claim_wins_and_inflight_upload_is_fenced(pool: PgPool) {
    let f = Test::new(pool).await;
    let a = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let b = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let head = f.check("commit", &payload(0, true, "one"), 200).await;
    let mut edit = payload(1, true, "two");
    let sha = edit["files"][3]["sha256"].as_str().unwrap().to_owned();
    edit["blobs"]
        .as_object_mut()
        .unwrap()
        .retain(|k, _| *k == sha);
    f.store.block.store(true, Ordering::SeqCst);
    let transfer = async {
        f.store.entered.notified().await;
        let released = f.check("release", &handoff(&head), 200).await;
        let claim = handoff(&released);
        let (x, y) = tokio::join!(
            f.send("claim", &claim, &a.token, 2),
            f.send("claim", &claim, &b.token, 2)
        );
        let (winner, loser) = match (x.0, y.0) {
            (200, 409) => (&a, &b),
            (409, 200) => (&b, &a),
            _ => panic!("expected exactly one claim"),
        };
        assert_eq!(
            f.check_as(winner, "claim", &claim, 200).await["generation"],
            3
        );
        f.check_as(loser, "claim", &claim, 409).await;
        f.check_as(loser, "claim", &handoff(&released), 409).await;
        f.store.release.notify_one();
    };
    tokio::time::timeout(Duration::from_secs(8), async {
        tokio::join!(f.check("commit", &edit, 403), transfer)
    })
    .await
    .unwrap();
    let state = f.check("writer", &Value::Null, 200).await;
    assert_eq!(state["generation"], 3);
    assert_eq!(state["treeSha256"], head["treeSha256"]);
    assert!(f.authorized().await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn revoked_registration_can_be_recovered_without_replaying_old_authority(pool: PgPool) {
    let f = Test::new(pool).await;
    let mac = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let head = f.check("commit", &payload(0, true, "one"), 200).await;
    devices::end_session(&f.app, &f.device.token).await.unwrap();
    f.check("writer", &Value::Null, 401).await;
    let status = f.check_as(&mac, "writer", &Value::Null, 200).await;
    assert_eq!(status["state"], "revoked");
    let claim = handoff(&head);
    let claimed = f.check_as(&mac, "claim", &claim, 200).await;
    assert_eq!(claimed["previewState"], "disabled");
    assert_eq!(claimed["generation"], 2);
    // The old device no longer owns the FK. Deleting it preserves the source.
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
    f.check_as(&mac, "revisions/1", &Value::Null, 200).await;
    sqlx::query("UPDATE public.devices SET revision=gen_random_uuid() WHERE id=$1")
        .bind(mac.device_id)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    // A replacement registration cannot replay the first claim, even on the
    // same Mac. It can recover with a fresh confirmation at the new head.
    f.check_as(&mac, "claim", &claim, 409).await;
    f.check_as(&mac, "status", &Value::Null, 403).await;
    assert_eq!(
        f.check_as(&mac, "writer", &Value::Null, 200).await["state"],
        "revoked"
    );
    f.check_as(&mac, "claim", &handoff(&claimed), 200).await;
    assert!(f.authorized().await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn previous_pilot_upgrade_preserves_bound_heads_and_pending_retries(pool: PgPool) {
    let f = Test::new(pool).await;
    let first = payload(0, true, "one");
    let receipt = f.check("commit", &first, 200).await;
    // Recreate the previous pilot's columns and grants in this test database.
    sqlx::raw_sql(
        "ALTER TABLE b4projects.projects DROP COLUMN writer_generation, DROP COLUMN writer_released;
         ALTER TABLE b4projects.receipts DROP COLUMN handoff, DROP COLUMN actor_id,
             DROP COLUMN actor_revision, DROP COLUMN actor_token;
         REVOKE UPDATE (writer_id,writer_revision,writer_token) ON b4projects.projects FROM b4hub_app;",
    )
    .execute(&f.admin.pool)
    .await
    .unwrap();
    sqlx::raw_sql(include_str!("../upgrade-writer.sql"))
        .execute(&f.admin.pool)
        .await
        .unwrap();
    assert_eq!(f.check("commit", &first, 200).await, receipt);
    assert_eq!(f.authorized().await, [1]);
    let released = f.check("release", &handoff(&receipt), 200).await;
    f.check("claim", &handoff(&released), 200).await;
    assert!(f.authorized().await.is_empty());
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

#[sqlx::test(migrations = false)]
async fn owner_can_restore_paused_history_on_another_mac_without_taking_over(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("history", &Value::Null, 404).await;
    let first = payload(0, true, "first");
    f.check("commit", &first, 200).await;
    let mut same = payload(1, true, "first");
    same["blobs"] = json!({});
    f.check("commit", &same, 200).await;
    let mut second = payload(1, false, "second");
    let sha = second["files"][3]["sha256"].as_str().unwrap().to_owned();
    second["blobs"]
        .as_object_mut()
        .unwrap()
        .retain(|k, _| *k == sha);
    f.check("commit", &second, 200).await;
    let paused = f.check("pause", &pause_request(), 200).await;
    let mac = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let (code, page) = f.send("history", &Value::Null, &mac.token, 2).await;
    assert_eq!(code, 200);
    assert!(page["nextBefore"].is_null());
    let rows = page["revisions"].as_array().unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0]["generation"], 2);
    assert_eq!(rows[0]["previewState"], "disabled");
    assert_eq!(rows[1]["generation"], 1);
    assert_eq!(rows[1]["previewState"], "superseded");
    assert_eq!(rows[1]["treeSha256"], first["treeSha256"]);
    assert_eq!(rows[1]["fileCount"], 4);
    assert_eq!(
        rows[1]["byteCount"],
        "export default {}".len() + 4 + "first".len()
    );
    let date = rows[1]["createdAt"].as_str().unwrap();
    assert!(date.len() == 20 && date.ends_with('Z') && date.contains('T'));
    assert!(!page.to_string().contains("package.json"));
    assert_eq!(f.store.gets.load(Ordering::SeqCst), 0);
    for action in ["revisions/3", "revisions/4"] {
        f.check(action, &Value::Null, 404).await;
    }
    assert_eq!(
        f.send("backups", &Value::Null, &mac.token, 2).await,
        (
            200,
            json!({"backups":[{"id":f.id,"latest":rows[0]}],"nextAfter":null})
        )
    );
    let (code, snapshot) = f.send("revisions/1", &Value::Null, &mac.token, 2).await;
    assert_eq!(code, 200);
    assert_eq!(
        snapshot,
        json!({"generation":1,"treeSha256":first["treeSha256"],
        "files":first["files"],"blobs":first["blobs"]})
    );
    assert_eq!(f.store.gets.load(Ordering::SeqCst), 3);
    assert_eq!(f.store.puts.load(Ordering::SeqCst), 4);
    assert_eq!(f.check("status", &Value::Null, 200).await, paused);
    assert_eq!(
        f.send("pause", &pause_request(), &mac.token, 2).await.0,
        403
    );
    assert!(f.authorized().await.is_empty());
    devices::end_session(&f.app, &f.device.token).await.unwrap();
    assert_eq!(
        f.send("revisions/1", &Value::Null, &mac.token, 2).await.1,
        snapshot
    );
}

#[sqlx::test(migrations = false)]
async fn history_paginates_only_commits_and_validates_cursors(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("pause", &pause_request(), 200).await;
    assert_eq!(
        f.check("history", &Value::Null, 200).await,
        json!({"revisions":[],"nextBefore":null})
    );
    for base in 1..=27 {
        let mut req = payload(base, base % 2 == 1, "same");
        if base > 1 {
            req["blobs"] = json!({});
        }
        f.check("commit", &req, 200).await;
    }
    let first = f.check("history", &Value::Null, 200).await;
    assert_eq!(first["revisions"].as_array().unwrap().len(), 25);
    assert_eq!(first["revisions"][0]["generation"], 28);
    assert_eq!(first["revisions"][0]["previewState"], "queued");
    assert_eq!(first["nextBefore"], 4);
    let next = f.check("history?before=4", &Value::Null, 200).await;
    assert_eq!(next["revisions"].as_array().unwrap().len(), 2);
    assert_eq!(next["revisions"][0]["generation"], 3);
    assert_eq!(next["revisions"][1]["generation"], 2);
    assert!(next["nextBefore"].is_null());
    for action in [
        "history?before=0",
        "history?before=-1",
        "history?before=1&before=2",
        "history?before=9223372036854775808",
        "history?owner=other",
        "revisions/0",
        "revisions/bad",
    ] {
        f.check(action, &Value::Null, 400).await;
    }
    assert_eq!(f.store.gets.load(Ordering::SeqCst), 0);
    assert_eq!(f.authorized().await, [28]);
}

#[sqlx::test(migrations = false)]
async fn only_active_macs_of_the_owner_can_read(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("commit", &payload(0, true, "first"), 200).await;
    settings::raise_protocol_floor(&f.admin, 2).await.unwrap();
    let phone = enroll(&f.admin, &f.app, "fixture", "user", "ios").await;
    let neighbor = enroll(&f.admin, &f.app, "fixture", "other", "macos").await;
    let outsider = enroll(&f.admin, &f.app, "elsewhere", "other", "macos").await;
    let mac = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    devices::end_session(&f.app, &mac.token).await.unwrap();
    for other in [&neighbor, &outsider] {
        assert_eq!(
            f.send("backups", &Value::Null, &other.token, 2).await,
            (200, json!({"backups":[], "nextAfter":null}))
        );
    }
    assert_eq!(
        f.send("backups", &Value::Null, &phone.token, 2).await.0,
        403
    );
    assert_eq!(f.send("backups", &Value::Null, &mac.token, 2).await.0, 401);
    assert_eq!(
        f.send("backups", &Value::Null, &f.device.token, 1).await.0,
        409
    );
    for action in ["history", "revisions/1"] {
        for (token, code) in [
            (&phone.token, 403),
            (&neighbor.token, 404),
            (&outsider.token, 404),
            (&mac.token, 401),
        ] {
            assert_eq!(f.send(action, &Value::Null, token, 2).await.0, code);
        }
        assert_eq!(
            f.send(action, &Value::Null, &f.device.token, 1).await.0,
            409
        );
    }
    assert_eq!(f.store.gets.load(Ordering::SeqCst), 0);
}

#[sqlx::test(migrations = false)]
async fn restore_rechecks_reader_after_storage_and_releases_database_locks(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("commit", &payload(0, false, "private"), 200).await;
    f.store.block.store(true, Ordering::SeqCst);
    let read = f.check("revisions/1", &Value::Null, 401);
    let logout = async {
        f.store.entered.notified().await;
        devices::end_session(&f.app, &f.device.token).await.unwrap();
        f.store.release.notify_one();
    };
    tokio::time::timeout(Duration::from_secs(8), async { tokio::join!(read, logout) })
        .await
        .unwrap();
}

#[sqlx::test(migrations = false)]
async fn corrupt_missing_or_oversize_objects_never_return_partial_source(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("commit", &payload(0, false, "private"), 200).await;
    let (key, data) = f.store.objects.lock().unwrap().pop_last().unwrap();
    f.check("revisions/1", &Value::Null, 503).await;
    for length in [data.len(), data.len() - 1, data.len() + 1] {
        f.store
            .objects
            .lock()
            .unwrap()
            .insert(key.clone(), Bytes::from(vec![b'x'; length]));
        let error = f.check("revisions/1", &Value::Null, 503).await;
        assert!(!error.to_string().contains("blobs"));
    }
    f.store.objects.lock().unwrap().insert(key, data);
    sqlx::query("UPDATE b4projects.revisions SET tree_sha256=repeat('f',64)")
        .execute(&f.admin.pool)
        .await
        .unwrap();
    let before = f.store.gets.load(Ordering::SeqCst);
    f.check("revisions/1", &Value::Null, 503).await;
    assert_eq!(f.store.gets.load(Ordering::SeqCst), before);
}

#[sqlx::test(migrations = false)]
async fn absent_read_credential_preserves_backup_and_history(pool: PgPool) {
    let f = Test::with_restore(pool, None).await;
    f.check("commit", &payload(0, false, "private"), 200).await;
    f.check("history", &Value::Null, 200).await;
    f.check("revisions/1", &Value::Null, 503).await;
    assert_eq!(f.store.gets.load(Ordering::SeqCst), 0);
}

#[sqlx::test(migrations = false)]
async fn backups_page_by_uuid_without_empty_projects_or_object_reads(pool: PgPool) {
    let mut f = Test::with_restore(pool, None).await;
    f.check("pause", &pause_request(), 200).await;
    assert_eq!(
        f.check("backups", &Value::Null, 200).await,
        json!({"backups":[],"nextAfter":null})
    );
    let mut ids = vec![];
    for _ in 0..27 {
        f.id = Uuid::new_v4();
        f.check("commit", &payload(0, false, "private"), 200).await;
        ids.push(f.id);
    }
    ids.sort();
    let first = f.check("backups", &Value::Null, 200).await;
    let cursor = first["nextAfter"].as_str().unwrap();
    assert_eq!(cursor, ids[24].to_string());
    let next = f
        .check(&format!("backups?after={cursor}"), &Value::Null, 200)
        .await;
    let rows = first["backups"].as_array().unwrap();
    let rest = next["backups"].as_array().unwrap();
    assert_eq!(rows.len(), 25);
    assert_eq!(rest.len(), 2);
    assert!(next["nextAfter"].is_null());
    for (row, id) in rows.iter().chain(rest).zip(ids) {
        assert_eq!(row["id"], id.to_string());
        assert_eq!(row["latest"]["generation"], 1);
    }
    for action in [
        "backups?after=",
        "backups?after=bad",
        "backups?owner=other",
        &format!("backups?after={cursor}&after={cursor}"),
    ] {
        f.check(action, &Value::Null, 400).await;
    }
    assert_eq!(f.store.gets.load(Ordering::SeqCst), 0);
}

#[sqlx::test(migrations = false)]
async fn second_mac_can_discover_and_restore_after_writer_revocation_until_deletion(pool: PgPool) {
    let f = Test::new(pool).await;
    let original = payload(0, true, "private");
    f.check("commit", &original, 200).await;
    let mac = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let caller = devices::authenticate(&f.app, &mac.token)
        .await
        .unwrap()
        .unwrap();
    let revision = sqlx::query_scalar("SELECT revision FROM public.devices WHERE id=$1")
        .bind(f.device.device_id)
        .fetch_one(&f.admin.pool)
        .await
        .unwrap();
    let revoked = devices::revoke_other(
        &f.app,
        caller,
        devices::SessionKey::of(&mac.token),
        f.device.device_id,
        revision,
    )
    .await
    .unwrap();
    assert_eq!(revoked, Some(devices::Platform::Macos));
    f.check("backups", &Value::Null, 401).await;
    let (code, page) = f.send("backups", &Value::Null, &mac.token, 2).await;
    assert_eq!(code, 200);
    let row = &page["backups"][0];
    assert_eq!(row["id"], f.id.to_string());
    assert_eq!(row["latest"]["treeSha256"], original["treeSha256"]);
    let path = format!("revisions/{}", row["latest"]["generation"]);
    let (code, snapshot) = f.send(&path, &Value::Null, &mac.token, 2).await;
    assert_eq!(code, 200);
    assert_eq!(snapshot["blobs"], original["blobs"]);
    assert!(f.authorized().await.is_empty());
    assert_eq!(
        f.send("pause", &pause_request(), &mac.token, 2).await.0,
        403
    );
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
    assert_eq!(
        f.send("backups", &Value::Null, &mac.token, 2).await,
        (200, json!({"backups":[], "nextAfter":null}))
    );
    assert_eq!(f.send(&path, &Value::Null, &mac.token, 2).await.0, 404);
}

#[sqlx::test(migrations = false)]
async fn default_companion_has_no_phone_capabilities(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("commit", &payload(0, true, "code"), 200).await;
    f.check("phone-status", &json!({}), 404).await;
    let request = Request::builder()
        .uri("/v1/phone/status")
        .body(Body::empty())
        .unwrap();
    assert_eq!(
        f.router.clone().oneshot(request).await.unwrap().status(),
        404
    );
}

#[sqlx::test(migrations = false)]
async fn phone_is_read_only_rotatable_and_follows_session_revocation(pool: PgPool) {
    let f = Test::configured(pool, Some(RESTORE.into()), true).await;
    let read = |token: &str| {
        let router = f.router.clone();
        let request = Request::builder()
            .uri("/v1/phone/status")
            .header("Authorization", format!("Bearer {token}"))
            .body(Body::empty())
            .unwrap();
        async move {
            let response = router.oneshot(request).await.unwrap();
            assert_eq!(response.headers()["cache-control"], "no-store");
            let status = response.status().as_u16();
            let body = to_bytes(response.into_body(), 2048).await.unwrap();
            (status, serde_json::from_slice::<Value>(&body).unwrap())
        }
    };
    f.check("phone-status", &json!({}), 404).await;
    f.check("commit", &payload(0, true, "private code"), 200)
        .await;
    let other = enroll(&f.admin, &f.app, "fixture", "other", "macos").await;
    assert_eq!(
        f.send("phone-status", &json!({}), &other.token, 2).await.0,
        404
    );
    let first = f.check("phone-status", &json!({}), 200).await;
    let token = first["code"].as_str().unwrap();
    assert_eq!(token.len(), 47);
    assert_eq!(read(&f.device.token).await.0, 401);
    let duplicate = Request::builder()
        .uri("/v1/phone/status")
        .header("Authorization", format!("Bearer {token}"))
        .header("Authorization", format!("Bearer {token}"))
        .body(Body::empty())
        .unwrap();
    assert_eq!(
        f.router.clone().oneshot(duplicate).await.unwrap().status(),
        401
    );
    assert_eq!(f.send("status", &Value::Null, token, 2).await.0, 401);
    let (status, view) = read(token).await;
    assert_eq!(status, 200);
    assert_eq!(view.as_object().unwrap().len(), 5);
    assert_eq!(view["projectId"], json!(f.id));
    assert_eq!(view["generation"], 1);
    assert_eq!(view["previewState"], "queued");
    assert_eq!(view["expiresAt"], first["expiresAt"]);
    let ttl = view["expiresAt"].as_u64().unwrap() - view["observedAt"].as_u64().unwrap();
    assert!((880..=900).contains(&ttl));
    let second = f.check("phone-status", &json!({}), 200).await;
    assert_eq!(read(token).await.0, 401);
    let token = second["code"].as_str().unwrap();
    assert_eq!(read(token).await.0, 200);
    let mut tx = f.admin.tenant_tx(f.device.org_id).await.unwrap();
    sqlx::query("UPDATE public.device_tokens SET revoked_at=now() WHERE device_id=$1")
        .bind(f.device.device_id)
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(read(token).await.0, 401);
}
