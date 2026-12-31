//! Who an operator command is run by, the record it leaves, and `operator log`, against a real
//! PostgreSQL. Run with `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database
//! per test.

mod common;

use b4hub::cli::{self, Cli, CliError, Command, Report, Settings};
use b4hub_db::operator::{self, Recorded, Subject};
use b4hub_db::orgs::{self, SeedOutcome};
use b4hub_db::{entitlements, Db};
use clap::Parser;
use common::{admin_url, migrated};
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::PgPool;

/// Runs a command line as `cli::run` does, with the operator its own `--operator` names, if any.
async fn run(db: &Db, line: &str) -> Result<Report, CliError> {
    let args = ["b4hub"].into_iter().chain(line.split_whitespace());
    let cli = Cli::try_parse_from(args).unwrap();
    let operator = cli::operator(cli.operator.as_deref(), &Settings::default()).ok();
    match cli.command {
        Command::Entitlements { action } => {
            cli::run_entitlements(action, db, operator.as_ref()).await
        }
        Command::Usage { action } => cli::run_usage(action, db).await,
        Command::Operator { action } => cli::run_operator(action, db).await,
        other => panic!("not an operator command under test: {other:?}"),
    }
}

async fn text(db: &Db, line: &str) -> String {
    run(db, line).await.unwrap().text
}

async fn seeded(admin: &Db, org: &str, username: &str) -> SeedOutcome {
    orgs::seed(admin, org, org, username, username, "someone@example.com")
        .await
        .unwrap()
}

/// Every record, newest first.
async fn records(admin: &Db) -> Vec<Recorded> {
    operator::list(admin, None, None, 100).await.unwrap()
}

async fn count_assignments(admin: &Db) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM entitlement_assignments")
        .fetch_one(&admin.pool)
        .await
        .unwrap()
}

const ASSIGN: &str = "entitlements assign --org o --user ada --key storage.retainedBytes --value 5";

#[sqlx::test(migrations = false)]
async fn a_change_without_an_operator_is_refused_and_changes_nothing(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    // Something for `remove` and `defaults clear` to take away.
    text(&admin, &format!("{ASSIGN} --operator brian")).await;
    let set = "entitlements defaults set --key storage.retainedBytes --value 7";
    text(&admin, &format!("{set} --operator brian")).await;
    let before = entitlements::defaults(&admin).await.unwrap();

    for line in [
        "entitlements assign --org o --key storage.retainedBytes --value 1",
        "entitlements remove --org o --user ada --key storage.retainedBytes",
        "entitlements defaults set --key storage.retainedBytes --value 1",
        "entitlements defaults clear --key storage.retainedBytes",
    ] {
        let error = run(&admin, line).await.unwrap_err();
        assert!(
            matches!(error, CliError::OperatorRequired),
            "{line}: {error}"
        );
        assert_eq!(error.exit_code(), 2);
        assert_eq!(
            error.to_string(),
            "name the operator with --operator <name> or B4HUB_OPERATOR"
        );
    }
    assert_eq!(count_assignments(&admin).await, 1);
    assert_eq!(entitlements::defaults(&admin).await.unwrap(), before);
    assert_eq!(records(&admin).await.len(), 2);
}

#[sqlx::test(migrations = false)]
async fn the_flag_wins_over_the_environment(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let url = admin_url(&pool);
    let set = "entitlements defaults set --key storage.retainedBytes --value 1";
    for (line, recorded) in [
        (set.to_string(), "from-env"),
        (format!("{set} --operator from-flag"), "from-flag"),
        (format!("--operator from-flag {set}"), "from-flag"),
    ] {
        let settings = Settings::from_pairs([
            ("DATABASE_ADMIN_URL", &*url),
            ("B4HUB_OPERATOR", "from-env"),
        ]);
        let args = ["b4hub"].into_iter().chain(line.split_whitespace());
        cli::run(Cli::try_parse_from(args).unwrap(), &settings)
            .await
            .unwrap();
        assert_eq!(records(&admin).await[0].operator, recorded, "{line}");
    }
    let settings = Settings::from_pairs([("DATABASE_ADMIN_URL", url)]);
    let args = ["b4hub"].into_iter().chain(set.split_whitespace());
    let error = cli::run(Cli::try_parse_from(args).unwrap(), &settings)
        .await
        .unwrap_err();
    assert!(matches!(error, CliError::OperatorRequired), "{error}");
}

