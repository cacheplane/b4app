//! The real Hub registration and PostgreSQL with loopback object storage.
use axum::{
    body::{to_bytes, Body, Bytes},
    extract::Path,
    http::{HeaderMap, Request, StatusCode},
    routing::put,
    Router,
};
use b4hub_core::entitlements::{Allowance, PROJECTS_COUNT, PROJECTS_RETAINED_BYTES};
use b4hub_db::{devices, entitlements, orgs, settings, Db};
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
    /// The one project uploads may name, or nil while a test uploads to several at once.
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
                    let object = format!("{:x}", Sha256::digest(&bytes));
                    if project.is_nil() {
                        assert!(path.starts_with(&prefix) && path.ends_with(&object));
                    } else {
                        assert_eq!(path, format!("{prefix}{project}/{object}"));
                    }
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
            sqlx::raw_sql(include_str!("../beta-offer.sql"))
                .execute(&admin.pool)
                .await
                .unwrap();
            b4_project_hub::invited_router(
                app.clone(),
                &origin,
                TOKEN.to_owned(),
                restore_token,
                (device.org_id, device.user_id),
            )
            .await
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
        let path = if action.starts_with("backups") || action == "usage" {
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
    payload_with_config(generation, preview, text, "export default {}")
}

fn payload_with_config(generation: i64, preview: bool, text: &str, config: &str) -> Value {
    let mut files = vec![];
    let mut tree = Sha256::new();
    tree.update("b4-project-tree-v1\n");
    let mut blobs = json!({});
    for (path, data) in [
        ("b4.config.ts", config),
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
    let mut tx = f.app.tenant_tx(f.device.org_id).await.unwrap();
    sqlx::query("DELETE FROM public.devices WHERE id=$1")
        .bind(f.device.device_id)
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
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

const V2: &str = "b4run-us-project-v2";

async fn approve(f: &Test, tree: &str, limit: i32, workspace: Uuid) -> Uuid {
    let grant = Uuid::new_v4();
    let mut tx = f.admin.tenant_tx(f.device.org_id).await.unwrap();
    sqlx::query(
        "INSERT INTO b4beta.offer
        (grant_id,org_id,owner_id,terms,tree_sha256,expires_at,approved_project_id,workspace,
         stage_sha256,recipe_sha256,image,editable,max_submissions)
        VALUES ($1,$2,$3,$4,$5,now()+interval '30 min',$6,$7,repeat('a',64),repeat('b',64),
        'sha256:'||repeat('c',64),ARRAY['src/app/agent/index.ts'],$8)",
    )
    .bind(grant)
    .bind(f.device.org_id)
    .bind(f.device.user_id)
    .bind(V2)
    .bind(tree)
    .bind(f.id)
    .bind(workspace)
    .bind(limit)
    .execute(&mut *tx)
    .await
    .unwrap();
    tx.commit().await.unwrap();
    grant
}

#[sqlx::test(migrations = false)]
async fn project_offers_bind_only_the_exact_reviewed_backup_and_budget(pool: PgPool) {
    let mut f = Test::setup(pool, None, true, true).await;
    let initial = payload(0, false, "same source");
    let tree = initial["treeSha256"].as_str().unwrap();
    let workspace = Uuid::new_v4();
    let other = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let outsider = enroll(&f.admin, &f.app, "fixture", "other", "macos").await;
    let first = f.id;
    let mut last_offer = None;
    for limit in [1, 2] {
        f.check("commit", &initial, 200).await;
        f.check("preview-offer", &Value::Null, 404).await;
        let grant = approve(&f, tree, limit, workspace).await;
        let offered = f.check("preview-offer", &Value::Null, 200).await;
        assert_eq!(offered["editable"], json!(["src/app/agent/index.ts"]));
        assert_eq!(offered["grantId"], json!(grant));
        assert_eq!(offered["maxSubmissions"], limit);
        assert!(offered["expiresAt"].as_str().unwrap().ends_with('Z'));
        f.check_as(&outsider, "preview-offer", &Value::Null, 403)
            .await;
        f.check_as(&other, "preview-offer", &Value::Null, 403).await;
        let mut body = offered;
        body.as_object_mut().unwrap().remove("expiresAt");
        body.as_object_mut().unwrap().remove("editable");
        if let Some(previous) = &last_offer {
            f.check("preview-consent", previous, 409).await;
        }
        for (field, wrong) in [
            ("treeSha256", json!("0".repeat(64))),
            ("grantId", json!(Uuid::new_v4())),
            ("maxSubmissions", json!(3 - limit)),
            ("terms", json!("b4run-us-release-notes-v1")),
        ] {
            let mut invalid = body.clone();
            invalid[field] = wrong;
            f.check("preview-consent", &invalid, 409).await;
        }
        let accepted = f.check("preview-consent", &body, 200).await;
        assert_eq!(accepted["projectId"], json!(f.id));
        assert_eq!(accepted["grantId"], json!(grant));
        assert_eq!(accepted["maxSubmissions"], limit);
        assert_eq!(accepted, f.check("preview-consent", &body, 200).await);
        assert!(f.check("usage", &Value::Null, 200).await["queuedJobs"] == limit - 1);
        let mut enabled = payload(1, true, "same source");
        enabled["blobs"] = json!({});
        assert_eq!(
            f.check("commit", &enabled, 200).await["previewState"],
            "queued"
        );
        f.check("preview-offer", &Value::Null, 404).await;
        last_offer = Some(body);
        f.id = Uuid::new_v4();
    }
    assert_eq!(f.check("usage", &Value::Null, 200).await["queuedJobs"], 2);
    f.id = first;
    f.check("pause", &pause_request(), 200).await;
    assert_eq!(f.check("usage", &Value::Null, 200).await["queuedJobs"], 1);
    let mut enabled = payload(3, true, "same source");
    enabled["blobs"] = json!({});
    assert_eq!(
        f.check("commit", &enabled, 200).await["previewState"],
        "failed"
    );
    assert_eq!(
        f.check("history", &Value::Null, 200).await["revisions"][0]["previewState"],
        "failed"
    );
}

#[sqlx::test(migrations = false)]
async fn account_quotas_deduplicate_objects_and_fence_racing_new_projects(pool: PgPool) {
    let mut f = Test::new(pool).await;
    let other = enroll(&f.admin, &f.app, "fixture", "another", "macos").await;
    let first = payload(0, false, "unused");
    f.check("commit", &first, 200).await;
    let bytes = "unused".len() + "export default {}".len() + "{}".len();
    let usage = f.check("usage", &Value::Null, 200).await;
    assert_eq!(
        usage,
        json!({"projectCount":1,"projectLimit":32,"storedBytes":bytes,
        "storageLimitBytes":134217728,"queuedJobs":0,"inFlightJobs":0,"cleanupPending":0})
    );
    f.check("pause", &pause_request(), 200).await;
    assert_eq!(f.check("usage", &Value::Null, 200).await, usage);
    assert_eq!(
        f.check_as(&other, "usage", &Value::Null, 200).await["projectCount"],
        0
    );
    for _ in 1..31 {
        f.id = Uuid::new_v4();
        f.check("pause", &pause_request(), 200).await;
    }
    f.id = Uuid::new_v4();
    f.store.block.store(true, Ordering::SeqCst);
    let save = f.check("commit", &first, 409);
    let competing = async {
        f.store.entered.notified().await;
        // Same account, different project. No database lock during transfers.
        sqlx::query(
            "INSERT INTO b4projects.projects
            (org_id,owner_id,project_id,writer_id,writer_revision,writer_token,generation,
             tree_sha256,paused,preview,preview_state)
             SELECT org_id,owner_id,gen_random_uuid(),writer_id,writer_revision,writer_token,
             generation,tree_sha256,paused,preview,preview_state FROM b4projects.projects LIMIT 1",
        )
        .execute(&f.admin.pool)
        .await
        .unwrap();
        f.store.release.notify_one();
    };
    let (denied, ()) = tokio::join!(save, competing);
    assert!(denied.to_string().contains("project_quota"));
    f.check("plan", &metadata(&first), 409).await;
    assert_eq!(
        f.check("usage", &Value::Null, 200).await["projectCount"],
        32
    );
}

#[sqlx::test(migrations = false)]
async fn deletion_keeps_only_undrained_provider_and_rollback_receipts(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("commit", &payload(0, true, "test"), 200).await;
    let pending =
        json!({"grant":Uuid::new_v4(),"name":"provider-attempt","reservation":{"cents":15}});
    sqlx::query("UPDATE b4projects.jobs SET state='removed',receipt=$1")
        .bind(json!({"rollbacks":[{"state":"unconfirmed","receipt":pending}]}))
        .execute(&f.admin.pool)
        .await
        .unwrap();
    assert_eq!(
        f.check("usage", &Value::Null, 200).await["cleanupPending"],
        1
    );
    devices::end_session(&f.app, &f.device.token).await.unwrap();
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
    assert!(f.authorized().await.is_empty());
    let retained: Value = sqlx::query_scalar("SELECT receipt FROM b4projects.jobs")
        .fetch_one(&f.admin.pool)
        .await
        .unwrap();
    assert_eq!(retained["rollbacks"][0]["receipt"], pending);
    for table in ["projects", "revisions", "receipts"] {
        assert_eq!(
            sqlx::query_scalar::<_, i64>(&format!("SELECT count(*) FROM b4projects.{table}"))
                .fetch_one(&f.admin.pool)
                .await
                .unwrap(),
            0
        );
    }
}

fn changed(mut request: Value, only: &str) -> Value {
    request["blobs"]
        .as_object_mut()
        .unwrap()
        .retain(|_, v| v == &json!(STANDARD.encode(only)));
    request
}

#[sqlx::test(migrations = false)]
async fn later_backup_only_head_can_accept_but_only_reviewed_edits_queue(pool: PgPool) {
    let f = Test::setup(pool, None, true, true).await;
    f.check("commit", &payload(0, false, "original"), 200).await;
    let reviewed = changed(payload(1, false, "reviewed"), "reviewed");
    let grant = approve(
        &f,
        reviewed["treeSha256"].as_str().unwrap(),
        1,
        Uuid::new_v4(),
    )
    .await;
    f.check("preview-offer", &Value::Null, 404).await;
    f.check("commit", &reviewed, 200).await;
    let consent =
        json!({"terms":V2,"treeSha256":reviewed["treeSha256"],"maxSubmissions":1,"grantId":grant});
    f.check("preview-offer", &Value::Null, 200).await;
    f.check("preview-consent", &consent, 200).await;
    let allowed = changed(payload(2, true, "approved edit"), "approved edit");
    assert_eq!(
        f.check("commit", &allowed, 200).await["previewState"],
        "queued"
    );
    let blocked = changed(
        payload_with_config(3, true, "approved edit", "new config"),
        "new config",
    );
    assert_eq!(
        f.check("commit", &blocked, 200).await["previewState"],
        "failed"
    );
    assert_eq!(f.check("usage", &Value::Null, 200).await["queuedJobs"], 0);
    let replay = changed(payload(4, true, "approved edit"), "export default {}");
    assert_eq!(
        f.check("commit", &replay, 200).await["previewState"],
        "queued"
    );
    let backup = changed(payload(5, false, "approved edit"), "");
    f.check("commit", &backup, 200).await;
    f.check("preview-offer", &Value::Null, 404).await;
    f.check("preview-consent", &consent, 409).await;
    let unauthorized = changed(payload(6, true, "approved edit"), "");
    assert_eq!(
        f.check("commit", &unauthorized, 200).await["previewState"],
        "failed"
    );
}

#[sqlx::test(migrations = false)]
async fn retained_limit_counts_distinct_historical_objects_without_blocking_pause(pool: PgPool) {
    let f = Test::new(pool).await;
    let first = payload(0, false, "first");
    f.check("commit", &first, 200).await;
    let reserved = f.check("usage", &Value::Null, 200).await["storedBytes"]
        .as_i64()
        .unwrap();
    // Synthesize a full historical inventory without sending 128 MiB through storage.
    sqlx::query(
        "INSERT INTO b4projects.revisions
        (org_id,owner_id,project_id,generation,request_id,tree_sha256,files)
        SELECT org_id,owner_id,project_id,n+1,gen_random_uuid(),tree_sha256,
        jsonb_build_array(jsonb_build_object('sha256', lpad(n::text,64,'0'), 'size',
             2097152 - CASE WHEN n=101 THEN $1 ELSE 0 END))
        FROM b4projects.projects CROSS JOIN generate_series(101,164) n",
    )
    .bind(reserved)
    .execute(&f.admin.pool)
    .await
    .unwrap();
    assert_eq!(
        f.check("usage", &Value::Null, 200).await["storedBytes"],
        134217728
    );
    f.check("commit", &first, 200).await;
    let replacement = changed(payload(1, false, "second"), "second");
    let before = f.store.puts.load(Ordering::SeqCst);
    f.check("commit", &replacement, 409).await;
    assert_eq!(before, f.store.puts.load(Ordering::SeqCst));
    f.check("pause", &pause_request(), 200).await;
}

#[sqlx::test(migrations = false)]
async fn writer_claim_never_revives_consent_or_authority(pool: PgPool) {
    let f = Test::setup(pool, None, true, true).await;
    let replacement = enroll(&f.admin, &f.app, "fixture", "user", "macos").await;
    let source = payload(0, false, "move");
    f.check("commit", &source, 200).await;
    let tree = source["treeSha256"].as_str().unwrap();
    let grant = approve(&f, tree, 2, Uuid::new_v4()).await;
    let receipt = json!({"terms":V2,"treeSha256":tree,"maxSubmissions":2,"grantId":grant});
    f.check("preview-consent", &receipt, 200).await;
    let enabled = changed(payload(1, true, "move"), "");
    let ready = f.check("commit", &enabled, 200).await;
    let released = f.check("release", &handoff(&ready), 200).await;
    let claimed = f
        .check_as(&replacement, "claim", &handoff(&released), 200)
        .await;
    f.check_as(&replacement, "preview-offer", &Value::Null, 404)
        .await;
    f.check_as(&replacement, "preview-consent", &receipt, 409)
        .await;
    let mut reenable = changed(payload(4, true, "move"), "");
    reenable["writerGeneration"] = claimed["generation"].clone();
    assert_eq!(
        f.check_as(&replacement, "commit", &reenable, 200).await["previewState"],
        "failed"
    );
    assert!(f.authorized().await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn concurrent_first_pauses_respect_the_same_owner_limit(pool: PgPool) {
    let mut f = Test::new(pool).await;
    for _ in 0..31 {
        f.id = Uuid::new_v4();
        f.check("pause", &pause_request(), 200).await;
    }
    let reserve = || {
        let request = Request::builder()
            .method("POST")
            .uri(format!("/v1/projects/{}/pause", Uuid::new_v4()))
            .header("B4-Protocol", "2")
            .header("Authorization", format!("Bearer {}", f.device.token))
            .header("Content-Type", "application/json")
            .body(Body::from(pause_request().to_string()))
            .unwrap();
        f.router.clone().oneshot(request)
    };
    let (a, b) = tokio::join!(reserve(), reserve());
    let mut codes = [a.unwrap().status().as_u16(), b.unwrap().status().as_u16()];
    codes.sort();
    assert_eq!(codes, [200, 409]);
    assert_eq!(
        f.check("usage", &Value::Null, 200).await["projectCount"],
        32
    );
}

#[sqlx::test(migrations = false)]
async fn concurrent_commits_to_two_projects_respect_the_same_bytes_limit(pool: PgPool) {
    let f = Test::new(pool).await;
    let bytes = SHARED + "one".len();
    // Room for either project's source, not for both.
    let limit = Allowance::Limit(2 * bytes as u64 - 1);
    assign(&f, Some(f.device.user_id), PROJECTS_RETAINED_BYTES, limit).await;
    let commit = || {
        let request = Request::builder()
            .method("POST")
            .uri(format!("/v1/projects/{}/commit", Uuid::new_v4()))
            .header("B4-Protocol", "2")
            .header("Authorization", format!("Bearer {}", f.device.token))
            .header("Content-Type", "application/json")
            .body(Body::from(payload(0, false, "one").to_string()))
            .unwrap();
        f.router.clone().oneshot(request)
    };
    // Hold the owner's lock until both have uploaded and wait for their final check.
    let mut gate = f.admin.pool.begin().await.unwrap();
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1,0))")
        .bind(format!(
            "b4projects:usage:{}:{}",
            f.device.org_id, f.device.user_id
        ))
        .execute(&mut *gate)
        .await
        .unwrap();
    let open = async {
        until_waiting(&f, 2).await;
        gate.commit().await.unwrap();
    };
    let (a, b, ()) = tokio::join!(commit(), commit(), open);
    let mut codes = [a.unwrap().status().as_u16(), b.unwrap().status().as_u16()];
    codes.sort();
    assert_eq!(codes, [200, 409]);
    assert_stored(&f, 1, bytes).await;
}

/// Run the real program against this test's database. Its storage address is invalid, so one that
/// accepts the schema stops right after instead of listening.
async fn start_companion(f: &Test) -> String {
    let mut url = Url::parse(&std::env::var("DATABASE_URL").unwrap()).unwrap();
    url.set_path(f.admin.pool.connect_options().get_database().unwrap());
    url.set_username("b4hub_app").unwrap();
    url.set_password(Some("pw-test")).unwrap();
    let mut program = std::process::Command::new(env!("CARGO_BIN_EXE_b4-project-hub"));
    program
        .env_clear()
        .env("DATABASE_URL", url.as_str())
        .env("B4HUB_PROJECT_STORAGE_URL", "http://service.invalid")
        .env("B4HUB_PROJECT_STORAGE_TOKEN", TOKEN);
    let output = tokio::task::spawn_blocking(move || program.output().unwrap())
        .await
        .unwrap();
    assert!(!output.status.success());
    String::from_utf8(output.stderr).unwrap()
}

#[sqlx::test(migrations = false)]
async fn startup_requires_the_triggers_that_keep_the_totals(pool: PgPool) {
    let f = Test::new(pool).await;
    let accepted = start_companion(&f).await;
    assert!(
        accepted.contains("invalid B4HUB_PROJECT_STORAGE_URL"),
        "{accepted}"
    );
    for (table, trigger) in [
        ("projects", "count_project"),
        ("revisions", "record_objects"),
        ("objects", "count_added"),
        ("objects", "count_removed"),
    ] {
        for (remove, restore) in [
            ("DISABLE TRIGGER", "ENABLE TRIGGER"),
            ("RENAME", "RENAME BACK"),
        ] {
            let change = |action: &str| match action {
                "RENAME" => format!("ALTER TRIGGER {trigger} ON b4projects.{table} RENAME TO gone"),
                "RENAME BACK" => {
                    format!("ALTER TRIGGER gone ON b4projects.{table} RENAME TO {trigger}")
                }
                _ => format!("ALTER TABLE b4projects.{table} {action} {trigger}"),
            };
            sqlx::query(&change(remove))
                .execute(&f.admin.pool)
                .await
                .unwrap();
            let refused = start_companion(&f).await;
            assert!(
                refused.contains("recreate"),
                "{remove} {trigger}: {refused}"
            );
            sqlx::query(&change(restore))
                .execute(&f.admin.pool)
                .await
                .unwrap();
        }
    }
}

#[test]
fn pilot_upgrade_and_fresh_install_share_cleanup_policy() {
    const START: &str = "CREATE FUNCTION b4projects.attach_source()";
    let fresh = include_str!("../schema.sql");
    let upgrade = include_str!("../upgrade-usage.sql");
    assert_eq!(
        fresh.split_once(START).unwrap().1,
        upgrade.split_once(START).unwrap().1
    );
}

#[sqlx::test(migrations = false)]
async fn beta_deletion_preserves_removed_targets_until_trace_cleanup(pool: PgPool) {
    let f = Test::new(pool).await;
    sqlx::raw_sql(include_str!("../beta-offer.sql"))
        .execute(&f.admin.pool)
        .await
        .unwrap();
    f.check("commit", &payload(0, true, "first"), 200).await;
    f.check("commit", &changed(payload(1, true, "next"), "next"), 200)
        .await;
    let deleted_id = Uuid::new_v4();
    let removed = json!({"rollbacks":[{"state":"removed","receipt":{"grant":Uuid::new_v4(),"id":deleted_id}}]});
    sqlx::query("UPDATE b4projects.jobs SET state='removed',receipt=$1 WHERE generation=1")
        .bind(&removed)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    sqlx::query("DELETE FROM b4projects.projects")
        .execute(&f.admin.pool)
        .await
        .unwrap();
    let retained: Vec<Value> = sqlx::query_scalar("SELECT receipt FROM b4projects.jobs")
        .fetch_all(&f.admin.pool)
        .await
        .unwrap();
    assert_eq!(retained, [removed]);
    let before = f.store.puts.load(Ordering::SeqCst);
    f.check(
        "commit",
        &payload(0, false, "try reusing a detached project"),
        409,
    )
    .await;
    assert_eq!(f.store.puts.load(Ordering::SeqCst), before);
    assert!(f.authorized().await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn invited_startup_refuses_missing_stale_or_incomplete_policy(pool: PgPool) {
    let f = Test::new(pool).await;
    let startup = || {
        b4_project_hub::invited_router(
            f.app.clone(),
            "http://127.0.0.1:8082",
            TOKEN.into(),
            None,
            (f.device.org_id, f.device.user_id),
        )
    };
    assert!(startup().await.is_err());
    // A pilot might already have the new usage view while still exposing
    // a single v1 offer. Ordinary backup routes don't require that policy.
    sqlx::raw_sql("CREATE SCHEMA b4beta;
        CREATE TABLE b4beta.offer (
            singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
            grant_id uuid NOT NULL UNIQUE, org_id uuid NOT NULL, owner_id uuid NOT NULL,
            terms text NOT NULL CHECK(terms='b4run-us-release-notes-v1'),
            tree_sha256 text NOT NULL,expires_at timestamptz NOT NULL,closed boolean NOT NULL DEFAULT false,
            project_id uuid,writer_token uuid,accepted_at timestamptz
        );
        ALTER TABLE b4beta.offer ENABLE ROW LEVEL SECURITY;
        ALTER TABLE b4beta.offer FORCE ROW LEVEL SECURITY;
        CREATE VIEW b4beta.binding AS SELECT org_id,owner_id,grant_id,project_id,tree_sha256,
            expires_at,terms,false AS active,closed FROM b4beta.offer;
        GRANT USAGE ON SCHEMA b4beta TO b4hub_app;
        GRANT SELECT ON b4beta.offer,b4beta.binding TO b4hub_app;
        GRANT UPDATE(project_id,writer_token,accepted_at) ON b4beta.offer TO b4hub_app;")
        .execute(&f.admin.pool).await.unwrap();
    assert!(startup().await.is_err());
    f.check("usage", &Value::Null, 200).await;
    sqlx::raw_sql(include_str!("../beta-offer.sql"))
        .execute(&f.admin.pool)
        .await
        .unwrap();
    assert!(startup().await.is_ok());
    sqlx::raw_sql("ALTER TABLE b4beta.offer DISABLE TRIGGER fixed_binding;")
        .execute(&f.admin.pool)
        .await
        .unwrap();
    assert!(startup().await.is_err());
    sqlx::raw_sql(
        "ALTER TABLE b4beta.offer ENABLE TRIGGER fixed_binding;
        REVOKE UPDATE(accepted_generation) ON b4beta.offer FROM b4hub_app;",
    )
    .execute(&f.admin.pool)
    .await
    .unwrap();
    assert!(startup().await.is_err());
}

#[sqlx::test(migrations = false)]
async fn user_and_org_suspension_fence_transfers_phone_and_worker_without_signing_out(
    pool: PgPool,
) {
    use b4hub_db::accounts;
    let f = Test::setup(pool, Some(RESTORE.into()), true, true).await;
    let org = f.device.org_id;
    let user = f.device.user_id;
    let initial = payload(0, false, "saved");
    f.check("commit", &initial, 200).await;
    let tree = initial["treeSha256"].as_str().unwrap();
    let grant = approve(&f, tree, 2, Uuid::new_v4()).await;
    f.check(
        "preview-consent",
        &json!({"terms":V2,"treeSha256":tree,"grantId":grant,"maxSubmissions":2}),
        200,
    )
    .await;
    f.check("commit", &changed(payload(1, true, "saved"), ""), 200)
        .await;
    let code = f.check("phone-status", &json!({}), 200).await;
    let phone = || {
        let request = Request::builder()
            .uri("/v1/phone/status")
            .header(
                "Authorization",
                format!("Bearer {}", code["code"].as_str().unwrap()),
            )
            .body(Body::empty())
            .unwrap();
        f.router.clone().oneshot(request)
    };
    assert_eq!(f.authorized().await, [2]);
    assert_eq!(phone().await.unwrap().status(), 200);
    for account in [true, false] {
        let replacement = changed(payload(2, true, "pending"), "pending");
        let (route, body) = if account {
            ("commit", &replacement)
        } else {
            ("revisions/1", &Value::Null)
        };
        f.store.block.store(true, Ordering::SeqCst);
        let transfer = f.send(route, body, &f.device.token, 2);
        let suspend = async {
            f.store.entered.notified().await;
            if account {
                assert!(accounts::suspend_user(&f.admin, org, user, "user test")
                    .await
                    .unwrap());
            } else {
                assert!(accounts::suspend_org(&f.admin, org, "org test")
                    .await
                    .unwrap());
            }
            f.store.release.notify_one();
        };
        let ((status, response), ()) = tokio::time::timeout(Duration::from_secs(8), async {
            tokio::join!(transfer, suspend)
        })
        .await
        .unwrap();
        assert_eq!(status, 403);
        assert_eq!(response["error"]["details"]["code"], "account_suspended");
        let denied = f.check("usage", &Value::Null, 403).await;
        assert_eq!(denied["error"]["details"]["code"], "account_suspended");
        assert_eq!(phone().await.unwrap().status(), 403);
        assert!(f.authorized().await.is_empty());
        let mut tx = f.admin.tenant_tx(org).await.unwrap();
        let active: bool =
            sqlx::query_scalar("SELECT active FROM b4beta.binding WHERE grant_id=$1")
                .bind(grant)
                .fetch_one(&mut *tx)
                .await
                .unwrap();
        assert!(!active);
        tx.commit().await.unwrap();
        if account {
            assert!(accounts::resume_user(&f.admin, org, user).await.unwrap());
        } else {
            assert!(accounts::resume_org(&f.admin, org).await.unwrap());
        }
        assert_eq!(f.authorized().await, [2]);
        assert_eq!(phone().await.unwrap().status(), 200);
        assert_eq!(f.check("status", &Value::Null, 200).await["generation"], 2);
    }
}

#[sqlx::test(migrations = false)]
async fn hub_account_deletion_removes_sources_and_keeps_private_cleanup_metadata(pool: PgPool) {
    use b4hub_db::accounts::{self, Deletion, Principal};
    let f = Test::new(pool).await;
    let owner = Principal {
        org_id: f.device.org_id,
        user_id: f.device.user_id,
    };
    sqlx::query("UPDATE public.orgs SET personal=true, owner_user_id=$2 WHERE id=$1")
        .bind(owner.org_id)
        .bind(owner.user_id)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    f.check("commit", &payload(0, true, "saved"), 200).await;
    let pending = json!({"name":"attempt","grant":Uuid::new_v4()});
    sqlx::query("UPDATE b4projects.jobs SET state='unconfirmed',receipt=$1")
        .bind(&pending)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    let tokens = accounts::apple_tokens_to_revoke(&f.app, owner)
        .await
        .unwrap();
    assert!(matches!(
        accounts::delete_user(&f.app, owner, &tokens).await.unwrap(),
        Deletion::Deleted
    ));
    f.check("status", &Value::Null, 401).await;
    assert!(f.authorized().await.is_empty());
    let attempts: Vec<Value> =
        sqlx::query_scalar("SELECT receipt FROM b4projects.jobs WHERE source_generation IS NULL")
            .fetch_all(&f.admin.pool)
            .await
            .unwrap();
    assert_eq!(attempts, [pending]);
    assert_eq!(
        sqlx::query_scalar::<_, i64>("SELECT count(*) FROM b4projects.revisions")
            .fetch_one(&f.admin.pool)
            .await
            .unwrap(),
        0
    );
    assert_eq!(counted(&f, owner.user_id).await, (0, 0));
    assert_eq!(usage_rows(&f).await, 0);
}

/// Give the fixture's user, or with `None` its whole organization, a value for `key`.
async fn assign(f: &Test, user: Option<Uuid>, key: &str, value: Allowance) {
    entitlements::assign(&f.admin, f.device.org_id, user, key, value, None, None)
        .await
        .unwrap();
}

async fn refused(f: &Test, action: &str, body: &Value) {
    let denied = f.check(action, body, 409).await;
    assert!(denied.to_string().contains("project_quota"), "{denied}");
}

#[sqlx::test(migrations = false)]
async fn assigned_entitlements_raise_lower_and_remove_project_limits(pool: PgPool) {
    use Allowance::{Limit, Unlimited};
    let mut f = Test::new(pool).await;
    let user = Some(f.device.user_id);
    let source = payload(0, false, "one");
    assign(&f, user, PROJECTS_COUNT, Limit(0)).await;
    refused(&f, "commit", &source).await;
    assert_eq!(f.check("usage", &Value::Null, 200).await["projectLimit"], 0);
    assign(&f, user, PROJECTS_COUNT, Limit(1)).await;
    f.check("commit", &source, 200).await;
    f.id = Uuid::new_v4();
    refused(&f, "commit", &source).await;
    assert_eq!(f.check("usage", &Value::Null, 200).await["projectLimit"], 1);

    assign(&f, user, PROJECTS_COUNT, Limit(3)).await;
    f.check("commit", &source, 200).await;

    // Each limit applies alone: room for a project is not room for its bytes.
    f.id = Uuid::new_v4();
    assign(&f, user, PROJECTS_RETAINED_BYTES, Limit(1)).await;
    refused(&f, "commit", &source).await;
    assign(&f, user, PROJECTS_COUNT, Unlimited).await;
    assign(&f, user, PROJECTS_RETAINED_BYTES, Unlimited).await;
    f.check("commit", &source, 200).await;
    let usage = f.check("usage", &Value::Null, 200).await;
    assert_eq!(
        usage,
        json!({"projectCount":3,"projectLimit":null,"storedBytes":3 * (SHARED + 3),
        "storageLimitBytes":null,"queuedJobs":0,"inFlightJobs":0,"cleanupPending":0})
    );

    // An organization's value reaches its other users, but not one with their own.
    let other = enroll(&f.admin, &f.app, "fixture", "another", "macos").await;
    assign(&f, None, PROJECTS_COUNT, Limit(1)).await;
    assign(&f, None, PROJECTS_RETAINED_BYTES, Limit(500)).await;
    let theirs = f.check_as(&other, "usage", &Value::Null, 200).await;
    assert_eq!(theirs["projectLimit"], 1);
    assert_eq!(theirs["storageLimitBytes"], 500);
    for code in [200, 409] {
        f.id = Uuid::new_v4();
        f.check_as(&other, "pause", &pause_request(), code).await;
    }
    assert_eq!(f.check("usage", &Value::Null, 200).await, usage);
}

#[sqlx::test(migrations = false)]
async fn a_limit_beyond_the_signed_range_never_refuses(pool: PgPool) {
    let f = Test::new(pool).await;
    // An assignment cannot be this large. The hub's default can.
    for key in [PROJECTS_COUNT, PROJECTS_RETAINED_BYTES] {
        entitlements::set_default(&f.admin, key, Some(Allowance::Limit(u64::MAX)))
            .await
            .unwrap();
    }
    f.check("commit", &payload(0, false, "one"), 200).await;
    let usage = f.check("usage", &Value::Null, 200).await;
    assert_eq!(usage["projectLimit"], Value::Null);
    assert_eq!(usage["storageLimitBytes"], Value::Null);
    // The largest value an assignment accepts still fits, so it is reported.
    let user = Some(f.device.user_id);
    for key in [PROJECTS_COUNT, PROJECTS_RETAINED_BYTES] {
        assign(&f, user, key, Allowance::Limit(i64::MAX as u64)).await;
    }
    f.check(
        "commit",
        &changed(payload(1, false, "second"), "second"),
        200,
    )
    .await;
    let usage = f.check("usage", &Value::Null, 200).await;
    assert_eq!(usage["projectLimit"], i64::MAX);
    assert_eq!(usage["storageLimitBytes"], i64::MAX);
}

#[sqlx::test(migrations = false)]
async fn malformed_defaults_fail_growth_and_usage_instead_of_lifting_the_limits(pool: PgPool) {
    let mut f = Test::new(pool).await;
    let source = payload(0, false, "one");
    f.check("pause", &pause_request(), 200).await;
    sqlx::query(
        "INSERT INTO public.hub_settings (key,value)
         VALUES ('default_entitlements','{\"projects.count\":\"many\"}')",
    )
    .execute(&f.admin.pool)
    .await
    .unwrap();
    f.check("usage", &Value::Null, 500).await;
    f.check("pause", &pause_request(), 200).await;
    f.id = Uuid::new_v4();
    f.check("plan", &metadata(&source), 500).await;
    f.check("commit", &source, 500).await;
    f.check("pause", &pause_request(), 500).await;
    assert_stored(&f, 1, 0).await;
}

#[sqlx::test(migrations = false)]
async fn an_account_over_a_lowered_limit_can_still_pause_and_resave(pool: PgPool) {
    let mut f = Test::new(pool).await;
    let user = Some(f.device.user_id);
    for _ in 0..2 {
        f.id = Uuid::new_v4();
        f.check("commit", &payload(0, false, "one"), 200).await;
    }
    for key in [PROJECTS_COUNT, PROJECTS_RETAINED_BYTES] {
        assign(&f, user, key, Allowance::Limit(1)).await;
    }
    f.check("pause", &pause_request(), 200).await;
    // A new save of the same tree, whose objects the project already holds.
    let resumed = f
        .check("commit", &changed(payload(2, false, "one"), ""), 200)
        .await;
    assert_eq!(resumed["generation"], 3);
    let grown = changed(payload(3, false, "second"), "second");
    refused(&f, "plan", &metadata(&grown)).await;
    refused(&f, "commit", &grown).await;
    f.check("release", &handoff(&resumed), 200).await;
    f.id = Uuid::new_v4();
    refused(&f, "commit", &payload(0, false, "one")).await;
    refused(&f, "pause", &pause_request()).await;
    assert_stored(&f, 2, 2 * (SHARED + 3)).await;
}

#[sqlx::test(migrations = false)]
async fn a_request_repeating_one_object_counts_it_once(pool: PgPool) {
    let f = Test::new(pool).await;
    let user = Some(f.device.user_id);
    let mut body = payload(0, false, "repeated");
    let files = body["files"].as_array_mut().unwrap();
    let mut copy = files[3].clone();
    copy["path"] = json!("src/app/agent/z.ts");
    files.push(copy);
    let mut tree = Sha256::new();
    tree.update("b4-project-tree-v1\n");
    for file in files.iter() {
        let (path, sha) = (file["path"].as_str(), file["sha256"].as_str());
        tree.update(format!(
            "{}\t{}\t{}\t0\n",
            path.unwrap(),
            sha.unwrap(),
            file["size"]
        ));
    }
    body["treeSha256"] = json!(format!("{:x}", tree.finalize()));

    let bytes = SHARED + "repeated".len();
    let limit = |bytes: usize| Allowance::Limit(bytes as u64);
    assign(&f, user, PROJECTS_RETAINED_BYTES, limit(bytes - 1)).await;
    refused(&f, "commit", &body).await;
    assign(&f, user, PROJECTS_RETAINED_BYTES, limit(bytes)).await;
    f.check("commit", &body, 200).await;
    assert_stored(&f, 1, bytes).await;
}

/// The stored totals. An owner without a row has stored nothing.
async fn stored(f: &Test, owner: Uuid) -> (i64, i64) {
    sqlx::query_as("SELECT project_count,retained_bytes FROM b4projects.usage WHERE owner_id=$1")
        .bind(owner)
        .fetch_optional(&f.admin.pool)
        .await
        .unwrap()
        .unwrap_or_default()
}

/// How many owners have a row of totals. One that holds nothing should not.
async fn usage_rows(f: &Test) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM b4projects.usage")
        .fetch_one(&f.admin.pool)
        .await
        .unwrap()
}

/// The same totals read from every project and revision of the owner.
async fn counted(f: &Test, owner: Uuid) -> (i64, i64) {
    sqlx::query_as(
        "WITH heads AS (
             SELECT project_id FROM b4projects.projects WHERE owner_id=$1
         ), manifests AS (
             SELECT project_id,files FROM b4projects.revisions WHERE owner_id=$1
         ), objects AS (
             SELECT project_id,f->>'sha256',max((f->>'size')::integer) AS size
             FROM manifests, LATERAL jsonb_array_elements(files) f
             GROUP BY project_id,f->>'sha256'
         )
         SELECT (SELECT count(*) FROM heads),COALESCE(sum(size),0) FROM objects",
    )
    .bind(owner)
    .fetch_one(&f.admin.pool)
    .await
    .unwrap()
}

async fn assert_stored(f: &Test, projects: i64, bytes: usize) {
    let owner = f.device.user_id;
    let expected = (projects, i64::try_from(bytes).unwrap());
    assert_eq!(counted(f, owner).await, expected);
    assert_eq!(stored(f, owner).await, expected);
}

/// The distinct objects every `payload` shares: the configuration and `{}`.
const SHARED: usize = "export default {}".len() + "{}".len();

/// Add a revision holding one new object to every project, as an operator would: no tenant set.
async fn insert_revision(f: &Test, generation: i64, size: i64) {
    sqlx::query(
        "INSERT INTO b4projects.revisions
         (org_id,owner_id,project_id,generation,request_id,tree_sha256,files)
         SELECT org_id,owner_id,project_id,$1,gen_random_uuid(),tree_sha256,
             jsonb_build_array(jsonb_build_object('sha256',lpad($1::text,64,'0'),'size',$2))
         FROM b4projects.projects",
    )
    .bind(generation)
    .bind(size)
    .execute(&f.admin.pool)
    .await
    .unwrap();
}

/// Recount one organization, as `role` when given and otherwise as the test superuser.
async fn recount(f: &Test, org: Uuid, role: Option<&str>) -> i64 {
    let mut tx = f.admin.tenant_tx(org).await.unwrap();
    if let Some(role) = role {
        sqlx::query(&format!("SET LOCAL ROLE {role}"))
            .execute(&mut *tx)
            .await
            .unwrap();
    }
    let changed = sqlx::query_scalar("SELECT b4projects.recount_usage()")
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    changed
}

#[sqlx::test(migrations = false)]
async fn stored_usage_matches_the_revisions_it_summarises(pool: PgPool) {
    let mut f = Test::new(pool).await;
    assert_stored(&f, 0, 0).await;
    let first = payload(0, false, "one");
    f.check("commit", &first, 200).await;
    assert_stored(&f, 1, SHARED + 3).await;
    f.check(
        "commit",
        &changed(payload(1, false, "second"), "second"),
        200,
    )
    .await;
    assert_stored(&f, 1, SHARED + 9).await;
    f.check("commit", &changed(payload(2, false, "one"), "one"), 200)
        .await;
    assert_stored(&f, 1, SHARED + 9).await;
    // Another project stores its own copy of the same objects.
    f.id = Uuid::new_v4();
    f.check("commit", &first, 200).await;
    assert_stored(&f, 2, 2 * SHARED + 12).await;
    f.id = Uuid::new_v4();
    f.check("pause", &pause_request(), 200).await;
    assert_stored(&f, 3, 2 * SHARED + 12).await;
}

#[sqlx::test(migrations = false)]
async fn stored_usage_falls_when_projects_or_accounts_go(pool: PgPool) {
    let mut f = Test::new(pool).await;
    let removed = f.id;
    f.check("commit", &payload(0, false, "one"), 200).await;
    for text in ["second", "third"] {
        f.id = Uuid::new_v4();
        f.check("commit", &payload(0, false, text), 200).await;
    }
    assert_stored(&f, 3, 3 * SHARED + 14).await;
    sqlx::query("DELETE FROM b4projects.projects WHERE project_id=$1")
        .bind(removed)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    assert_stored(&f, 2, 2 * SHARED + 11).await;
    delete_device(&f).await;
    assert_stored(&f, 0, 0).await;
    assert_eq!(usage_rows(&f).await, 0);
}

/// Cascades through every project the device writes, with no tenant set.
async fn delete_device(f: &Test) {
    for table in ["enrollment_codes", "device_tokens"] {
        sqlx::query(&format!("DELETE FROM public.{table} WHERE org_id=$1"))
            .bind(f.device.org_id)
            .execute(&f.admin.pool)
            .await
            .unwrap();
    }
    sqlx::query("DELETE FROM public.devices WHERE id=$1")
        .bind(f.device.device_id)
        .execute(&f.admin.pool)
        .await
        .unwrap();
}

#[sqlx::test(migrations = false)]
async fn recount_repairs_one_organization_and_refuses_without_a_tenant(pool: PgPool) {
    let f = Test::new(pool).await;
    let other = enroll(&f.admin, &f.app, "outside", "stranger", "macos").await;
    f.check("commit", &payload(0, false, "one"), 200).await;
    sqlx::query(
        "INSERT INTO b4projects.projects
         (org_id,owner_id,project_id,writer_id,writer_revision,writer_token,generation,
          tree_sha256,paused,preview,preview_state)
         SELECT $1,$2,gen_random_uuid(),$3,writer_revision,writer_token,
             generation,tree_sha256,paused,preview,preview_state FROM b4projects.projects",
    )
    .bind(other.org_id)
    .bind(other.user_id)
    .bind(other.device_id)
    .execute(&f.admin.pool)
    .await
    .unwrap();
    assert_eq!(stored(&f, other.user_id).await, (1, 0));

    // Wrong totals for both, and for the first a lost, a stray and a resized object.
    sqlx::raw_sql(
        "DELETE FROM b4projects.objects WHERE size=3;
         UPDATE b4projects.objects SET size=1000 WHERE size=2;
         INSERT INTO b4projects.objects
             SELECT org_id,owner_id,project_id,'stray',5 FROM b4projects.objects LIMIT 1;
         UPDATE b4projects.usage SET project_count=7,retained_bytes=70;",
    )
    .execute(&f.admin.pool)
    .await
    .unwrap();

    // Never set, then set to nothing.
    for prepare in ["SELECT 1", "SELECT set_config('b4hub.org_id','',true)"] {
        let mut tx = f.admin.pool.begin().await.unwrap();
        sqlx::query(prepare).execute(&mut *tx).await.unwrap();
        let refused = sqlx::query("SELECT b4projects.recount_usage()")
            .execute(&mut *tx)
            .await
            .unwrap_err();
        assert!(refused.to_string().contains("b4hub.org_id"), "{refused}");
    }
    assert_eq!(stored(&f, f.device.user_id).await, (7, 70));

    assert_eq!(recount(&f, f.device.org_id, None).await, 1);
    assert_stored(&f, 1, SHARED + 3).await;
    let objects: i64 = sqlx::query_scalar("SELECT sum(size)::bigint FROM b4projects.objects")
        .fetch_one(&f.admin.pool)
        .await
        .unwrap();
    assert_eq!(objects, (SHARED + 3) as i64);
    assert_eq!(recount(&f, f.device.org_id, None).await, 0);
    assert_eq!(stored(&f, other.user_id).await, (7, 70));

    // The server can read the totals but neither write nor recount them.
    let rights: (bool, bool, bool) = sqlx::query_as(
        "SELECT bool_and(has_table_privilege('b4hub_app',t,'SELECT')),
                bool_or(has_table_privilege('b4hub_app',t,'INSERT,UPDATE,DELETE,TRUNCATE')),
                has_function_privilege('b4hub_app','b4projects.recount_usage()','EXECUTE')
         FROM unnest(ARRAY['b4projects.usage','b4projects.objects']) t",
    )
    .fetch_one(&f.admin.pool)
    .await
    .unwrap();
    assert_eq!(rights, (true, false, false));
}

/// Return once `sessions` of this test's database sessions wait for a lock.
async fn until_waiting(f: &Test, sessions: i64) {
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            let waiting: i64 = sqlx::query_scalar(
                "SELECT count(*) FROM pg_stat_activity
                 WHERE datname=current_database() AND wait_event_type='Lock'",
            )
            .fetch_one(&f.admin.pool)
            .await
            .unwrap();
            if waiting >= sessions {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("sessions wait for a lock");
}

#[sqlx::test(migrations = false)]
async fn recount_removes_the_rows_of_owners_that_hold_nothing(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("commit", &payload(0, false, "one"), 200).await;
    // The first was already right about holding nothing. The second was not.
    sqlx::query(
        "INSERT INTO b4projects.usage
         VALUES ($1,gen_random_uuid(),0,0),($1,gen_random_uuid(),2,5)",
    )
    .bind(f.device.org_id)
    .execute(&f.admin.pool)
    .await
    .unwrap();
    assert_eq!(recount(&f, f.device.org_id, None).await, 1);
    assert_eq!(usage_rows(&f).await, 1);
    assert_stored(&f, 1, SHARED + 3).await;
    // Totals of zero while every object is the wrong size.
    sqlx::raw_sql(
        "UPDATE b4projects.objects SET size=size+1;
         UPDATE b4projects.usage SET project_count=0,retained_bytes=0;",
    )
    .execute(&f.admin.pool)
    .await
    .unwrap();
    assert_eq!(recount(&f, f.device.org_id, None).await, 1);
    assert_stored(&f, 1, SHARED + 3).await;
}

#[sqlx::test(migrations = false)]
async fn a_commit_waits_for_an_open_recount_of_its_owner(pool: PgPool) {
    let mut f = Test::new(pool).await;
    f.check("commit", &payload(0, false, "one"), 200).await;
    sqlx::query("UPDATE b4projects.usage SET project_count=9,retained_bytes=9")
        .execute(&f.admin.pool)
        .await
        .unwrap();
    let mut operator = f.admin.tenant_tx(f.device.org_id).await.unwrap();
    let changed: i64 = sqlx::query_scalar("SELECT b4projects.recount_usage()")
        .fetch_one(&mut *operator)
        .await
        .unwrap();
    assert_eq!(changed, 1);
    // Another project, so what holds the save back is the owner's, not the project's.
    f.id = Uuid::new_v4();
    let second = payload(0, false, "second");
    let finish = async {
        until_waiting(&f, 1).await;
        let projects: i64 = sqlx::query_scalar("SELECT count(*) FROM b4projects.projects")
            .fetch_one(&f.admin.pool)
            .await
            .unwrap();
        assert_eq!(projects, 1, "the save waits until the recount commits");
        operator.commit().await.unwrap();
    };
    tokio::join!(f.check("commit", &second, 200), finish);
    assert_stored(&f, 2, 2 * SHARED + 9).await;
    assert_eq!(recount(&f, f.device.org_id, None).await, 0);
}

#[sqlx::test(migrations = false)]
async fn recount_waits_for_an_operator_write_instead_of_overwriting_it(pool: PgPool) {
    let f = Test::new(pool).await;
    f.check("commit", &payload(0, false, "one"), 200).await;
    // An operator statement takes no advisory lock. It has counted its object but not committed.
    let mut operator = f.admin.pool.begin().await.unwrap();
    sqlx::query(
        "INSERT INTO b4projects.revisions
         (org_id,owner_id,project_id,generation,request_id,tree_sha256,files)
         SELECT org_id,owner_id,project_id,100,gen_random_uuid(),tree_sha256,
             jsonb_build_array(jsonb_build_object('sha256',lpad('100',64,'0'),'size',40))
         FROM b4projects.projects",
    )
    .execute(&mut *operator)
    .await
    .unwrap();
    let finish = async {
        until_waiting(&f, 1).await;
        operator.commit().await.unwrap();
    };
    let (changed, ()) = tokio::join!(recount(&f, f.device.org_id, None), finish);
    assert_stored(&f, 1, SHARED + 43).await;
    assert_eq!(changed, 0);
}

#[sqlx::test(migrations = false)]
async fn a_total_that_drifted_low_never_blocks_a_delete(pool: PgPool) {
    let mut f = Test::new(pool).await;
    let owner = f.device.user_id;
    let removed = f.id;
    f.check("commit", &payload(0, false, "one"), 200).await;
    f.id = Uuid::new_v4();
    f.check("commit", &payload(0, false, "second"), 200).await;
    sqlx::query("UPDATE b4projects.usage SET project_count=0,retained_bytes=0")
        .execute(&f.admin.pool)
        .await
        .unwrap();
    sqlx::query("DELETE FROM b4projects.projects WHERE project_id=$1")
        .bind(removed)
        .execute(&f.admin.pool)
        .await
        .unwrap();
    assert_eq!(stored(&f, owner).await, (0, 0));
    assert_eq!(recount(&f, f.device.org_id, None).await, 1);
    assert_stored(&f, 1, SHARED + 6).await;
}

#[sqlx::test(migrations = false)]
async fn usage_triggers_work_for_an_owner_that_cannot_bypass_row_security(pool: PgPool) {
    let f = Arc::new(Test::new(pool).await);
    // Roles are cluster-wide, so the name is unique and the role is dropped below,
    // also when a check fails.
    let role = format!("b4p_owner_{}", Uuid::new_v4().simple());
    sqlx::raw_sql(&format!(
        "CREATE ROLE {role} NOSUPERUSER NOBYPASSRLS;
         DO $$
         DECLARE statement text;
         BEGIN
             FOR statement IN
                 SELECT format('ALTER TABLE %s OWNER TO {role}', oid::regclass) FROM pg_class
                 WHERE relnamespace='b4projects'::regnamespace AND relkind='r'
                 UNION ALL
                 SELECT format('ALTER FUNCTION %s OWNER TO {role}', oid::regprocedure) FROM pg_proc
                 WHERE pronamespace='b4projects'::regnamespace
                 UNION ALL SELECT 'ALTER SCHEMA b4projects OWNER TO {role}'
             LOOP EXECUTE statement; END LOOP;
         END $$;"
    ))
    .execute(&f.admin.pool)
    .await
    .unwrap();

    let checks = tokio::spawn(count_as_owner(f.clone(), role.clone())).await;
    sqlx::raw_sql(&format!(
        "REASSIGN OWNED BY {role} TO CURRENT_USER; DROP ROLE {role};"
    ))
    .execute(&f.admin.pool)
    .await
    .unwrap();
    if let Err(failed) = checks {
        std::panic::resume_unwind(failed.into_panic());
    }
}

/// The totals stay right when `role` owns the schema.
async fn count_as_owner(f: Arc<Test>, role: String) {
    f.check("commit", &payload(0, false, "one"), 200).await;
    assert_stored(&f, 1, SHARED + 3).await;
    insert_revision(&f, 100, 40).await;
    assert_stored(&f, 1, SHARED + 43).await;
    // Counting a row leaves the caller's own tenant setting as it was.
    let elsewhere = Uuid::new_v4();
    let mut tx = f.admin.tenant_tx(elsewhere).await.unwrap();
    sqlx::query("DELETE FROM b4projects.objects WHERE size=40")
        .execute(&mut *tx)
        .await
        .unwrap();
    let tenant: String = sqlx::query_scalar("SELECT current_setting('b4hub.org_id')")
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    assert_eq!(tenant, elsewhere.to_string());
    tx.commit().await.unwrap();
    assert_eq!(stored(&f, f.device.user_id).await, (1, (SHARED + 3) as i64));

    assert_eq!(recount(&f, f.device.org_id, Some(&role)).await, 1);
    assert_stored(&f, 1, SHARED + 43).await;
    assert_eq!(recount(&f, f.device.org_id, Some(&role)).await, 0);
    delete_device(&f).await;
    assert_stored(&f, 0, 0).await;
}
