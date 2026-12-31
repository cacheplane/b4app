//! The operator's `accounts` commands against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub::cli::{self, Cli, CliError, Command, Report};
use b4hub_core::entitlements::{Allowance, STORAGE_RETAINED_BYTES};
use b4hub_core::ids::new_uuid;
use b4hub_db::accounts::{self, Identity, Principal};
use b4hub_db::orgs::{self, SeedOutcome};
use b4hub_db::{devices, entitlements, Db};
use clap::Parser;
use common::migrated;
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::PgPool;

async fn run(db: &Db, args: &[&str]) -> Result<Report, CliError> {
    let args = ["b4hub", "accounts"].iter().chain(args);
    match Cli::try_parse_from(args).unwrap().command {
        Command::Accounts { action } => cli::run_accounts(action, db, None).await,
        other => panic!("not an accounts command: {other:?}"),
    }
}

async fn text(db: &Db, args: &[&str]) -> String {
    run(db, args).await.unwrap().text
}

const SHOW: [&str; 5] = ["show", "--org", "acme", "--user", "ada"];

async fn seeded(admin: &Db, org: &str, username: &str) -> SeedOutcome {
    let email = format!("{username}@example.com");
    orgs::seed(admin, org, "The Org", username, "The Name", &email)
        .await
        .unwrap()
}

/// Sets when the account was made, in RFC 3339.
async fn created(admin: &Db, who: &SeedOutcome, at: &str) {
    sqlx::query("UPDATE users SET created_at = $2::timestamptz WHERE id = $1")
        .bind(who.user_id)
        .bind(at)
        .execute(&admin.pool)
        .await
        .unwrap();
}

/// What [`furnished`] made.
struct Furnished {
    who: SeedOutcome,
    apple: Uuid,
    passkey: Uuid,
    mac: Uuid,
    phone: Uuid,
    /// The Mac's token.
    token: String,
}

const PASSKEY_KEY: &str = "cHVibGljLWtleS1ieXRlcw";

/// `ada` of `acme` with an Apple ID, a passkey, a Mac, a revoked phone, 42 stored bytes and an
/// assignment.
async fn furnished(admin: &Db, app: &Db) -> Furnished {
    let who = seeded(admin, "acme", "ada").await;
    created(admin, &who, "2026-10-31T13:04:05Z").await;
    let principal = Principal {
        org_id: who.org_id,
        user_id: who.user_id,
    };
    let apple = Identity::Apple {
        id: new_uuid(),
        sub: "the-apple-sub".into(),
        email: Some("relay@privaterelay.appleid.com".into()),
        refresh_enc: Some(b"sealed-refresh".to_vec()),
    };
    let passkey = Identity::Passkey {
        credential_id: b"credential-id".to_vec(),
        passkey_json: json!({"cred": {"cred_id": "Y3JlZGVudGlhbC1pZA", "key": PASSKEY_KEY}}),
        user_handle: b"user-handle".to_vec(),
        name: "iCloud Keychain".into(),
    };
    let apple = accounts::add_identity(app, principal, apple).await.unwrap();
    let passkey = accounts::add_identity(app, principal, passkey)
        .await
        .unwrap();
    accounts::record_passkey_use(app, passkey, None)
        .await
        .unwrap();

    let mut enrolled = Vec::new();
    for (name, platform) in [("Studio", "macos"), ("Phone", "ios")] {
        let ttl = Duration::from_secs(600);
        let code = devices::create_enrollment_code(admin, who.org_id, who.user_id, ttl)
            .await
            .unwrap();
        enrolled.push(devices::redeem(app, &code, name, platform).await.unwrap());
    }
    let (mac, phone) = (enrolled[0].device_id, enrolled[1].device_id);
    devices::revoke_self(app, who.org_id, phone).await.unwrap();
    sqlx::query("UPDATE devices SET last_seen_at = '2026-11-01T01:02:03Z' WHERE id = $1")
        .bind(mac)
        .execute(&admin.pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO user_usage (org_id, user_id, stored_bytes) VALUES ($1, $2, 42)")
        .bind(who.org_id)
        .bind(who.user_id)
        .execute(&admin.pool)
        .await
        .unwrap();
    entitlements::assign(
        admin,
        who.org_id,
        Some(who.user_id),
        STORAGE_RETAINED_BYTES,
        Allowance::Limit(7),
        None,
        None,
    )
    .await
    .unwrap();
    Furnished {
        who,
        apple,
        passkey,
        mac,
        phone,
        token: enrolled[0].token.clone(),
    }
}

/// The lines under `heading`, up to the next heading.
fn section<'a>(text: &'a str, heading: &str) -> Vec<&'a str> {
    let lines: Vec<&str> = text
        .lines()
        .skip_while(|line| *line != heading)
        .skip(1)
        .take_while(|line| line.starts_with("  "))
        .collect();
    assert!(!lines.is_empty(), "no {heading} in {text}");
    lines
}