#[sqlx::test(migrations = false)]
async fn a_blank_or_overlong_operator_is_refused(pool: PgPool) {
    // Characters are counted, not bytes, and only after trimming.
    let longest = "\u{e9}".repeat(64);
    let overlong = "a".repeat(65);
    let env = |name: &str| Settings::from_pairs([("B4HUB_OPERATOR", name)]);
    for bad in ["", "  ", "\t\n", &overlong] {
        for refused in [
            // A name in the environment does not stand in for a bad flag.
            cli::operator(Some(bad), &env("brian")),
            cli::operator(None, &env(bad)),
        ] {
            assert!(
                matches!(refused, Err(CliError::OperatorRequired)),
                "{bad:?}"
            );
        }
    }

    let (admin, _) = migrated(&pool).await;
    let padded = format!("  {longest} ");
    let operator = cli::operator(Some(&padded), &Settings::default()).unwrap();
    let args = "b4hub entitlements defaults set --key storage.retainedBytes --value 1";
    let Command::Entitlements { action } = Cli::try_parse_from(args.split_whitespace())
        .unwrap()
        .command
    else {
        panic!("not an entitlements command");
    };
    cli::run_entitlements(action, &admin, Some(&operator))
        .await
        .unwrap();
    assert_eq!(records(&admin).await[0].operator, longest);
}

#[sqlx::test(migrations = false)]
async fn an_assignment_is_recorded_with_its_key_and_value(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    text(
        &admin,
        &format!("{ASSIGN} --expires-in-days 30 --note trial --operator brian"),
    )
    .await;
    let recorded = &records(&admin).await[0];
    assert_eq!(
        (recorded.operator.as_str(), recorded.action.as_str()),
        ("brian", "entitlements.assign")
    );
    assert_eq!(
        (recorded.org_id, recorded.user_id),
        (Some(ada.org_id), Some(ada.user_id))
    );
    assert_eq!(
        (recorded.org_slug.as_deref(), recorded.username.as_deref()),
        (Some("o"), Some("ada"))
    );
    assert_eq!(
        recorded.detail,
        json!({ "key": "storage.retainedBytes", "value": 5, "expiresInDays": 30, "note": "trial" })
    );

    // For the whole org, and with nothing optional.
    text(
        &admin,
        "entitlements assign --org o --key history.servedDays --value unlimited --operator brian",
    )
    .await;
    let recorded = &records(&admin).await[0];
    assert_eq!(
        (recorded.org_id, recorded.user_id, &recorded.username),
        (Some(ada.org_id), None, &None)
    );
    assert_eq!(
        recorded.detail,
        json!({ "key": "history.servedDays", "value": "unlimited" })
    );
}

#[sqlx::test(migrations = false)]
async fn removing_and_default_changes_are_recorded(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    text(&admin, &format!("{ASSIGN} --operator brian")).await;
    let remove =
        "entitlements remove --org o --user ada --key storage.retainedBytes --operator brian";
    text(&admin, remove).await;
    // Nothing is left to remove, so nothing changes and nothing is recorded.
    text(&admin, remove).await;
    for line in [
        "entitlements defaults set --key storage.retainedBytes --value 9 --operator brian",
        "entitlements defaults clear --key storage.retainedBytes --operator brian",
    ] {
        text(&admin, line).await;
    }

    let recorded = records(&admin).await;
    let actions: Vec<_> = recorded
        .iter()
        .map(|r| (r.action.as_str(), r.user_id, r.detail.clone()))
        .collect();
    let key = "storage.retainedBytes";
    assert_eq!(
        actions[..3],
        [
            ("entitlements.defaults.clear", None, json!({ "key": key })),
            (
                "entitlements.defaults.set",
                None,
                json!({ "key": key, "value": 9 })
            ),
            (
                "entitlements.remove",
                Some(ada.user_id),
                json!({ "key": key })
            ),
        ]
    );
    assert_eq!(actions.len(), 4);
    assert_eq!((recorded[0].org_id, &recorded[0].org_slug), (None, &None));
}

#[sqlx::test(migrations = false)]
async fn a_change_that_fails_is_not_recorded(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    let line = "entitlements assign --org o --user eve --key storage.retainedBytes --value 1 \
                --operator brian";
    assert!(matches!(run(&admin, line).await, Err(CliError::Config(_))));
    assert_eq!(records(&admin).await, []);
}

#[sqlx::test(migrations = false)]
async fn a_change_that_cannot_be_recorded_stands_and_says_so(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    sqlx::query("ALTER TABLE operator_actions RENAME TO gone")
        .execute(&admin.pool)
        .await
        .unwrap();
    let error = run(&admin, &format!("{ASSIGN} --operator brian"))
        .await
        .unwrap_err();
    assert_eq!(error.exit_code(), 1);
    assert_eq!(
        error.to_string(),
        "the change was made but could not be recorded: entitlements.assign"
    );
    assert_eq!(count_assignments(&admin).await, 1);
}

#[sqlx::test(migrations = false)]
async fn reads_need_no_operator(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    for line in [
        "entitlements show --org o --user ada",
        "entitlements defaults show",
        "usage top",
        "operator log",
    ] {
        run(&admin, line).await.unwrap();
    }
    assert_eq!(text(&admin, "operator log").await, "no actions recorded");
}

