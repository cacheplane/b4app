//! What the operator commands print with `--json`, against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub::cli::{self, Cli, CliError, Command, Report, Settings};
use b4hub_db::orgs::{self, SeedOutcome};
use b4hub_db::{devices, Db};
use clap::Parser;
use common::migrated;
use serde_json::{json, Value};
use sqlx::PgPool;

async fn run(db: &Db, line: &str) -> Result<Report, CliError> {
    let operator = cli::operator(Some("tester"), &Settings::default())?;
    let args = ["b4hub"].into_iter().chain(line.split_whitespace());
    match Cli::try_parse_from(args).unwrap().command {
        Command::Entitlements { action } => {
            cli::run_entitlements(action, db, Some(&operator)).await
        }
        Command::Usage { action } => cli::run_usage(action, db).await,
        Command::Window { action } => cli::run_window(action, db).await,
        Command::Maintenance { action } => cli::run_maintenance(action, db).await,
        Command::Protocol { action } => cli::run_protocol(action, db).await,
        other => panic!("not an operator command under test: {other:?}"),
    }
}

/// The document `--json` prints, parsed from the rendered text.
fn parsed(report: &Report) -> Value {
    serde_json::from_str(&report.render(true)).unwrap()
}

async fn json(db: &Db, line: &str) -> Value {
    parsed(&run(db, line).await.unwrap())
}

async fn seeded(admin: &Db, org: &str, username: &str) -> SeedOutcome {
    orgs::seed(admin, org, org, username, username, "someone@example.com")
        .await
        .unwrap()
}

async fn set_stored_bytes(admin: &Db, who: &SeedOutcome, bytes: i64) {
    sqlx::query("INSERT INTO user_usage (org_id, user_id, stored_bytes) VALUES ($1, $2, $3)")
        .bind(who.org_id)
        .bind(who.user_id)
        .bind(bytes)
        .execute(&admin.pool)
        .await
        .unwrap();
}

/// Stores a thread with no items and unknown activity, and its row in the window as given.
async fn thread(admin: &Db, who: &SeedOutcome, id: &str, bytes: i64, served: bool) {
    let ttl = Duration::from_secs(600);
    let code = devices::create_enrollment_code(admin, who.org_id, who.user_id, ttl)
        .await
        .unwrap();
    let mac = devices::redeem(admin, &code, "Mac", "macos").await.unwrap();
    sqlx::query(
        "INSERT INTO \"threads\" (\"id\", \"title\", \"createdAt\", org_id, user_id, \
                                  device_id, owner_device_id) \
         VALUES ($1, 'SECRET', '', $2, $3, $4, $4)",
    )
    .bind(id)
    .bind(who.org_id)
    .bind(who.user_id)
    .bind(mac.device_id)
    .execute(&admin.pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO thread_window \
         (org_id, user_id, thread_id, last_activity, transcript_bytes, served) \
         VALUES ($1, $2, $3, '', $4, $5)",
    )
    .bind(who.org_id)
    .bind(who.user_id)
    .bind(id)
    .bind(bytes)
    .bind(served)
    .execute(&admin.pool)
    .await
    .unwrap();
}

/// Makes every write of `table` for the org fail.
async fn refuse_writes(admin: &Db, table: &str, who: &SeedOutcome) {
    for statement in [
        "CREATE FUNCTION refuse() RETURNS trigger LANGUAGE plpgsql AS \
         $$ BEGIN RAISE EXCEPTION 'refused by the test'; END $$"
            .to_string(),
        format!(
            "CREATE TRIGGER refuse BEFORE INSERT OR UPDATE ON {table} FOR EACH ROW \
             WHEN (NEW.org_id = '{}') EXECUTE FUNCTION refuse()",
            who.org_id
        ),
    ] {
        sqlx::query(&statement).execute(&admin.pool).await.unwrap();
    }
}

#[test]
fn json_is_a_global_flag() {
    for args in [
        ["b4hub", "usage", "top", "--json"],
        ["b4hub", "--json", "usage", "top"],
    ] {
        assert!(Cli::try_parse_from(args).unwrap().json, "{args:?}");
    }
    assert!(!Cli::try_parse_from(["b4hub", "usage", "top"]).unwrap().json);
}

