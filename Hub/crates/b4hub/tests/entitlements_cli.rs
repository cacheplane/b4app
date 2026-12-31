//! The operator's `entitlements` and `usage` commands against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub::cli::{self, Cli, CliError, Command, Settings};
use b4hub_core::entitlements::{Allowance, STORAGE_RETAINED_BYTES};
use b4hub_db::orgs::{self, SeedOutcome};
use b4hub_db::{entitlements, operator, usage, Db};
use clap::Parser;
use common::{admin_url, migrated};
use serde_json::json;
use sqlx::PgPool;

/// Runs a command line such as `usage top` and returns the text it would print.
async fn text(db: &Db, line: &str) -> Result<String, CliError> {
    words(db, &line.split_whitespace().collect::<Vec<_>>()).await
}

async fn words(db: &Db, args: &[&str]) -> Result<String, CliError> {
    let cli = Cli::try_parse_from(["b4hub"].iter().chain(args)).unwrap();
    let operator = cli::operator(Some("tester"), &Settings::default())?;
    match cli.command {
        Command::Entitlements { action } => cli::run_entitlements(action, db, Some(&operator))
            .await
            .map(|r| r.text),
        Command::Usage { action } => cli::run_usage(action, db).await.map(|r| r.text),
        Command::Window { action } => cli::run_window(action, db).await.map(|r| r.text),
        other => panic!("not an operator command under test: {other:?}"),
    }
}

async fn seeded(admin: &Db, org: &str, username: &str) -> SeedOutcome {
    orgs::seed(admin, org, org, username, username, "someone@example.com")
        .await
        .unwrap()
}

async fn set_stored_bytes(admin: &Db, who: &SeedOutcome, bytes: i64) {
    sqlx::query(
        "INSERT INTO user_usage (org_id, user_id, stored_bytes) VALUES ($1, $2, $3) \
         ON CONFLICT (org_id, user_id) DO UPDATE SET stored_bytes = EXCLUDED.stored_bytes",
    )
    .bind(who.org_id)
    .bind(who.user_id)
    .bind(bytes)
    .execute(&admin.pool)
    .await
    .unwrap();
}

async fn count_assignments(admin: &Db) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM entitlement_assignments")
        .fetch_one(&admin.pool)
        .await
        .unwrap()
}

/// The actions recorded, newest first.
async fn recorded(admin: &Db) -> Vec<String> {
    let records = operator::list(admin, None, None, 100).await.unwrap();
    records.into_iter().map(|record| record.action).collect()
}

/// Leaves every org as the migration left those that existed.
async fn forget_measurements(admin: &Db) {
    sqlx::query("UPDATE orgs SET window_recomputed_at = NULL")
        .execute(&admin.pool)
        .await
        .unwrap();
}

fn assert_not_measured(error: &CliError, message: &str) {
    assert!(matches!(error, CliError::NotMeasured(_)), "{error:?}");
    assert_eq!(error.to_string(), message);
    assert_eq!(error.exit_code(), 1);
}

fn has_line(text: &str, line: &str) -> bool {
    text.lines().any(|l| l == line)
}

const SHOW: &str = "entitlements show --org o --user ada";

#[sqlx::test(migrations = false)]
async fn assign_show_remove_round_trip(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    text(
        &admin,
        "entitlements defaults set --key storage.retainedBytes --value 300",
    )
    .await
    .unwrap();
    text(
        &admin,
        "entitlements assign --org o --user ada --key storage.retainedBytes --value 100",
    )
    .await
    .unwrap();
    assert_eq!(
        text(&admin, SHOW).await.unwrap(),
        "history.servedDays unlimited fallback\n\
         history.servedBytes unlimited fallback\n\
         storage.retainedBytes 100 user\n\
         projects.count 32 fallback\n\
         projects.retainedBytes 134217728 fallback\n\
         assignment storage.retainedBytes 100 user"
    );

    let remove = "entitlements remove --org o --user ada --key storage.retainedBytes";
    assert_eq!(
        text(&admin, remove).await.unwrap(),
        "removed the assignment of storage.retainedBytes from user ada in org o"
    );
    let shown = text(&admin, SHOW).await.unwrap();
    assert!(
        has_line(&shown, "storage.retainedBytes 300 default"),
        "{shown}"
    );
    assert!(has_line(&shown, "no assignments"), "{shown}");
    // Nothing left to remove is said, not hidden.
    assert_eq!(
        text(&admin, remove).await.unwrap(),
        "no assignment of storage.retainedBytes for user ada in org o"
    );
}

