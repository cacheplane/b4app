//! The operator's `devices` commands and `accounts sign-out` against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub::cli::{self, Cli, CliError, Command, Report, Settings};
use b4hub_db::operator::{self, Recorded};
use b4hub_db::orgs::{self, SeedOutcome};
use b4hub_db::signals::{Listener, Signal};
use b4hub_db::{devices, Db};
use clap::Parser;
use common::migrated;
use serde_json::json;
use sqlx::types::Uuid;
use sqlx::PgPool;

/// Runs a command line as `cli::run` does, with the operator its own `--operator` names, if any.
async fn run(db: &Db, line: &str) -> Result<Report, CliError> {
    let args = ["b4hub"].into_iter().chain(line.split_whitespace());
    let cli = Cli::try_parse_from(args).unwrap();
    let operator = cli::operator(cli.operator.as_deref(), &Settings::default()).ok();
    match cli.command {
        Command::Devices { action } => cli::run_devices(action, db, operator.as_ref()).await,
        Command::Accounts { action } => {
            // Only `accounts delete` asks for Apple's settings.
            let apple = || panic!("the command asked for Apple's settings");
            cli::run_accounts(action, db, operator.as_ref(), apple).await
        }
        other => panic!("not a command under test: {other:?}"),
    }
}

async fn seeded(admin: &Db, org: &str, username: &str) -> SeedOutcome {
    orgs::seed(admin, org, org, username, username, "someone@example.com")
        .await
        .unwrap()
}

/// Enrolls a device for the user and returns its id and token.
async fn enroll(admin: &Db, app: &Db, who: &SeedOutcome, name: &str) -> (Uuid, String) {
    let ttl = Duration::from_secs(600);
    let code = devices::create_enrollment_code(admin, who.org_id, who.user_id, ttl)
        .await
        .unwrap();
    let enrolled = devices::redeem(app, &code, name, "macos").await.unwrap();
    (enrolled.device_id, enrolled.token.clone())
}

async fn is_live(app: &Db, token: &str) -> bool {
    devices::authenticate(app, token).await.unwrap().is_some()
}

/// Every record, newest first.
async fn records(admin: &Db) -> Vec<Recorded> {
    operator::list(admin, None, None, 100).await.unwrap()
}

/// The next signal that is not an echo, or `None` when none comes.
async fn next_signal(listener: &mut Listener, wait: Duration) -> Option<Signal> {
    tokio::time::timeout(wait, async {
        loop {
            match listener.next().await.unwrap() {
                Signal::Echo { .. } => {}
                signal => return signal,
            }
        }
    })
    .await
    .ok()
}

const SOON: Duration = Duration::from_secs(10);

fn recheck_of(who: &SeedOutcome) -> Option<Signal> {
    Some(Signal::Recheck {
        org: who.org_id,
        user: who.user_id,
        instance: Uuid::nil(),
    })
}

fn revoke(org: &str, device: Uuid) -> String {
    format!("devices revoke --org {org} --device {device} --operator brian")
}

const SIGN_OUT: &str = "accounts sign-out --org acme --user ada --operator brian";

#[sqlx::test(migrations = false)]
async fn devices_list_prints_each_device(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let bob = seeded(&admin, "acme", "bob").await;
    let list = "devices list --org acme --user ada";
    let none = run(&app, list).await.unwrap();
    assert_eq!(none.text, "no devices");
    assert_eq!(none.json, json!({ "devices": [] }));

    let (mac, token) = enroll(&admin, &app, &ada, "Studio\nMac").await;
    let (old, _) = enroll(&admin, &app, &ada, "Old").await;
    enroll(&admin, &app, &bob, "Not hers").await;
    sqlx::query(
        "UPDATE devices SET last_seen_at = '2026-11-01T01:02:03Z', \
             revoked_at = '2026-11-02T01:02:03Z' WHERE id = $1",
    )
    .bind(old)
    .execute(&admin.pool)
    .await
    .unwrap();

    // Reading needs no operator.
    let report = run(&app, list).await.unwrap();
    assert_eq!(
        report.text,
        format!(
            "{mac}  Studio\\nMac  macos  last seen never\n\
             {old}  Old  macos  last seen 2026-11-01T01:02:03.000000Z  revoked"
        )
    );
    assert_eq!(
        report.json,
        json!({ "devices": [
            {
                "id": mac.to_string(),
                "name": "Studio\nMac",
                "platform": "macos",
                "lastSeenAt": null,
                "revokedAt": null,
            },
            {
                "id": old.to_string(),
                "name": "Old",
                "platform": "macos",
                "lastSeenAt": "2026-11-01T01:02:03.000000Z",
                "revokedAt": "2026-11-02T01:02:03.000000Z",
            },
        ]})
    );
    let hash: String = sqlx::query_scalar(
        "SELECT encode(token_hash, 'hex') FROM device_tokens WHERE device_id = $1",
    )
    .bind(mac)
    .fetch_one(&admin.pool)
    .await
    .unwrap();
    for output in [report.render(false), report.render(true)] {
        assert!(!output.contains(&token) && !output.contains(&hash));
    }
}