#[sqlx::test(migrations = false)]
async fn usage_top_prints_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    assert_eq!(json(&admin, "usage top").await, json!({ "users": [] }));
    let ada = seeded(&admin, "o", "ada").await;
    let grace = seeded(&admin, "two", "grace").await;
    set_stored_bytes(&admin, &ada, 7).await;
    set_stored_bytes(&admin, &grace, 5_000_000_000).await;

    let report = run(&admin, "usage top").await.unwrap();
    assert_eq!(
        parsed(&report),
        json!({ "users": [
            { "org": "two", "username": "grace", "storedBytes": 5_000_000_000_u64 },
            { "org": "o", "username": "ada", "storedBytes": 7 },
        ] })
    );
    // Without the flag it is the text.
    assert_eq!(report.render(false), "two grace 5000000000\no ada 7");
}

#[sqlx::test(migrations = false)]
async fn usage_show_and_recount_print_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    let show = "usage show --org o --user ada";
    assert_eq!(
        json(&admin, show).await,
        json!({ "org": "o", "username": "ada", "storedBytes": 0, "recountedAt": null })
    );
    set_stored_bytes(&admin, &ada, 7).await;
    assert_eq!(
        json(&admin, "usage recount").await,
        json!({
            "changed": true,
            "corrections": [
                { "org": "o", "username": "ada", "recordedBytes": 7, "actualBytes": 0 },
            ],
            "failures": [],
        })
    );
    assert_eq!(
        json(&admin, "usage recount").await,
        json!({ "changed": false, "corrections": [], "failures": [] })
    );
    let shown = json(&admin, show).await;
    assert!(
        shown["recountedAt"].as_str().unwrap().ends_with('Z'),
        "{shown}"
    );
}

#[sqlx::test(migrations = false)]
async fn entitlements_show_prints_each_key_with_its_source(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    let show = "entitlements show --org o --user ada";
    // `fallback` is the text's word for a key that nothing configures.
    let shown = json(&admin, show).await;
    assert_eq!(shown["assignments"], json!([]));
    assert_eq!(
        shown["entitlements"][0],
        json!({ "key": "history.servedDays", "value": "unlimited", "source": "fallback" })
    );

    for line in [
        "entitlements defaults set --key history.servedDays --value 30",
        "entitlements assign --org o --key history.servedBytes --value unlimited",
        "entitlements assign --org o --user ada --key storage.retainedBytes --value 100 \
         --expires-in-days 1 --note trial",
    ] {
        assert_eq!(json(&admin, line).await["changed"], true, "{line}");
    }
    let report = run(&admin, show).await.unwrap();
    let shown = parsed(&report);
    assert_eq!(
        (&shown["org"], &shown["username"]),
        (&json!("o"), &json!("ada"))
    );
    assert_eq!(
        shown["entitlements"],
        json!([
            { "key": "history.servedDays", "value": 30, "source": "default" },
            { "key": "history.servedBytes", "value": "unlimited", "source": "org" },
            { "key": "storage.retainedBytes", "value": 100, "source": "user" },
            { "key": "projects.count", "value": 32, "source": "fallback" },
            { "key": "projects.retainedBytes", "value": 134_217_728, "source": "fallback" },
        ])
    );
    for (entry, line) in shown["entitlements"]
        .as_array()
        .unwrap()
        .iter()
        .zip(report.text.lines())
    {
        assert!(line.ends_with(entry["source"].as_str().unwrap()), "{line}");
    }
    assert_eq!(
        shown["assignments"][0],
        json!({
            "key": "history.servedBytes", "value": "unlimited", "source": "org",
            "expiresAt": null, "expired": false, "note": null,
        })
    );
    let own = &shown["assignments"][1];
    assert_eq!(
        (&own["source"], &own["expired"], &own["note"]),
        (&json!("user"), &json!(false), &json!("trial"))
    );
    assert!(own["expiresAt"].as_str().unwrap().ends_with('Z'), "{own}");
}