#[sqlx::test(migrations = false)]
async fn without_a_user_the_org_is_the_subject(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    seeded(&admin, "o", "grace").await;
    text(
        &admin,
        "entitlements assign --org o --user ada --key storage.retainedBytes --value 0",
    )
    .await
    .unwrap();
    let assigned = words(
        &admin,
        &[
            "entitlements",
            "assign",
            "--org",
            "o",
            "--key",
            "storage.retainedBytes",
            "--value",
            "unlimited",
            "--expires-in-days",
            "30",
            "--note",
            "a trial\nstorage.retainedBytes 1 user",
        ],
    )
    .await
    .unwrap();
    assert_eq!(
        assigned,
        "assigned storage.retainedBytes unlimited to org o, expiring in 30 days"
    );
    let shown = text(&admin, "entitlements show --org o --user grace")
        .await
        .unwrap();
    assert!(
        has_line(&shown, "storage.retainedBytes unlimited org"),
        "{shown}"
    );
    // A note stays on its own line, so it cannot pass for another fact.
    let line = shown.lines().last().unwrap();
    assert!(
        line.starts_with("assignment storage.retainedBytes unlimited org expires 2"),
        "{shown}"
    );
    assert!(
        line.ends_with(r"Z note: a trial\nstorage.retainedBytes 1 user"),
        "{shown}"
    );

    // Removing the org's leaves ada's own.
    text(
        &admin,
        "entitlements remove --org o --key storage.retainedBytes",
    )
    .await
    .unwrap();
    let shown = text(&admin, SHOW).await.unwrap();
    assert!(has_line(&shown, "storage.retainedBytes 0 user"), "{shown}");
    assert_eq!(count_assignments(&admin).await, 1);
}

#[sqlx::test(migrations = false)]
async fn an_expired_assignment_is_marked_and_does_not_apply(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    entitlements::assign(
        &admin,
        ada.org_id,
        Some(ada.user_id),
        STORAGE_RETAINED_BYTES,
        Allowance::Limit(100),
        Some(Duration::ZERO),
        None,
    )
    .await
    .unwrap();
    let shown = text(&admin, SHOW).await.unwrap();
    assert!(
        has_line(&shown, "storage.retainedBytes unlimited fallback"),
        "{shown}"
    );
    assert!(
        shown
            .lines()
            .last()
            .unwrap()
            .starts_with("assignment storage.retainedBytes 100 user expired 2"),
        "{shown}"
    );
}

#[sqlx::test(migrations = false)]
async fn defaults_are_shown_set_and_cleared(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let show = "entitlements defaults show";
    assert_eq!(
        text(&admin, show).await.unwrap(),
        "history.servedDays unlimited fallback\n\
         history.servedBytes unlimited fallback\n\
         storage.retainedBytes unlimited fallback\n\
         projects.count 32 fallback\n\
         projects.retainedBytes 134217728 fallback"
    );
    // The largest value both write paths take.
    let max = i64::MAX;
    assert_eq!(
        text(
            &admin,
            &format!("entitlements defaults set --key storage.retainedBytes --value {max}")
        )
        .await
        .unwrap(),
        format!("default storage.retainedBytes {max}")
    );
    text(
        &admin,
        "entitlements defaults set --key history.servedDays --value unlimited",
    )
    .await
    .unwrap();
    assert_eq!(
        text(&admin, show).await.unwrap(),
        format!(
            "history.servedDays unlimited default\n\
             history.servedBytes unlimited fallback\n\
             storage.retainedBytes {max} default\n\
             projects.count 32 fallback\n\
             projects.retainedBytes 134217728 fallback"
        )
    );
    seeded(&admin, "o", "ada").await;
    text(
        &admin,
        &format!("entitlements assign --org o --key storage.retainedBytes --value {max}"),
    )
    .await
    .unwrap();

    assert_eq!(
        text(
            &admin,
            "entitlements defaults clear --key storage.retainedBytes"
        )
        .await
        .unwrap(),
        "cleared the default of storage.retainedBytes"
    );
    let shown = text(&admin, show).await.unwrap();
    assert!(
        has_line(&shown, "storage.retainedBytes unlimited fallback"),
        "{shown}"
    );
}

