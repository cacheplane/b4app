//! The operator's `window` commands against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use b4hub::cli::{self, Cli, CliError, Command, Settings};
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, HISTORY_SERVED_DAYS};
use b4hub_core::window::cutoff;
use b4hub_db::{devices, entitlements, orgs, Db};
use clap::Parser;
use common::{admin_url, migrated};
use sqlx::types::Uuid;
use sqlx::PgPool;

/// Runs a command line such as `window recompute` and returns the text it would print.
async fn text(db: &Db, line: &str) -> Result<String, CliError> {
    let args = ["b4hub"].into_iter().chain(line.split_whitespace());
    match Cli::try_parse_from(args).unwrap().command {
        Command::Window { action } => cli::run_window(action, db).await.map(|r| r.text),
        other => panic!("not an operator command under test: {other:?}"),
    }
}

struct Account {
    org_id: Uuid,
    user_id: Uuid,
    device_id: Uuid,
}

async fn account(admin: &Db, org: &str, username: &str) -> Account {
    let seeded = orgs::seed(admin, org, org, username, username, "someone@example.com")
        .await
        .unwrap();
    let ttl = Duration::from_secs(600);
    let code = devices::create_enrollment_code(admin, seeded.org_id, seeded.user_id, ttl)
        .await
        .unwrap();
    let mac = devices::redeem(admin, &code, "Mac", "macos").await.unwrap();
    Account {
        org_id: mac.org_id,
        user_id: mac.user_id,
        device_id: mac.device_id,
    }
}

async fn allow(admin: &Db, who: &Account, key: &'static str, limit: u64) {
    let (user, value) = (Some(who.user_id), Allowance::Limit(limit));
    entitlements::assign(admin, who.org_id, user, key, value, None, None)
        .await
        .unwrap();
}

fn days_ago(days: u64) -> String {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    cutoff(now.as_secs() as i64, days)
}

/// Stores a thread with no items, and its row in the window as given.
async fn thread(admin: &Db, who: &Account, id: &str, activity: &str, bytes: i64, served: bool) {
    sqlx::query(
        "INSERT INTO \"threads\" (\"id\", \"title\", \"createdAt\", org_id, user_id, \
                                  device_id, owner_device_id) \
         VALUES ($1, 'SECRET', $2, $3, $4, $5, $5)",
    )
    .bind(id)
    .bind(activity)
    .bind(who.org_id)
    .bind(who.user_id)
    .bind(who.device_id)
    .execute(&admin.pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO thread_window \
         (org_id, user_id, thread_id, last_activity, transcript_bytes, served) \
         VALUES ($1, $2, $3, $4, $5, $6)",
    )
    .bind(who.org_id)
    .bind(who.user_id)
    .bind(id)
    .bind(activity)
    .bind(bytes)
    .bind(served)
    .execute(&admin.pool)
    .await
    .unwrap();
}

async fn set(admin: &Db, id: &str, assignment: &str) {
    let changed = sqlx::query(&format!(
        "UPDATE \"threads\" SET {assignment} WHERE \"id\" = $1"
    ))
    .bind(id)
    .execute(&admin.pool)
    .await
    .unwrap();
    assert_eq!(changed.rows_affected(), 1);
}

/// Every row of the window, to compare before and after a command that must not write.
async fn stored(admin: &Db) -> Vec<String> {
    sqlx::query_scalar("SELECT w::text FROM thread_window w ORDER BY w::text")
        .fetch_all(&admin.pool)
        .await
        .unwrap()
}

const SHOW: &str = "window show --org o --user ada";

#[sqlx::test(migrations = false)]
async fn show_totals(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = account(&admin, "o", "ada").await;
    assert_eq!(
        text(&admin, SHOW).await.unwrap(),
        "history.servedDays unlimited fallback\n\
         history.servedBytes unlimited fallback\n\
         threads served 0\n\
         threads withheld 0\n\
         bytes served 0 of unlimited"
    );

    allow(&admin, &ada, HISTORY_SERVED_DAYS, 30).await;
    default_bytes(&admin, 1000).await;
    thread(&admin, &ada, "a", &days_ago(1), 600, true).await;
    thread(&admin, &ada, "b", &days_ago(2), 300, true).await;
    // A size that drifted below zero takes nothing off the total.
    thread(&admin, &ada, "c", &days_ago(3), -50, true).await;
    thread(&admin, &ada, "d", &days_ago(40), 70, false).await;
    // Another user's threads are not counted.
    let eve = account(&admin, "o", "eve").await;
    thread(&admin, &eve, "e", &days_ago(1), 5, true).await;
    assert_eq!(
        text(&admin, SHOW).await.unwrap(),
        "history.servedDays 30 user\n\
         history.servedBytes 1000 default\n\
         threads served 3\n\
         threads withheld 1\n\
         bytes served 900 of 1000"
    );
}