#[sqlx::test(migrations = false)]
async fn entitlements_changes_and_defaults_print_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    let key = "storage.retainedBytes";
    for (line, printed) in [
        (
            "entitlements assign --org o --user ada --key storage.retainedBytes --value 100 \
             --expires-in-days 30",
            json!({ "changed": true, "org": "o", "username": "ada", "key": key, "value": 100,
                    "expiresInDays": 30, "note": null }),
        ),
        (
            "entitlements remove --org o --user ada --key storage.retainedBytes",
            json!({ "changed": true, "org": "o", "username": "ada", "key": key }),
        ),
        (
            "entitlements remove --org o --key storage.retainedBytes",
            json!({ "changed": false, "org": "o", "username": null, "key": key }),
        ),
        (
            "entitlements defaults set --key storage.retainedBytes --value unlimited",
            json!({ "changed": true, "key": key, "value": "unlimited" }),
        ),
        (
            "entitlements defaults show",
            json!({ "defaults": [
                { "key": "history.servedDays", "value": "unlimited", "source": "fallback" },
                { "key": "history.servedBytes", "value": "unlimited", "source": "fallback" },
                { "key": key, "value": "unlimited", "source": "default" },
                { "key": "projects.count", "value": 32, "source": "fallback" },
                { "key": "projects.retainedBytes", "value": 134_217_728, "source": "fallback" },
            ] }),
        ),
        (
            "entitlements defaults clear --key storage.retainedBytes",
            json!({ "changed": true, "key": key }),
        ),
    ] {
        assert_eq!(json(&admin, line).await, printed, "{line}");
    }
}

#[sqlx::test(migrations = false)]
async fn window_show_prints_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    run(
        &admin,
        "entitlements assign --org o --user ada --key history.servedBytes --value 100",
    )
    .await
    .unwrap();
    thread(&admin, &ada, "small", 40, true).await;
    thread(&admin, &ada, "large", 101, false).await;
    let show = "window show --org o --user ada";
    assert_eq!(
        json(&admin, show).await,
        json!({
            "org": "o",
            "username": "ada",
            "entitlements": [
                { "key": "history.servedDays", "value": "unlimited", "source": "fallback" },
                { "key": "history.servedBytes", "value": 100, "source": "user" },
            ],
            "threadsServed": 1,
            "threadsWithheld": 1,
            "bytesServed": 40,
        })
    );

    // Recorded as withheld, though it fits.
    thread(&admin, &ada, "stale", 1, false).await;
    for (id, served, verdict, out_of_date) in [
        ("small", true, "served", false),
        ("large", false, "doesNotFit", false),
        ("stale", false, "served", true),
    ] {
        let report = run(&admin, &format!("{show} --thread {id}")).await.unwrap();
        assert_eq!(
            parsed(&report),
            json!({ "org": "o", "username": "ada", "threadId": id, "served": served,
                    "verdict": verdict, "outOfDate": out_of_date })
        );
        assert!(!report.render(true).contains("SECRET"));
    }
}

#[sqlx::test(migrations = false)]
async fn window_recompute_prints_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    // No thread here has an item, so any size is drift; with no limit every thread is served.
    thread(&admin, &ada, "wrong", 7, true).await;
    thread(&admin, &ada, "back", 0, false).await;
    assert_eq!(
        json(&admin, "window recompute").await,
        json!({
            "changed": true,
            "corrections": [
                { "org": "o", "username": "ada", "threadId": "wrong",
                  "recordedBytes": 7, "actualBytes": 0 },
            ],
            "transitions": [
                { "org": "o", "username": "ada", "nowServed": 1, "nowWithheld": 0 },
            ],
            "failures": [],
        })
    );
    assert_eq!(
        json(&admin, "window recompute").await,
        json!({ "changed": false, "corrections": [], "transitions": [], "failures": [] })
    );
}