#[sqlx::test(migrations = false)]
async fn a_key_this_build_does_not_know_can_be_cleared(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    for subject in [None, Some(ada.user_id)] {
        sqlx::query(
            "INSERT INTO entitlement_assignments (org_id, user_id, key, value) \
             VALUES ($1, $2, 'nope.x', 1)",
        )
        .bind(ada.org_id)
        .bind(subject)
        .execute(&admin.pool)
        .await
        .unwrap();
    }
    sqlx::query(
        "INSERT INTO hub_settings (key, value) VALUES ('default_entitlements', \
         '{\"nope.x\": 5, \"storage.retainedBytes\": 300}')",
    )
    .execute(&admin.pool)
    .await
    .unwrap();

    assert_eq!(
        text(
            &admin,
            "entitlements remove --org o --user ada --key nope.x"
        )
        .await
        .unwrap(),
        "removed the assignment of nope.x from user ada in org o"
    );
    assert_eq!(count_assignments(&admin).await, 1);
    text(&admin, "entitlements remove --org o --key nope.x")
        .await
        .unwrap();
    assert_eq!(count_assignments(&admin).await, 0);

    assert_eq!(
        text(&admin, "entitlements defaults clear --key nope.x")
            .await
            .unwrap(),
        "cleared the default of nope.x"
    );
    let stored: String = sqlx::query_scalar(
        "SELECT value::text FROM hub_settings WHERE key = 'default_entitlements'",
    )
    .fetch_one(&admin.pool)
    .await
    .unwrap();
    assert_eq!(stored, r#"{"storage.retainedBytes": 300}"#);
}

#[sqlx::test(migrations = false)]
async fn unknown_org_or_user_is_an_error_naming_it(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    // A user of another org is unknown in this one.
    seeded(&admin, "elsewhere", "eve").await;
    let set = "--key storage.retainedBytes --value 1";
    let key = "--key storage.retainedBytes";
    for (line, flag, named) in [
        (
            format!("entitlements assign --org ghost {set}"),
            "--org",
            "ghost",
        ),
        (
            format!("entitlements assign --org ghost --user ada {set}"),
            "--org",
            "ghost",
        ),
        (
            format!("entitlements assign --org o --user eve {set}"),
            "--user",
            "eve",
        ),
        (
            format!("entitlements remove --org ghost {key}"),
            "--org",
            "ghost",
        ),
        (
            format!("entitlements remove --org o --user eve {key}"),
            "--user",
            "eve",
        ),
        (
            "entitlements show --org ghost --user ada".into(),
            "--org",
            "ghost",
        ),
        (
            "entitlements show --org o --user eve".into(),
            "--user",
            "eve",
        ),
        ("usage show --org ghost --user ada".into(), "--org", "ghost"),
        ("usage show --org o --user eve".into(), "--user", "eve"),
        ("usage recount --org ghost".into(), "--org", "ghost"),
    ] {
        let error = text(&admin, &line).await.unwrap_err();
        assert!(
            matches!(&error, CliError::Config(e) if e.name == flag),
            "{line}: {error}"
        );
        assert!(error.to_string().contains(named), "{line}: {error}");
        assert_eq!(error.exit_code(), 2);
    }
    assert_eq!(count_assignments(&admin).await, 0);
}

#[sqlx::test(migrations = false)]
async fn usage_show_top_and_recount_report(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    assert_eq!(
        text(&admin, "usage top").await.unwrap(),
        "no stored bytes recorded"
    );
    let ada = seeded(&admin, "o", "ada").await;
    let grace = seeded(&admin, "two", "grace").await;
    assert_eq!(
        text(&admin, "usage show --org o --user ada").await.unwrap(),
        "storedBytes 0\nrecountedAt never"
    );
    assert_eq!(text(&admin, "usage recount").await.unwrap(), "0 corrected");

    // Neither user has a synced row, so any number is drift.
    set_stored_bytes(&admin, &ada, 5_000_000_000).await;
    set_stored_bytes(&admin, &grace, 7).await;
    assert_eq!(
        text(&admin, "usage top").await.unwrap(),
        "o ada 5000000000\ntwo grace 7"
    );
    assert_eq!(
        text(&admin, "usage top --limit 1").await.unwrap(),
        "o ada 5000000000"
    );
    let shown = text(&admin, "usage show --org o --user ada").await.unwrap();
    assert!(has_line(&shown, "storedBytes 5000000000"), "{shown}");

    // One org only, then every org.
    assert_eq!(
        text(&admin, "usage recount --org o").await.unwrap(),
        "corrected o ada from 5000000000 to 0\n1 corrected"
    );
    assert_eq!(
        text(&admin, "usage recount").await.unwrap(),
        "corrected two grace from 7 to 0\n1 corrected"
    );
    let recorded = usage::usage(&admin, ada.org_id, ada.user_id).await.unwrap();
    assert_eq!(
        text(&admin, "usage show --org o --user ada").await.unwrap(),
        format!(
            "storedBytes {}\nrecountedAt {}",
            recorded.stored_bytes,
            recorded.recounted_at.unwrap()
        )
    );
}

#[sqlx::test(migrations = false)]
async fn recount_continues_past_an_org_that_fails(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    // `orgs::list` is oldest first, so the failing org comes before the one still recounted.
    let broken = seeded(&admin, "broken", "ada").await;
    let fine = seeded(&admin, "fine", "grace").await;
    set_stored_bytes(&admin, &broken, 5).await;
    set_stored_bytes(&admin, &fine, 7).await;
    for statement in [
        "CREATE FUNCTION refuse() RETURNS trigger LANGUAGE plpgsql AS \
         $$ BEGIN RAISE EXCEPTION 'refused by the test'; END $$"
            .to_string(),
        format!(
            "CREATE TRIGGER refuse BEFORE INSERT OR UPDATE ON user_usage FOR EACH ROW \
             WHEN (NEW.org_id = '{}') EXECUTE FUNCTION refuse()",
            broken.org_id
        ),
    ] {
        sqlx::query(&statement).execute(&admin.pool).await.unwrap();
    }

    let error = text(&admin, "usage recount").await.unwrap_err();
    assert_eq!(error.exit_code(), 1);
    assert_eq!(error.to_string(), "1 of 2 orgs could not be recounted");
    let CliError::RecountIncomplete { report, .. } = error else {
        panic!("expected an incomplete recount");
    };
    let report = report.text;
    let lines: Vec<_> = report.lines().collect();
    assert_eq!(lines.len(), 3, "{report}");
    assert!(lines[0].starts_with("failed broken: "), "{report}");
    assert_eq!(lines[1], "corrected fine grace from 7 to 0");
    assert_eq!(lines[2], "1 corrected");
}

#[sqlx::test(migrations = false)]
async fn the_commands_connect_with_the_admin_url(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let run = |settings: Settings, line: &'static str| async move {
        let args = ["b4hub"].into_iter().chain(line.split_whitespace());
        cli::run(Cli::try_parse_from(args).unwrap(), &settings).await
    };
    let set = "entitlements defaults set --key storage.retainedBytes --value 300 --operator tester";
    for line in [set, "usage recount"] {
        // The serving role's URL is never a substitute.
        let app_only = Settings::from_pairs([("DATABASE_URL", common::app_url(&pool))]);
        let error = run(app_only, line).await.unwrap_err();
        assert!(matches!(&error, CliError::Config(e) if e.name == "DATABASE_ADMIN_URL"));
        run(
            Settings::from_pairs([("DATABASE_ADMIN_URL", admin_url(&pool))]),
            line,
        )
        .await
        .unwrap();
    }
    assert_eq!(
        entitlements::defaults(&admin).await.unwrap()[STORAGE_RETAINED_BYTES],
        Allowance::Limit(300)
    );
}