#[sqlx::test(migrations = false)]
async fn list_prints_one_line_per_account(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    assert_eq!(text(&admin, &["list"]).await, "no accounts");
    let ada = seeded(&admin, "acme", "ada").await;
    let bob = seeded(&admin, "other", "bob").await;
    created(&admin, &ada, "2026-10-30T13:04:05Z").await;
    created(&admin, &bob, "2026-10-31T13:04:05Z").await;
    accounts::suspend_user(&admin, ada.org_id, ada.user_id, "abuse")
        .await
        .unwrap();

    let (ada_line, bob_line) = (
        "acme/ada  ada@example.com  2026-10-30  suspended",
        "other/bob  bob@example.com  2026-10-31",
    );
    let report = run(&admin, &["list"]).await.unwrap();
    assert_eq!(report.text, format!("{bob_line}\n{ada_line}"));
    assert_eq!(
        report.json["accounts"][1],
        json!({
            "org": "acme",
            "orgName": "The Org",
            "username": "ada",
            "displayName": "The Name",
            "email": "ada@example.com",
            "appleEmail": null,
            "createdAt": "2026-10-30T13:04:05.000000Z",
            "suspended": true,
            "matched": null,
            "orgId": ada.org_id.to_string(),
            "userId": ada.user_id.to_string(),
        })
    );
    // Exactly as many as the limit is not a cut.
    assert_eq!(report.json["truncated"], false);
    let all = run(&admin, &["list", "--limit", "2"]).await.unwrap();
    assert_eq!(all.text, report.text);
    assert_eq!(all.json["truncated"], false);
    let cut = run(&admin, &["list", "--limit", "1"]).await.unwrap();
    assert_eq!(cut.text, format!("{bob_line}\nshowing the first 1"));
    assert_eq!(cut.json["accounts"].as_array().unwrap().len(), 1);
    assert_eq!(cut.json["truncated"], true);
    let most = usize::MAX.to_string();
    let most = run(&admin, &["list", "--limit", &most]).await.unwrap();
    assert_eq!(most.text, report.text);
    assert_eq!(text(&admin, &["list", "--org", "acme"]).await, ada_line);

    let unknown = run(&admin, &["list", "--org", "nope"]).await.unwrap_err();
    assert_eq!(
        unknown.to_string(),
        "configuration error: --org: no org has the slug nope"
    );
}

#[sqlx::test(migrations = false)]
async fn an_account_cannot_forge_a_line_and_may_have_no_email(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let who = seeded(&admin, "acme", "ada").await;
    sqlx::query("UPDATE users SET email = NULL, display_name = E'x\\nusage: 9' WHERE id = $1")
        .bind(who.user_id)
        .execute(&admin.pool)
        .await
        .unwrap();
    created(&admin, &who, "2026-10-31T13:04:05Z").await;

    let listed = run(&app, &["list"]).await.unwrap();
    assert_eq!(listed.text, "acme/ada  -  2026-10-31");
    assert_eq!(listed.json["accounts"][0]["email"], Value::Null);
    let shown = text(&app, &SHOW).await;
    assert!(shown.contains(r"  display name x\nusage: 9"), "{shown}");
    assert!(shown.contains("sign-in:\n  none\ndevices:\n  none\n"));
}

#[sqlx::test(migrations = false)]
async fn a_self_signed_up_account_is_shown_with_its_apple_email(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let apple = Identity::Apple {
        id: new_uuid(),
        sub: "another-apple-sub".into(),
        email: Some("relay@privaterelay.appleid.com".into()),
        refresh_enc: None,
    };
    accounts::create_personal_with(&app, apple, "Grace", None)
        .await
        .unwrap();

    for args in [&["list"][..], &["find", "relay@"]] {
        let report = run(&app, args).await.unwrap();
        assert!(
            report.text.contains("  relay@privaterelay.appleid.com  2"),
            "{}",
            report.text
        );
        let account = &report.json["accounts"][0];
        assert_eq!(account["email"], Value::Null);
        assert_eq!(account["appleEmail"], "relay@privaterelay.appleid.com");
    }

    // The user's own email is the one printed when there are both.
    furnished(&admin, &app).await;
    let both = run(&app, &["list", "--org", "acme"]).await.unwrap();
    assert_eq!(both.text, "acme/ada  ada@example.com  2026-10-31");
    assert_eq!(
        both.json["accounts"][0]["appleEmail"],
        "relay@privaterelay.appleid.com"
    );
}

