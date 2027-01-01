//! Standalone companion. No fallback to hosted accounts or AWS resources.
use b4hub_db::Db;

#[tokio::main]
async fn main() -> Result<(), &'static str> {
    let url =
        std::env::var("B4HUB_PROJECT_STORAGE_URL").map_err(|_| "set B4HUB_PROJECT_STORAGE_URL")?;
    let token = std::env::var("B4HUB_PROJECT_STORAGE_TOKEN")
        .map_err(|_| "set B4HUB_PROJECT_STORAGE_TOKEN")?;
    let database = std::env::var("DATABASE_URL").map_err(|_| "set DATABASE_URL")?;
    b4hub_db::migrate::validate_app_url(&database)?;
    let port: u16 = std::env::var("B4HUB_PROJECT_PORT")
        .unwrap_or_else(|_| "8081".to_owned())
        .parse()
        .map_err(|_| "invalid B4HUB_PROJECT_PORT")?;
    let db = Db::connect(&database)
        .await
        .map_err(|_| "Hub database unavailable")?;
    let ready: bool = sqlx::query_scalar(
        "SELECT current_user='b4hub_app' AND NOT rolsuper AND NOT rolbypassrls
         AND to_regclass('b4projects.job_status') IS NOT NULL
         AND to_regclass('b4projects.usage') IS NOT NULL
         AND to_regclass('b4projects.objects') IS NOT NULL
         AND (SELECT count(*) FROM pg_trigger WHERE tgenabled IN ('O','A')
              AND (tgrelid,tgname) IN (
                  (to_regclass('b4projects.projects'),'count_project'),
                  (to_regclass('b4projects.revisions'),'record_objects'),
                  (to_regclass('b4projects.objects'),'count_added'),
                  (to_regclass('b4projects.objects'),'count_removed')))=4
         AND (SELECT count(*) FROM information_schema.columns
              WHERE table_schema='public' AND table_name IN ('users','orgs')
                AND column_name='suspended_at')=2
         AND EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema='b4projects' AND table_name='projects'
                       AND column_name='writer_generation')
         FROM pg_roles WHERE rolname=current_user",
    )
    .fetch_one(&db.pool)
    .await
    .map_err(|_| "cannot verify Hub role")?;
    if !ready {
        return Err(
            "apply Hub migration 0029 and the current project schema, and use the unprivileged Hub role; an older project install cannot be upgraded, recreate it",
        );
    }
    let restore_token = std::env::var("B4HUB_PROJECT_RESTORE_TOKEN").ok();
    let app = if std::env::var_os("B4HUB_INVITED_ORG").is_some()
        || std::env::var_os("B4HUB_INVITED_OWNER").is_some()
    {
        let id = |name| {
            std::env::var(name)
                .ok()
                .and_then(|v| uuid::Uuid::parse_str(&v).ok())
                .filter(|id| !id.is_nil())
                .ok_or("both beta account pins required")
        };
        let pair = (id("B4HUB_INVITED_ORG")?, id("B4HUB_INVITED_OWNER")?);
        b4_project_hub::invited_router(db, &url, token, restore_token, pair).await?
    } else if std::env::var("B4HUB_PHONE_STATUS").as_deref() == Ok("1") {
        b4_project_hub::router_with_phone_status(db, &url, token, restore_token)?
    } else {
        b4_project_hub::router(db, &url, token, restore_token)?
    };
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port))
        .await
        .map_err(|_| "cannot bind project listener")?;
    axum::serve(listener, app)
        .await
        .map_err(|_| "project listener stopped")
}