#[sqlx::test(migrations = false)]
async fn a_history_limit_is_refused_until_the_org_is_measured(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    // Another org's measurement is no help.
    forget_measurements(&admin).await;
    seeded(&admin, "measured", "eve").await;
    let lines = [
        "entitlements assign --org o --user ada --key history.servedDays --value 30",
        "entitlements assign --org o --key history.servedBytes --value 0",
    ];
    for line in lines {
        assert_not_measured(
            &text(&admin, line).await.unwrap_err(),
            "org o has not been measured: run `b4hub window recompute --org o` first",
        );
    }
    assert_eq!(count_assignments(&admin).await, 0);
    assert!(recorded(&admin).await.is_empty());

    text(&admin, "window recompute --org o").await.unwrap();
    for line in lines {
        text(&admin, line).await.unwrap();
    }
    assert_eq!(count_assignments(&admin).await, 2);
    assert_eq!(recorded(&admin).await, ["entitlements.assign"; 2]);
}

#[sqlx::test(migrations = false)]
async fn an_unlimited_history_value_needs_no_measurement(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    forget_measurements(&admin).await;
    for key in ["history.servedDays", "history.servedBytes"] {
        for command in ["assign --org o", "defaults set"] {
            let line = format!("entitlements {command} --key {key} --value unlimited");
            text(&admin, &line).await.unwrap();
        }
    }
}