async fn default_bytes(admin: &Db, limit: u64) {
    entitlements::set_default(admin, HISTORY_SERVED_BYTES, Some(Allowance::Limit(limit)))
        .await
        .unwrap();
}

#[sqlx::test(migrations = false)]
async fn show_one_thread_says_why(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = account(&admin, "o", "ada").await;
    allow(&admin, &ada, HISTORY_SERVED_DAYS, 30).await;
    allow(&admin, &ada, HISTORY_SERVED_BYTES, 100).await;
    thread(&admin, &ada, "recent", &days_ago(1), 40, true).await;
    // Unknown activity counts as inside the days.
    thread(&admin, &ada, "undated", "", 10, true).await;
    thread(&admin, &ada, "undated-large", "", 101, false).await;
    thread(&admin, &ada, "large", &days_ago(2), 101, false).await;
    thread(&admin, &ada, "old", &days_ago(31), 1, false).await;
    // Too old and too large: the days are the reason.
    thread(&admin, &ada, "old-large", &days_ago(31), 101, false).await;
    // Pinned threads are not held to the days.
    thread(&admin, &ada, "pinned", &days_ago(31), 1, true).await;
    thread(&admin, &ada, "pinned-large", &days_ago(31), 101, false).await;
    for id in ["pinned", "pinned-large"] {
        set(&admin, id, "\"pinned\" = true").await;
    }
    // Deleted, by the user or by the hub, comes before any other reason.
    thread(&admin, &ada, "user-deleted", &days_ago(31), 101, false).await;
    set(&admin, "user-deleted", "\"userDeletedAt\" = 'x'").await;
    thread(&admin, &ada, "hub-deleted", &days_ago(1), 1, false).await;
    set(&admin, "hub-deleted", "deleted_at = now()").await;

    let before = stored(&admin).await;
    for (id, answer) in [
        ("recent", "served"),
        ("undated", "served"),
        ("undated-large", "withheld: does not fit the size"),
        ("large", "withheld: does not fit the size"),
        ("old", "withheld: outside the days"),
        ("old-large", "withheld: outside the days"),
        ("pinned", "served"),
        ("pinned-large", "withheld: does not fit the size"),
        ("user-deleted", "withheld: deleted"),
        ("hub-deleted", "withheld: deleted"),
    ] {
        let shown = text(&admin, &format!("{SHOW} --thread {id}")).await;
        assert_eq!(shown.unwrap(), answer, "{id}");
    }
    assert_eq!(stored(&admin).await, before);
}

#[sqlx::test(migrations = false)]
async fn show_says_when_the_stored_state_is_out_of_date(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = account(&admin, "o", "ada").await;
    thread(&admin, &ada, "old", &days_ago(31), 1, true).await;
    thread(&admin, &ada, "back", &days_ago(1), 1, false).await;
    thread(&admin, &ada, "deleted", &days_ago(1), 1, true).await;
    set(&admin, "deleted", "deleted_at = now()").await;
    let show = async |id: &str| {
        text(&admin, &format!("{SHOW} --thread {id}"))
            .await
            .unwrap()
    };
    let back = "withheld\nout of date: now served; the next push or recompute will change it";

    // With no limit at all every thread is served. A deleted one is recorded so too, and is
    // reported as withheld, with nothing said to be out of date: no recompute will change it.
    let before = stored(&admin).await;
    assert_eq!(show("old").await, "served");
    assert_eq!(show("deleted").await, "withheld: deleted");
    assert_eq!(
        text(&admin, SHOW).await.unwrap(),
        "history.servedDays unlimited fallback\n\
         history.servedBytes unlimited fallback\n\
         threads served 1\n\
         threads withheld 2\n\
         bytes served 1 of unlimited"
    );
    assert_eq!(show("back").await, back);

    allow(&admin, &ada, HISTORY_SERVED_DAYS, 30).await;
    assert_eq!(
        show("old").await,
        "served\nout of date: now withheld: outside the days; \
         the next push or recompute will change it"
    );
    assert_eq!(show("back").await, back);
    assert_eq!(stored(&admin).await, before);

    text(&admin, "window recompute").await.unwrap();
    assert_eq!(show("old").await, "withheld: outside the days");
    assert_eq!(show("back").await, "served");
    assert_eq!(show("deleted").await, "withheld: deleted");
}