#[sqlx::test(migrations = false)]
async fn revoking_a_device_ends_its_session_and_is_recorded(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let (mac, token) = enroll(&admin, &app, &ada, "Mac").await;
    let (_, other) = enroll(&admin, &app, &ada, "Other").await;

    let report = run(&admin, &revoke("acme", mac)).await.unwrap();
    assert_eq!(report.text, format!("revoked Mac ({mac})"));
    assert_eq!(
        report.json,
        json!({
            "changed": true,
            "org": "acme",
            "username": "ada",
            "deviceId": mac.to_string(),
            "deviceName": "Mac",
        })
    );
    assert!(!is_live(&app, &token).await);
    assert!(is_live(&app, &other).await);

    let records = records(&admin).await;
    assert_eq!(records.len(), 1);
    let record = &records[0];
    assert_eq!(
        (record.operator.as_str(), record.action.as_str()),
        ("brian", "devices.revoke")
    );
    assert_eq!(
        (record.org_slug.as_deref(), record.username.as_deref()),
        (Some("acme"), Some("ada"))
    );
    assert_eq!(
        (record.org_id, record.user_id),
        (Some(ada.org_id), Some(ada.user_id))
    );
    assert_eq!(
        record.detail,
        json!({ "deviceId": mac.to_string(), "deviceName": "Mac" })
    );
}

#[sqlx::test(migrations = false)]
async fn revoking_twice_changes_nothing_and_records_once(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let (mac, _) = enroll(&admin, &app, &ada, "Mac").await;
    run(&admin, &revoke("acme", mac)).await.unwrap();
    let before = devices::list(&app, ada.org_id, ada.user_id).await.unwrap();

    let again = run(&admin, &revoke("acme", mac)).await.unwrap();
    assert_eq!(again.text, format!("device {mac} was already revoked"));
    assert_eq!(
        again.json,
        json!({
            "changed": false,
            "org": "acme",
            "username": "ada",
            "deviceId": mac.to_string(),
            "deviceName": "Mac",
        })
    );
    assert_eq!(
        devices::list(&app, ada.org_id, ada.user_id).await.unwrap(),
        before
    );
    assert_eq!(records(&admin).await.len(), 1);
}

#[sqlx::test(migrations = false)]
async fn a_device_of_another_org_is_not_found(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    seeded(&admin, "other", "bob").await;
    let (mac, token) = enroll(&admin, &app, &ada, "Mac").await;

    // One that exists elsewhere reads the same as one that does not exist.
    for device in [mac, Uuid::from_u128(7)] {
        let error = run(&admin, &revoke("other", device)).await.unwrap_err();
        assert_eq!(
            error.to_string(),
            format!("configuration error: --device: no device {device} in org other")
        );
        assert_eq!(error.exit_code(), 2);
    }
    assert!(is_live(&app, &token).await);
    assert!(records(&admin).await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn sign_out_ends_every_session_and_is_recorded(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let bob = seeded(&admin, "acme", "bob").await;
    let (_, one) = enroll(&admin, &app, &ada, "Mac").await;
    let (_, two) = enroll(&admin, &app, &ada, "Studio").await;
    let (_, bobs) = enroll(&admin, &app, &bob, "Mac").await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    let report = run(&admin, SIGN_OUT).await.unwrap();
    assert_eq!(report.text, "signed acme/ada out of 2 sessions");
    assert_eq!(
        report.json,
        json!({ "changed": true, "org": "acme", "username": "ada", "sessions": 2 })
    );
    assert_eq!(next_signal(&mut listener, SOON).await, recheck_of(&ada));
    assert!(!is_live(&app, &one).await && !is_live(&app, &two).await);
    assert!(is_live(&app, &bobs).await);
    let kept = devices::list(&app, ada.org_id, ada.user_id).await.unwrap();
    assert!(kept.len() == 2 && kept.iter().all(|d| d.revoked_at.is_none()));

    enroll(&admin, &app, &ada, "Again").await;
    let one = run(&admin, SIGN_OUT).await.unwrap();
    assert_eq!(one.text, "signed acme/ada out of 1 session");

    // With nothing left to end it is still recorded.
    let none = run(&admin, SIGN_OUT).await.unwrap();
    assert_eq!(none.text, "signed acme/ada out of 0 sessions");
    assert_eq!(none.json["changed"], false);
    let records = records(&admin).await;
    assert_eq!(records.len(), 3);
    for (record, sessions) in records.iter().zip([0, 1, 2]) {
        assert_eq!(record.action, "accounts.sign-out");
        assert_eq!(record.operator, "brian");
        assert_eq!(record.user_id, Some(ada.user_id));
        assert_eq!(record.username.as_deref(), Some("ada"));
        assert_eq!(record.detail, json!({ "sessions": sessions }));
    }
}

#[sqlx::test(migrations = false)]
async fn revoke_and_sign_out_need_an_operator(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let (mac, token) = enroll(&admin, &app, &ada, "Mac").await;

    for line in [
        format!("devices revoke --org acme --device {mac}"),
        // Before any lookup.
        format!("devices revoke --org nope --device {mac}"),
        "accounts sign-out --org acme --user ada".to_string(),
        "accounts sign-out --org nope --user ada".to_string(),
    ] {
        let error = run(&admin, &line).await.unwrap_err();
        assert!(
            matches!(error, CliError::OperatorRequired),
            "{line}: {error}"
        );
    }
    assert!(is_live(&app, &token).await);
    assert!(records(&admin).await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn a_revoke_sends_the_link_signal(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let (mac, _) = enroll(&admin, &app, &ada, "Mac").await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    run(&admin, &revoke("acme", mac)).await.unwrap();
    assert_eq!(next_signal(&mut listener, SOON).await, recheck_of(&ada));
}

#[sqlx::test(migrations = false)]
async fn the_link_signal_is_sent_even_when_the_record_fails(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let (mac, token) = enroll(&admin, &app, &ada, "Mac").await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    // The serving role may make either change but may not write the record.
    for line in [revoke("acme", mac), SIGN_OUT.to_string()] {
        let error = run(&app, &line).await.unwrap_err();
        assert!(
            matches!(error, CliError::NotRecorded { .. }),
            "{line}: {error}"
        );
        assert_eq!(next_signal(&mut listener, SOON).await, recheck_of(&ada));
    }
    assert!(!is_live(&app, &token).await);
}