#[sqlx::test(migrations = false)]
async fn a_storage_limit_needs_no_measurement(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    forget_measurements(&admin).await;
    for command in ["assign --org o", "defaults set"] {
        let line = format!("entitlements {command} --key storage.retainedBytes --value 1");
        text(&admin, &line).await.unwrap();
    }
}

#[sqlx::test(migrations = false)]
async fn a_history_default_is_refused_while_any_org_is_unmeasured(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    for org in ["one", "two"] {
        seeded(&admin, org, "ada").await;
    }
    forget_measurements(&admin).await;
    seeded(&admin, "measured", "eve").await;
    let lines = [
        "entitlements defaults set --key history.servedDays --value 30",
        "entitlements defaults set --key history.servedBytes --value 0",
    ];
    for line in lines {
        assert_not_measured(
            &text(&admin, line).await.unwrap_err(),
            "2 orgs have not been measured: run `b4hub window recompute` first",
        );
    }
    text(&admin, "window recompute --org one").await.unwrap();
    assert_not_measured(
        &text(&admin, lines[0]).await.unwrap_err(),
        "1 org has not been measured: run `b4hub window recompute` first",
    );
    assert!(entitlements::defaults(&admin).await.unwrap().is_empty());
    assert!(recorded(&admin).await.is_empty());

    text(&admin, "window recompute").await.unwrap();
    for line in lines {
        text(&admin, line).await.unwrap();
    }
    assert_eq!(recorded(&admin).await, ["entitlements.defaults.set"; 2]);
}

#[sqlx::test(migrations = false)]
async fn clearing_a_default_that_was_not_set_says_so(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let clear = "entitlements defaults clear --key storage.retainedBytes";
    let not_set = "no default was set for storage.retainedBytes";
    // With no defaults stored at all, then with another key's.
    assert_eq!(text(&admin, clear).await.unwrap(), not_set);
    text(
        &admin,
        "entitlements defaults set --key history.servedDays --value unlimited",
    )
    .await
    .unwrap();
    let cli = Cli::try_parse_from(["b4hub"].into_iter().chain(clear.split(' '))).unwrap();
    let Command::Entitlements { action } = cli.command else {
        panic!("not an entitlements command");
    };
    let operator = cli::operator(Some("tester"), &Settings::default()).unwrap();
    let report = cli::run_entitlements(action, &admin, Some(&operator))
        .await
        .unwrap();
    assert_eq!(report.text, not_set);
    assert_eq!(
        report.json,
        json!({ "changed": false, "key": "storage.retainedBytes" })
    );
    assert_eq!(recorded(&admin).await, ["entitlements.defaults.set"]);

    // An unlimited default is a default.
    assert_eq!(
        text(
            &admin,
            "entitlements defaults clear --key history.servedDays"
        )
        .await
        .unwrap(),
        "cleared the default of history.servedDays"
    );
    assert_eq!(recorded(&admin).await[0], "entitlements.defaults.clear");
}