#[sqlx::test(migrations = false)]
async fn a_partly_failed_recount_still_prints_valid_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let broken = seeded(&admin, "broken", "ada").await;
    let fine = seeded(&admin, "fine", "grace").await;
    set_stored_bytes(&admin, &broken, 5).await;
    set_stored_bytes(&admin, &fine, 7).await;
    refuse_writes(&admin, "user_usage", &broken).await;

    let error = run(&admin, "usage recount").await.unwrap_err();
    assert_eq!(error.exit_code(), 1);
    let CliError::RecountIncomplete { report, .. } = error else {
        panic!("expected an incomplete recount");
    };
    let printed = parsed(&report);
    assert_eq!(printed["failures"].as_array().unwrap().len(), 1);
    assert_eq!(printed["failures"][0]["org"], "broken");
    assert!(printed["failures"][0]["error"].is_string(), "{printed}");
    assert_eq!(printed["corrections"][0]["org"], "fine");
}

#[sqlx::test(migrations = false)]
async fn a_partly_failed_recompute_still_prints_valid_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let broken = seeded(&admin, "broken", "ada").await;
    let fine = seeded(&admin, "fine", "grace").await;
    thread(&admin, &broken, "a", 5, true).await;
    thread(&admin, &fine, "b", 7, true).await;
    refuse_writes(&admin, "thread_window", &broken).await;

    let error = run(&admin, "window recompute").await.unwrap_err();
    assert_eq!(error.exit_code(), 1);
    let CliError::RecomputeIncomplete { report, .. } = error else {
        panic!("expected an incomplete recompute");
    };
    let printed = parsed(&report);
    assert_eq!(printed["failures"].as_array().unwrap().len(), 1);
    assert_eq!(printed["failures"][0]["org"], "broken");
    assert!(printed["failures"][0]["error"].is_string(), "{printed}");
    assert_eq!(printed["corrections"][0]["org"], "fine");
}

#[sqlx::test(migrations = false)]
async fn maintenance_prints_text_and_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let off = run(&admin, "maintenance status").await.unwrap();
    assert_eq!(off.text, "maintenance off");
    assert_eq!(
        parsed(&off),
        json!({ "on": false, "since": null, "message": null })
    );
    assert_eq!(
        json(&admin, "maintenance off").await,
        json!({ "changed": false, "on": false })
    );

    let on = run(&admin, "maintenance on --message disk").await.unwrap();
    let printed = parsed(&on);
    let since = printed["since"].as_str().unwrap();
    assert_eq!(
        on.text,
        format!("maintenance on: writes paused since {since} (disk)")
    );
    assert_eq!(
        printed,
        json!({ "changed": true, "on": true, "since": since, "message": "disk" })
    );
    let status = run(&admin, "maintenance status").await.unwrap();
    assert_eq!(status.text, on.text);
    assert_eq!(
        parsed(&status),
        json!({ "on": true, "since": since, "message": "disk" })
    );

    let off = run(&admin, "maintenance off").await.unwrap();
    assert_eq!(
        off.text,
        "maintenance off: writes resume as each instance polls"
    );
    assert_eq!(parsed(&off), json!({ "changed": true, "on": false }));
}

#[sqlx::test(migrations = false)]
async fn protocol_prints_text_and_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let supported = b4hub_core::protocol::ClientProtocol::SUPPORTED.value();
    let status = run(&admin, "protocol status").await.unwrap();
    let printed = parsed(&status);
    let minimum = printed["minClientProtocol"].as_u64().unwrap();
    assert_eq!(
        status.text,
        format!("minClientProtocol: {minimum} (binary supports {supported})")
    );
    assert_eq!(
        printed,
        json!({ "minClientProtocol": minimum, "supportedProtocol": supported })
    );

    let raise = format!("protocol raise {supported}");
    for changed in [minimum != u64::from(supported), false] {
        let raised = run(&admin, &raise).await.unwrap();
        assert_eq!(
            raised.text,
            format!("minClientProtocol: {supported} (binary supports {supported})")
        );
        assert_eq!(
            parsed(&raised),
            json!({ "changed": changed, "minClientProtocol": supported,
                    "supportedProtocol": supported })
        );
    }
}