#[sqlx::test(migrations = false)]
async fn find_with_no_match_says_so(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    created(&admin, &ada, "2026-10-31T13:04:05Z").await;

    let none = run(&admin, &["find", "nobody"]).await.unwrap();
    assert_eq!(none.text, "no accounts");
    assert_eq!(none.json, json!({ "accounts": [], "truncated": false }));

    let one = run(&admin, &["find", "ADA@"]).await.unwrap();
    assert_eq!(
        one.text,
        "acme/ada  ada@example.com  2026-10-31  matched: email"
    );
    assert_eq!(one.json["accounts"][0]["matched"], "email");
}

#[sqlx::test(migrations = false)]
async fn find_says_when_the_limit_cut_the_list(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    for n in 0..50 {
        seeded(&admin, "acme", &format!("user-{n}")).await;
    }
    let all = run(&admin, &["find", "user-"]).await.unwrap();
    assert_eq!(all.text.lines().count(), 50);
    assert_eq!(all.json["truncated"], false);

    seeded(&admin, "acme", "user-50").await;
    let cut = run(&admin, &["find", "user-"]).await.unwrap();
    assert_eq!(cut.text.lines().count(), 51);
    assert_eq!(cut.text.lines().last(), Some("showing the first 50"));
    assert_eq!(cut.json["accounts"].as_array().unwrap().len(), 50);
    assert_eq!(cut.json["truncated"], true);
}

#[sqlx::test(migrations = false)]
async fn show_prints_every_section(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let made = furnished(&admin, &app).await;
    // As the role row-level security binds, like a hosted hub's owner.
    let shown = text(&app, &SHOW).await;

    let headings: Vec<&str> = shown.lines().filter(|l| !l.starts_with(' ')).collect();
    assert_eq!(
        headings,
        [
            "account:",
            "suspended: no",
            "sign-in:",
            "devices:",
            "usage:",
            "entitlements:"
        ]
    );
    assert_eq!(
        section(&shown, "account:"),
        [
            "  org acme (The Org)",
            "  username ada",
            "  display name The Name",
            "  email ada@example.com",
            "  created 2026-10-31T13:04:05.000000Z",
            &format!("  user id {}", made.who.user_id),
            &format!("  org id {}", made.who.org_id),
        ]
    );
    let sign_in = section(&shown, "sign-in:");
    assert_eq!(sign_in.len(), 2);
    let apple = format!(
        "  {}  apple  relay@privaterelay.appleid.com  created ",
        made.apple
    );
    assert!(sign_in[0].starts_with(&apple), "{shown}");
    assert!(sign_in[0].ends_with("  last used never"), "{shown}");
    let passkey = format!("  {}  passkey  created ", made.passkey);
    assert!(sign_in[1].starts_with(&passkey), "{shown}");
    assert!(sign_in[1].contains("  last used 2"), "{shown}");
    let devices = section(&shown, "devices:");
    assert_eq!(
        devices[0],
        format!(
            "  {}  Studio  macos  last seen 2026-11-01T01:02:03.000000Z",
            made.mac
        )
    );
    let phone = format!("  {}  Phone  ios  last seen ", made.phone);
    assert!(devices[1].starts_with(&phone), "{shown}");
    assert!(devices[1].ends_with("  revoked"), "{shown}");
    assert_eq!(
        section(&shown, "usage:"),
        ["  storedBytes 42", "  recountedAt never"]
    );
    sqlx::query("UPDATE user_usage SET recounted_at = '2026-11-02T01:02:03Z'")
        .execute(&admin.pool)
        .await
        .unwrap();
    assert_eq!(
        section(&text(&app, &SHOW).await, "usage:")[1],
        "  recountedAt 2026-11-02T01:02:03.000000Z"
    );
    assert!(
        section(&shown, "entitlements:").contains(&"  storage.retainedBytes 7 user"),
        "{shown}"
    );

    for (args, message) in [
        (
            ["show", "--org", "nope", "--user", "ada"],
            "configuration error: --org: no org has the slug nope",
        ),
        (
            ["show", "--org", "acme", "--user", "nope"],
            "configuration error: --user: no user nope in org acme",
        ),
    ] {
        let error = run(&admin, &args).await.unwrap_err();
        assert_eq!(
            (error.to_string().as_str(), error.exit_code()),
            (message, 2)
        );
    }
}