#[sqlx::test(migrations = false)]
async fn the_log_lists_newest_first_and_filters(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    seeded(&admin, "o", "grace").await;
    seeded(&admin, "two", "ada").await;
    for line in [
        "entitlements assign --org o --user ada --key storage.retainedBytes --value 1",
        "entitlements assign --org o --user grace --key storage.retainedBytes --value 2",
        "entitlements assign --org two --key storage.retainedBytes --value 3",
        "entitlements defaults set --key storage.retainedBytes --value 4",
    ] {
        text(&admin, &format!("{line} --operator brian")).await;
    }

    let at: Vec<String> = records(&admin).await.into_iter().map(|r| r.at).collect();
    let detail = |value: u32| format!(r#"{{"key":"storage.retainedBytes","value":{value}}}"#);
    let line = |i: usize, action: &str, whom: &str, value: u32| {
        format!("{}  brian  {action}  {whom}  {}", at[i], detail(value))
    };
    let lines = [
        line(0, "entitlements.defaults.set", "-", 4),
        line(1, "entitlements.assign", "two", 3),
        line(2, "entitlements.assign", "o/grace", 2),
        line(3, "entitlements.assign", "o/ada", 1),
    ];
    for (command, expected) in [
        ("operator log", &lines[..]),
        ("operator log --limit 2", &lines[..2]),
        ("operator log --org o", &lines[2..]),
        ("operator log --org o --user ada", &lines[3..]),
    ] {
        assert_eq!(
            text(&admin, command).await,
            expected.join("\n"),
            "{command}"
        );
    }

    let report = run(&admin, "operator log --org o --user ada")
        .await
        .unwrap();
    let printed: Value = serde_json::from_str(&report.render(true)).unwrap();
    assert_eq!(
        printed,
        json!({ "actions": [{
            "at": at[3],
            "operator": "brian",
            "action": "entitlements.assign",
            "org": "o",
            "username": "ada",
            "orgId": ada.org_id.to_string(),
            "userId": ada.user_id.to_string(),
            "detail": { "key": "storage.retainedBytes", "value": 1 },
        }] })
    );

    for (command, flag) in [
        ("operator log --org ghost", "--org"),
        ("operator log --org o --user eve", "--user"),
    ] {
        let error = run(&admin, command).await.unwrap_err();
        assert!(matches!(&error, CliError::Config(e) if e.name == flag));
    }
}

#[sqlx::test(migrations = false)]
async fn the_log_still_finds_an_account_that_is_gone(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "o", "ada").await;
    let gone = |slug: &str| Subject {
        org_id: Some(Uuid::from_u128(1)),
        org_slug: Some(slug.to_string()),
        user_id: Some(Uuid::from_u128(2)),
        username: Some("eve".to_string()),
    };
    // Names with a line break cannot start a line of their own.
    operator::record(
        &admin,
        "br\nian",
        "accounts.delete",
        &gone("old"),
        &json!({}),
    )
    .await
    .unwrap();
    for command in [
        "operator log --org old",
        "operator log --org old --user eve",
    ] {
        let shown = text(&admin, command).await;
        assert!(
            shown.ends_with(r"  br\nian  accounts.delete  old/eve  {}"),
            "{shown}"
        );
        assert_eq!(shown.lines().count(), 1);
    }
}

#[sqlx::test(migrations = false)]
async fn the_log_of_a_user_whose_id_is_not_recorded_is_not_the_orgs(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "o", "ada").await;
    text(&admin, &format!("{ASSIGN} --operator brian")).await;
    let eve = |user_id: Option<Uuid>| Subject {
        org_id: Some(ada.org_id),
        org_slug: Some("o".to_string()),
        user_id,
        username: Some("eve".to_string()),
    };
    let record = async |action: &str, user_id: Option<Uuid>| {
        operator::record(&admin, "brian", action, &eve(user_id), &json!({}))
            .await
            .unwrap();
    };
    record("without-id", None).await;
    let log = "operator log --org o --user eve";
    let report = run(&admin, log).await.unwrap();
    assert_eq!(report.text, "no actions recorded");
    assert_eq!(report.json, json!({ "actions": [] }));

    // Another record that has the id is enough, even an older one than one without.
    record("with-id", Some(Uuid::from_u128(2))).await;
    record("without-id", None).await;
    let shown = text(&admin, log).await;
    assert!(
        shown.contains("  with-id  ") && shown.lines().count() == 1,
        "{shown}"
    );
}

#[test]
fn log_arguments_are_validated() {
    let parses = |line: &str| {
        Cli::try_parse_from(["b4hub"].into_iter().chain(line.split_whitespace())).is_ok()
    };
    assert!(parses("operator log --org o --user ada --limit 1"));
    for line in [
        "operator",
        "operator log --user ada",
        "operator log --org O",
        "operator log --limit 0",
    ] {
        assert!(!parses(line), "{line}");
    }
}
