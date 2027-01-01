//! Loopback-only synthetic Mac with a disposable revision database and
//! restricted worker role. Refuses targets outside the test cluster.
use b4hub_db::{devices, orgs, Db};
use serde_json::json;
use std::env::var;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::Path;
use std::time::Duration;
use tokio::signal::unix::{signal, SignalKind};
use uuid::Uuid;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
#[tokio::main]
async fn main() -> std::process::ExitCode {
    match run().await {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(_) => {
            eprintln!("Fixture unavailable. Check the private directory, test database, storage and listener.");
            std::process::ExitCode::FAILURE
        }
    }
}

async fn run() -> Result<()> {
    let root = fs::canonicalize(var("TEST_DIRECTORY")?)?;
    if fs::metadata(&root)?.permissions().mode() & 0o077 != 0
        || root.join("fixture.json").try_exists()?
    {
        return Err("use a private directory without a fixture".into());
    }
    let storage = url::Url::parse(&var("B4HUB_PROJECT_STORAGE_URL")?)?;
    if storage.host_str() != Some("127.0.0.1") || storage.scheme() != "http" {
        return Err("test storage must use IPv4 loopback".into());
    }
    let database = var("DATABASE_URL")?;
    let port: u16 = database
        .strip_prefix("postgres://postgres@127.0.0.1:")
        .and_then(|s| s.strip_suffix("/postgres"))
        .ok_or("test cluster required")?
        .parse()?;
    if !(54400..55400).contains(&port) {
        return Err("test port required".into());
    }
    let cluster = Db::connect(&database).await?;
    let raw: String = sqlx::query_scalar("SHOW data_directory")
        .fetch_one(&cluster.pool)
        .await?;
    let data = fs::canonicalize(raw)?;
    let dir = data.parent().ok_or("test cluster required")?;
    if !data.ends_with("data")
        || !dir
            .file_name()
            .and_then(|x| x.to_str())
            .is_some_and(|x| x.starts_with("b4hub-test-"))
        || fs::read_to_string(dir.join("port"))?.trim() != port.to_string()
    {
        return Err("test cluster required".into());
    }
    let name = format!("b4p_{}", Uuid::new_v4().simple());
    let role = format!("{name}_worker");
    let create = format!("CREATE DATABASE {name}");
    sqlx::query(&create).execute(&cluster.pool).await?;
    let result = serve(&root, port, &name, &role).await;
    sqlx::query(&format!("DROP DATABASE {name} WITH (FORCE)"))
        .execute(&cluster.pool)
        .await?;
    sqlx::query(&format!("DROP ROLE IF EXISTS {role}"))
        .execute(&cluster.pool)
        .await?;
    result
}

async fn serve(root: &Path, port: u16, name: &str, role: &str) -> Result<()> {
    let base = format!("127.0.0.1:{port}/{name}");
    let admin_url = format!("postgres://postgres@{base}");
    let app_url = format!("postgres://b4hub_app:pw-test@{base}");
    b4hub_db::migrate::run(&admin_url, &app_url).await?;
    let admin = Db::connect(&admin_url).await?;
    let app = Db::connect(&app_url).await?;
    sqlx::raw_sql(include_str!("../schema.sql"))
        .execute(&admin.pool)
        .await?;
    sqlx::raw_sql(&format!(
        "CREATE ROLE {role} LOGIN NOSUPERUSER NOBYPASSRLS;
         GRANT USAGE ON SCHEMA b4projects TO {role};
         GRANT SELECT ON b4projects.jobs,b4projects.authorized_jobs,b4projects.revisions TO {role};
         GRANT SELECT(org_id,owner_id,project_id,generation,preview,preview_state),
            UPDATE(preview_state) ON b4projects.projects TO {role};
         GRANT UPDATE(state,receipt,updated_at) ON b4projects.jobs TO {role};"
    ))
    .execute(&admin.pool)
    .await?;
    let user = orgs::seed(
        &admin,
        "local",
        "Fixture",
        "tester",
        "Tester",
        "test@example.test",
    )
    .await?;
    let code = devices::create_enrollment_code(
        &admin,
        user.org_id,
        user.user_id,
        Duration::from_secs(120),
    )
    .await?;
    let mac = devices::redeem(&app, &code, "Test Mac", "macos").await?;
    let reader_code = devices::create_enrollment_code(
        &admin,
        user.org_id,
        user.user_id,
        Duration::from_secs(120),
    )
    .await?;
    let reader = devices::redeem(&app, &reader_code, "Reader Mac", "macos").await?;
    let origin = var("B4HUB_PROJECT_STORAGE_URL")?;
    let token = var("B4HUB_PROJECT_STORAGE_TOKEN")?;
    let restore = var("B4HUB_PROJECT_RESTORE_TOKEN").ok();
    let router = if var("B4_TEST_OFFER").as_deref() == Ok("local-only") {
        sqlx::raw_sql(include_str!("../beta-offer.sql"))
            .execute(&admin.pool)
            .await?;
        sqlx::raw_sql(&format!(
            "GRANT USAGE ON SCHEMA b4beta TO {role};
             GRANT SELECT ON b4beta.binding TO {role};"
        ))
        .execute(&admin.pool)
        .await?;
        b4_project_hub::invited_router(app, &origin, token, restore, (user.org_id, user.user_id))
            .await?
    } else {
        b4_project_hub::router(app, &origin, token, restore)?
    };
    let listen = var("B4HUB_PROJECT_PORT")
        .unwrap_or_else(|_| "0".into())
        .parse::<u16>()?;
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", listen)).await?;
    let mut terminate = signal(SignalKind::terminate())?;
    let body = json!({"org":user.org_id,"owner":user.user_id,"device":mac.device_id,"token":mac.token,
        "readerDevice": reader.device_id, "readerToken": reader.token,
        "workerUrl":format!("postgres://{role}@{base}"),"hubUrl":format!("http://{}",listener.local_addr()?)});
    let tmp = root.join(format!("{name}.tmp"));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&tmp)?;
    file.write_all(body.to_string().as_bytes())?;
    file.sync_all()?;
    let ready = root.join("fixture.json");
    fs::hard_link(&tmp, &ready)?;
    fs::remove_file(tmp)?;
    let result = axum::serve(listener, router)
        .with_graceful_shutdown(async move {
            tokio::select! { _=tokio::signal::ctrl_c()=>(), _=terminate.recv()=>() }
        })
        .await;
    fs::remove_file(ready)?;
    result?;
    Ok(())
}