#[sqlx::test(migrations = false)]
async fn show_names_the_org_as_the_cause_of_a_suspension(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    accounts::suspend_org(&admin, ada.org_id, "unpaid")
        .await
        .unwrap();
    let by_org = run(&admin, &SHOW).await.unwrap();
    let at = by_org.json["suspension"]["at"].as_str().unwrap();
    let line = format!("suspended: since {at} (unpaid) by org");
    assert!(by_org.text.lines().any(|l| l == line), "{}", by_org.text);
    assert_eq!(by_org.json["suspended"], true);
    assert_eq!(by_org.json["suspension"]["byOrg"], true);

    accounts::suspend_user(&admin, ada.org_id, ada.user_id, "abuse")
        .await
        .unwrap();
    let own = run(&admin, &SHOW).await.unwrap();
    let at = own.json["suspension"]["at"].as_str().unwrap();
    let line = format!("suspended: since {at} (abuse)");
    assert!(own.text.lines().any(|l| l == line), "{}", own.text);
    assert_eq!(own.json["suspension"]["byOrg"], false);
}

#[sqlx::test(migrations = false)]
async fn show_never_prints_a_credential(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let made = furnished(&admin, &app).await;
    // Every value of the columns that hold one, as the database itself writes it.
    let mut secrets: Vec<String> = sqlx::query_scalar(
        "SELECT v FROM user_identities, LATERAL (VALUES (apple_sub), (passkey::text), \
             (encode(credential_id, 'hex')), (encode(credential_id, 'escape')), \
             (encode(user_handle, 'hex')), (encode(user_handle, 'escape')), \
             (encode(apple_refresh_token_enc, 'hex')), \
             (encode(apple_refresh_token_enc, 'escape'))) AS s (v) WHERE v IS NOT NULL \
         UNION ALL SELECT encode(token_hash, 'hex') FROM device_tokens",
    )
    .fetch_all(&admin.pool)
    .await
    .unwrap();
    // Three of the Apple ID, five of the passkey, and the Mac's token hash.
    assert_eq!(secrets.len(), 9, "{secrets:?}");
    secrets.extend([made.token, PASSKEY_KEY.into(), "Y3JlZGVudGlhbC1pZA".into()]);
    secrets.extend(["apple_refresh_token", "refresh", "handle", "iCloud"].map(String::from));

    for args in [&SHOW[..], &["list"], &["find", "ada"]] {
        let report = run(&admin, args).await.unwrap();
        for output in [report.render(false), report.render(true)] {
            assert!(output.contains("ada@example.com"));
            for secret in &secrets {
                assert!(!output.contains(secret.as_str()), "{secret} in {output}");
            }
        }
    }
}

#[sqlx::test(migrations = false)]
async fn show_prints_json(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let made = furnished(&admin, &app).await;
    let mut shown = run(&admin, &SHOW).await.unwrap().json;

    // Times the test did not choose.
    for path in [
        "/signIn/0/createdAt",
        "/signIn/1/createdAt",
        "/signIn/1/lastUsedAt",
        "/devices/1/revokedAt",
        "/devices/1/lastSeenAt",
    ] {
        let time = shown.pointer_mut(path).unwrap().take();
        assert!(
            time.is_null() && path.ends_with("lastSeenAt")
                || time.as_str().is_some_and(|t| t.ends_with('Z')),
            "{path}: {time}"
        );
    }
    let entitlements = shown["entitlements"].take();
    assert!(entitlements
        .as_array()
        .unwrap()
        .contains(&json!({"key": "storage.retainedBytes", "value": 7, "source": "user"})));
    assert_eq!(
        shown,
        json!({
            "org": "acme",
            "orgName": "The Org",
            "username": "ada",
            "displayName": "The Name",
            "email": "ada@example.com",
            "createdAt": "2026-10-31T13:04:05.000000Z",
            "orgId": made.who.org_id.to_string(),
            "userId": made.who.user_id.to_string(),
            "suspended": false,
            "suspension": null,
            "signIn": [
                {
                    "id": made.apple.to_string(),
                    "kind": "apple",
                    "appleEmail": "relay@privaterelay.appleid.com",
                    "createdAt": null,
                    "lastUsedAt": null,
                },
                {
                    "id": made.passkey.to_string(),
                    "kind": "passkey",
                    "appleEmail": null,
                    "createdAt": null,
                    "lastUsedAt": null,
                },
            ],
            "devices": [
                {
                    "id": made.mac.to_string(),
                    "name": "Studio",
                    "platform": "macos",
                    "lastSeenAt": "2026-11-01T01:02:03.000000Z",
                    "revokedAt": null,
                },
                {
                    "id": made.phone.to_string(),
                    "name": "Phone",
                    "platform": "ios",
                    "lastSeenAt": null,
                    "revokedAt": null,
                },
            ],
            "usage": { "storedBytes": 42, "recountedAt": null },
            "entitlements": null,
        })
    );
}