#[sqlx::test(migrations = false)]
async fn recompute_reports_changes_and_drift(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    assert_eq!(
        text(&admin, "window recompute").await.unwrap(),
        "0 changed, 0 corrected"
    );
    let ada = account(&admin, "one", "ada").await;
    let grace = account(&admin, "two", "grace").await;
    for who in [&ada, &grace] {
        allow(&admin, who, HISTORY_SERVED_DAYS, 30).await;
    }
    thread(&admin, &ada, "old-1", &days_ago(40), 0, true).await;
    thread(&admin, &ada, "old-2", &days_ago(40), 0, true).await;
    thread(&admin, &ada, "back", &days_ago(1), 0, false).await;
    // No thread here has an item, so any size is drift.
    thread(&admin, &ada, "wrong", &days_ago(1), 7, true).await;
    thread(&admin, &grace, "old-3", &days_ago(40), 5, true).await;

    // One org only, then every org.
    assert_eq!(
        text(&admin, "window recompute --org one").await.unwrap(),
        "corrected one ada wrong from 7 to 0\n\
         changed one ada: 1 now served, 2 now withheld\n\
         3 changed, 1 corrected"
    );
    assert_eq!(
        text(&admin, "window recompute").await.unwrap(),
        "corrected two grace old-3 from 5 to 0\n\
         changed two grace: 0 now served, 1 now withheld\n\
         1 changed, 1 corrected"
    );
    assert_eq!(
        text(&admin, "window recompute").await.unwrap(),
        "0 changed, 0 corrected"
    );
}

#[sqlx::test(migrations = false)]
async fn recompute_continues_past_an_org_that_fails(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    // `orgs::list` is oldest first, so the failing org comes before the one still recomputed.
    let broken = account(&admin, "broken", "ada").await;
    let fine = account(&admin, "fine", "grace").await;
    thread(&admin, &broken, "a", &days_ago(1), 5, true).await;
    thread(&admin, &fine, "b", &days_ago(1), 7, true).await;
    for statement in [
        "CREATE FUNCTION refuse() RETURNS trigger LANGUAGE plpgsql AS \
         $$ BEGIN RAISE EXCEPTION 'refused by the test'; END $$"
            .to_string(),
        format!(
            "CREATE TRIGGER refuse BEFORE UPDATE ON thread_window FOR EACH ROW \
             WHEN (NEW.org_id = '{}') EXECUTE FUNCTION refuse()",
            broken.org_id
        ),
    ] {
        sqlx::query(&statement).execute(&admin.pool).await.unwrap();
    }

    let error = text(&admin, "window recompute").await.unwrap_err();
    assert_eq!(error.exit_code(), 1);
    assert_eq!(error.to_string(), "1 of 2 orgs could not be recomputed");
    let CliError::RecomputeIncomplete { report, .. } = error else {
        panic!("expected an incomplete recompute");
    };
    let report = report.text;
    let lines: Vec<_> = report.lines().collect();
    assert_eq!(lines.len(), 3, "{report}");
    assert!(lines[0].starts_with("failed broken: "), "{report}");
    assert_eq!(lines[1], "corrected fine grace b from 7 to 0");
    assert_eq!(lines[2], "0 changed, 1 corrected");
}

#[sqlx::test(migrations = false)]
async fn an_unknown_org_or_user_is_an_error(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    account(&admin, "o", "ada").await;
    // A user of another org, and their thread, are unknown in this one.
    let eve = account(&admin, "elsewhere", "eve").await;
    thread(&admin, &eve, "eves", &days_ago(1), 1, true).await;
    for (line, flag, named) in [
        ("window show --org ghost --user ada", "--org", "ghost"),
        ("window show --org o --user eve", "--user", "eve"),
        (
            "window show --org o --user ada --thread eves",
            "--thread",
            "eves",
        ),
        ("window recompute --org ghost", "--org", "ghost"),
    ] {
        let error = text(&admin, line).await.unwrap_err();
        assert!(
            matches!(&error, CliError::Config(e) if e.name == flag),
            "{line}: {error}"
        );
        assert!(error.to_string().contains(named), "{line}: {error}");
        assert_eq!(error.exit_code(), 2);
    }
}

#[sqlx::test(migrations = false)]
async fn the_commands_connect_with_the_admin_url(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    account(&admin, "o", "ada").await;
    let run = |settings: Settings, line: &'static str| async move {
        let args = ["b4hub"].into_iter().chain(line.split_whitespace());
        cli::run(Cli::try_parse_from(args).unwrap(), &settings).await
    };
    for line in [SHOW, "window recompute"] {
        // The serving role's URL is never a substitute.
        let app_only = Settings::from_pairs([("DATABASE_URL", common::app_url(&pool))]);
        let error = run(app_only, line).await.unwrap_err();
        assert!(matches!(&error, CliError::Config(e) if e.name == "DATABASE_ADMIN_URL"));
        let settings = Settings::from_pairs([("DATABASE_ADMIN_URL", admin_url(&pool))]);
        run(settings, line).await.unwrap();
    }
}
