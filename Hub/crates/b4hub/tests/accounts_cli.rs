//! The operator's `accounts` commands against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use b4hub::apple::{seal_refresh_token, AppleGrant, AppleRevoker, RevokeError};
use b4hub::cli::{self, Cli, CliError, Command, ConfigError, Report, Settings};
use b4hub::deletion::AppleAccess;
use b4hub_core::entitlements::{Allowance, STORAGE_RETAINED_BYTES};
use b4hub_core::ids::new_uuid;
use b4hub_db::accounts::{self, DeviceSpec, Identity, Principal};
use b4hub_db::devices::Session;
use b4hub_db::operator::{self, Recorded};
use b4hub_db::orgs::{self, SeedOutcome};
use b4hub_db::signals::{Listener, Signal};
use b4hub_db::{devices, entitlements, Db};
use clap::Parser;
use common::{admin_url, migrated};
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::PgPool;

/// Runs an `accounts` command as `cli::run` does, with the operator `--operator` names, if any. It
/// may not ask for what only `delete` needs.
async fn run(db: &Db, args: &[&str]) -> Result<Report, CliError> {
    run_with(db, args, || {
        panic!("the command asked for Apple's settings")
    })
    .await
}

async fn run_with(
    db: &Db,
    args: &[&str],
    apple: impl FnOnce() -> Result<AppleAccess, ConfigError>,
) -> Result<Report, CliError> {
    let cli = Cli::try_parse_from(["b4hub", "accounts"].iter().chain(args)).unwrap();
    let operator = cli::operator(cli.operator.as_deref(), &Settings::default()).ok();
    match cli.command {
        Command::Accounts { action } => {
            cli::run_accounts(action, db, operator.as_ref(), apple).await
        }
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

/// The project server's table of totals, as its `Preview/hub/schema.sql` makes it.
async fn install_project_usage(admin: &Db) {
    sqlx::raw_sql(
        "CREATE SCHEMA b4projects; \
         CREATE TABLE b4projects.usage ( \
             org_id uuid NOT NULL, \
             owner_id uuid NOT NULL, \
             project_count bigint NOT NULL DEFAULT 0, \
             retained_bytes bigint NOT NULL DEFAULT 0, \
             PRIMARY KEY (org_id, owner_id)); \
         ALTER TABLE b4projects.usage ENABLE ROW LEVEL SECURITY; \
         ALTER TABLE b4projects.usage FORCE ROW LEVEL SECURITY; \
         CREATE POLICY tenant_isolation ON b4projects.usage USING \
             (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid); \
         GRANT USAGE ON SCHEMA b4projects TO b4hub_app; \
         GRANT SELECT ON b4projects.usage TO b4hub_app;",
    )
    .execute(&admin.pool)
    .await
    .unwrap();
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
        [
            "  storedBytes 42",
            "  recountedAt never",
            "  projects not installed"
        ]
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
async fn show_prints_project_usage_where_the_project_schema_is_installed(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    install_project_usage(&admin).await;

    // As the role row-level security binds, which sees no row unless the read sets the tenant.
    let none = run(&app, &SHOW).await.unwrap();
    assert_eq!(
        section(&none.text, "usage:")[2..],
        ["  projects 0 · retainedBytes 0"]
    );
    assert_eq!(
        none.json["projects"],
        json!({ "count": 0, "retainedBytes": 0 })
    );

    sqlx::query("INSERT INTO b4projects.usage VALUES ($1, $2, 3, 4096)")
        .bind(ada.org_id)
        .bind(ada.user_id)
        .execute(&admin.pool)
        .await
        .unwrap();
    let shown = run(&app, &SHOW).await.unwrap();
    assert_eq!(
        section(&shown.text, "usage:")[2..],
        ["  projects 3 · retainedBytes 4096"]
    );
    assert_eq!(
        shown.json["projects"],
        json!({ "count": 3, "retainedBytes": 4096 })
    );

    // An operator role without the grants still gets the rest of the account.
    sqlx::query("REVOKE ALL ON SCHEMA b4projects FROM b4hub_app")
        .execute(&admin.pool)
        .await
        .unwrap();
    let withheld = run(&app, &SHOW).await.unwrap();
    assert_eq!(
        section(&withheld.text, "usage:")[2..],
        ["  projects not readable by this role"]
    );
    assert_eq!(withheld.json["projects"], json!({ "readable": false }));
    assert_eq!(withheld.json["username"], "ada");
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
            "projects": null,
            "entitlements": null,
        })
    );
}

/// Runs `suspend` for the subject, as `--org` and perhaps `--user`, with a reason and an operator.
async fn suspend(db: &Db, subject: &[&str], reason: &str) -> Result<Report, CliError> {
    let rest = ["--reason", reason, "--operator", "brian"];
    run(db, &[&["suspend"], subject, &rest].concat()).await
}

async fn resume(db: &Db, subject: &[&str]) -> Result<Report, CliError> {
    run(
        db,
        &[&["resume"], subject, &["--operator", "brian"]].concat(),
    )
    .await
}

const ADA: [&str; 4] = ["--org", "acme", "--user", "ada"];
const ACME: [&str; 2] = ["--org", "acme"];

/// Enrolls a device for the user and returns its token.
async fn enroll(admin: &Db, app: &Db, who: &SeedOutcome) -> String {
    let ttl = Duration::from_secs(600);
    let code = devices::create_enrollment_code(admin, who.org_id, who.user_id, ttl)
        .await
        .unwrap();
    let enrolled = devices::redeem(app, &code, "Mac", "macos").await.unwrap();
    enrolled.token.clone()
}

/// Whether the token's account is suspended. The token must still stand for a session.
async fn is_suspended(app: &Db, token: &str) -> bool {
    match devices::session(app, token).await.unwrap() {
        Some(Session::Suspended(_)) => true,
        Some(Session::Active(_)) => false,
        None => panic!("the token has no session"),
    }
}

/// Every record, newest first.
async fn records(admin: &Db) -> Vec<Recorded> {
    operator::list(admin, None, None, 100).await.unwrap()
}

/// The users the instances were asked to check the links of, in order. It sends a signal of its
/// own and reads up to that one, so a signal that should not be there is not missed.
async fn rechecked(listener: &mut Listener, admin: &Db) -> Vec<Uuid> {
    let end = new_uuid();
    b4hub_db::signals::recheck(admin, end, end, Uuid::nil())
        .await
        .unwrap();
    let mut users = Vec::new();
    loop {
        let next = tokio::time::timeout(Duration::from_secs(10), listener.next());
        match next.await.expect("a signal in time").unwrap() {
            Signal::Recheck { user, .. } if user == end => return users,
            Signal::Recheck { user, instance, .. } => {
                assert_eq!(instance, Uuid::nil());
                users.push(user);
            }
            _ => {}
        }
    }
}

#[sqlx::test(migrations = false)]
async fn suspending_a_user_refuses_its_token_and_is_recorded(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let bob = seeded(&admin, "acme", "bob").await;
    let token = enroll(&admin, &app, &ada).await;
    let bobs = enroll(&admin, &app, &bob).await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    let report = suspend(&admin, &ADA, "  sent spam ").await.unwrap();
    assert_eq!(report.text, "suspended acme/ada");
    assert!(is_suspended(&app, &token).await);
    assert!(!is_suspended(&app, &bobs).await);
    assert_eq!(rechecked(&mut listener, &admin).await, [ada.user_id]);

    let records = records(&admin).await;
    assert_eq!(records.len(), 1);
    let record = &records[0];
    assert_eq!(
        (record.operator.as_str(), record.action.as_str()),
        ("brian", "accounts.suspend")
    );
    assert_eq!(
        (record.org_slug.as_deref(), record.username.as_deref()),
        (Some("acme"), Some("ada"))
    );
    assert_eq!(
        (record.org_id, record.user_id),
        (Some(ada.org_id), Some(ada.user_id))
    );
    assert_eq!(record.detail, json!({ "reason": "sent spam" }));
}

#[sqlx::test(migrations = false)]
async fn suspending_an_org_suspends_and_signals_every_user(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let bob = seeded(&admin, "acme", "bob").await;
    let eve = seeded(&admin, "other", "eve").await;
    let mut tokens = Vec::new();
    for who in [&ada, &bob, &eve] {
        tokens.push(enroll(&admin, &app, who).await);
    }
    let mut listener = Listener::connect(&admin).await.unwrap();

    let report = suspend(&admin, &ACME, "unpaid").await.unwrap();
    assert_eq!(report.text, "suspended org acme (2 users)");
    assert!(is_suspended(&app, &tokens[0]).await && is_suspended(&app, &tokens[1]).await);
    assert!(!is_suspended(&app, &tokens[2]).await);
    let both = [ada.user_id, bob.user_id];
    assert_eq!(rechecked(&mut listener, &admin).await, both);

    let resumed = resume(&admin, &ACME).await.unwrap();
    assert_eq!(resumed.text, "resumed org acme");
    assert!(!is_suspended(&app, &tokens[0]).await && !is_suspended(&app, &tokens[1]).await);
    assert_eq!(rechecked(&mut listener, &admin).await, both);

    let records = records(&admin).await;
    let expected = [
        ("accounts.resume", json!({})),
        ("accounts.suspend", json!({ "reason": "unpaid" })),
    ];
    assert_eq!(records.len(), expected.len());
    for (record, (action, detail)) in records.iter().zip(expected) {
        assert_eq!((record.action.as_str(), &record.detail), (action, &detail));
        assert_eq!(record.org_id, Some(ada.org_id));
        assert_eq!(record.org_slug.as_deref(), Some("acme"));
        assert_eq!((record.user_id, &record.username), (None, &None));
    }

    let report = suspend(&admin, &["--org", "other"], "x").await.unwrap();
    assert_eq!(report.text, "suspended org other (1 user)");
}

#[sqlx::test(migrations = false)]
async fn suspending_twice_records_once(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    suspend(&admin, &ADA, "first").await.unwrap();
    // The org is not suspended because one of its users is, nor the other way round.
    suspend(&admin, &ACME, "first").await.unwrap();
    let mut listener = Listener::connect(&admin).await.unwrap();

    let user = suspend(&admin, &ADA, "second").await.unwrap();
    assert_eq!(user.text, "acme/ada was already suspended");
    let org = suspend(&admin, &ACME, "second").await.unwrap();
    assert_eq!(org.text, "org acme was already suspended");
    assert!(rechecked(&mut listener, &admin).await.is_empty());
    assert_eq!(records(&admin).await.len(), 2);
    let kept = accounts::suspension(&admin, ada.org_id, ada.user_id).await;
    assert_eq!(kept.unwrap().unwrap().reason, "first");
}

#[sqlx::test(migrations = false)]
async fn resuming_restores_the_same_token(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let token = enroll(&admin, &app, &ada).await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    // One that is not suspended is left alone.
    let user = resume(&admin, &ADA).await.unwrap();
    assert_eq!(user.text, "acme/ada was not suspended");
    let org = resume(&admin, &ACME).await.unwrap();
    assert_eq!(org.text, "org acme was not suspended");
    assert!(rechecked(&mut listener, &admin).await.is_empty());
    assert!(records(&admin).await.is_empty());

    suspend(&admin, &ADA, "abuse").await.unwrap();
    assert!(is_suspended(&app, &token).await);
    let report = resume(&admin, &ADA).await.unwrap();
    assert_eq!(report.text, "resumed acme/ada");
    assert!(!is_suspended(&app, &token).await);
    assert_eq!(rechecked(&mut listener, &admin).await, [ada.user_id; 2]);
    let records = records(&admin).await;
    assert_eq!(records.len(), 2);
    assert_eq!(records[0].action, "accounts.resume");
    assert_eq!(records[0].user_id, Some(ada.user_id));
    assert_eq!(records[0].username.as_deref(), Some("ada"));
    assert_eq!(records[0].detail, json!({}));
}

#[sqlx::test(migrations = false)]
async fn resuming_a_user_in_a_suspended_org_says_the_org_is_still_suspended(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let token = enroll(&admin, &app, &ada).await;
    suspend(&admin, &ACME, "unpaid").await.unwrap();
    suspend(&admin, &ADA, "abuse").await.unwrap();

    let report = resume(&admin, &ADA).await.unwrap();
    assert_eq!(report.text, "resumed acme/ada\norg acme is still suspended");
    let expected = |changed: bool| {
        json!({
            "changed": changed,
            "org": "acme",
            "username": "ada",
            "suspended": true,
            "orgSuspended": true,
        })
    };
    assert_eq!(report.json, expected(true));
    assert!(is_suspended(&app, &token).await);
    let shown = text(&admin, &SHOW).await;
    assert!(shown.contains(" (unpaid) by org\n"), "{shown}");

    // The user has no suspension of its own left to lift.
    let again = resume(&admin, &ADA).await.unwrap();
    assert_eq!(
        again.text,
        "acme/ada was not suspended\norg acme is still suspended"
    );
    assert_eq!(again.json, expected(false));
    assert_eq!(records(&admin).await.len(), 3);
}

#[sqlx::test(migrations = false)]
async fn resuming_an_org_says_how_many_users_are_still_suspended(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let bob = seeded(&admin, "acme", "bob").await;
    let eve = seeded(&admin, "acme", "eve").await;
    let hers = enroll(&admin, &app, &ada).await;
    let theirs = enroll(&admin, &app, &eve).await;
    suspend(&admin, &ADA, "abuse").await.unwrap();
    suspend(&admin, &ACME, "unpaid").await.unwrap();
    // One suspended while the org already is stays suspended too.
    let bobs = ["--org", "acme", "--user", "bob"];
    let report = suspend(&admin, &bobs, "abuse").await.unwrap();
    assert_eq!(report.text, "suspended acme/bob");
    assert_eq!(report.json["orgSuspended"], true);
    assert_eq!(records(&admin).await[0].user_id, Some(bob.user_id));

    let report = resume(&admin, &ACME).await.unwrap();
    assert_eq!(
        report.text,
        "resumed org acme\n2 users in org acme are still suspended"
    );
    assert_eq!(report.json["suspended"], false);
    assert_eq!(report.json["usersStillSuspended"], 2);
    assert!(is_suspended(&app, &hers).await);
    assert!(!is_suspended(&app, &theirs).await);

    resume(&admin, &bobs).await.unwrap();
    let again = resume(&admin, &ACME).await.unwrap();
    assert_eq!(
        again.text,
        "org acme was not suspended\n1 user in org acme is still suspended"
    );
    assert_eq!(again.json["usersStillSuspended"], 1);
}

#[sqlx::test(migrations = false)]
async fn suspend_needs_a_reason_and_an_operator(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let token = enroll(&admin, &app, &ada).await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    let command = ["b4hub", "accounts", "suspend", "--org", "acme"];
    for reason in [&[][..], &["--reason", ""], &["--reason", "  "]] {
        let error = Cli::try_parse_from(command.iter().chain(reason)).unwrap_err();
        assert!(error.to_string().contains("--reason"), "{error}");
    }
    for args in [
        &["suspend", "--org", "acme", "--reason", "x"][..],
        &["suspend", "--org", "acme", "--user", "ada", "--reason", "x"],
        &["resume", "--org", "acme"],
        &["resume", "--org", "acme", "--user", "ada"],
        // Before any lookup.
        &["suspend", "--org", "nope", "--reason", "x"],
        &["resume", "--org", "nope"],
    ] {
        let error = run(&admin, args).await.unwrap_err();
        assert!(
            matches!(error, CliError::OperatorRequired),
            "{args:?}: {error}"
        );
    }
    // A user that is not there does not fall back to the org.
    let nobody = ["--org", "acme", "--user", "nope"];
    let error = suspend(&admin, &nobody, "x").await.unwrap_err();
    assert_eq!(
        error.to_string(),
        "configuration error: --user: no user nope in org acme"
    );
    assert!(!is_suspended(&app, &token).await);
    assert!(rechecked(&mut listener, &admin).await.is_empty());
    assert!(records(&admin).await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn the_link_signals_are_sent_even_when_the_record_fails(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let bob = seeded(&admin, "acme", "bob").await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    // The serving role may suspend but may not write the record.
    for (subject, signalled) in [
        (&ADA[..], vec![ada.user_id]),
        (&ACME, vec![ada.user_id, bob.user_id]),
    ] {
        let error = suspend(&app, subject, "x").await.unwrap_err();
        assert!(matches!(error, CliError::NotRecorded { .. }), "{error}");
        assert_eq!(rechecked(&mut listener, &admin).await, signalled);
    }
}

/// A read that fails once the change is made leaves its value out of the report, no more.
#[sqlx::test(migrations = false)]
async fn a_change_is_reported_even_when_a_read_after_it_fails(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "acme", "ada").await;
    // The change itself renames a column of the other table, which a read after it needs.
    for (command, table, other, column, text, unread) in [
        (
            "suspend",
            "users",
            "orgs",
            "suspended_at",
            "suspended acme/ada",
            &["orgSuspended"][..],
        ),
        (
            "resume",
            "users",
            "orgs",
            "suspended_reason",
            "resumed acme/ada",
            &["suspended", "orgSuspended"],
        ),
        (
            "suspend",
            "orgs",
            "users",
            "username",
            "suspended org acme",
            &["users"],
        ),
        (
            "resume",
            "orgs",
            "users",
            "username",
            "resumed org acme",
            &["usersStillSuspended"],
        ),
    ] {
        sqlx::raw_sql(&format!(
            "CREATE FUNCTION break() RETURNS trigger LANGUAGE plpgsql AS \
             $$ BEGIN ALTER TABLE {other} RENAME COLUMN {column} TO gone; RETURN NULL; END $$; \
             CREATE TRIGGER break AFTER UPDATE ON {table} \
             FOR EACH STATEMENT EXECUTE FUNCTION break();"
        ))
        .execute(&admin.pool)
        .await
        .unwrap();

        let before = records(&admin).await.len();
        let subject = if table == "users" { &ADA[..] } else { &ACME };
        let report = match command {
            "suspend" => suspend(&admin, subject, "x").await,
            _ => resume(&admin, subject).await,
        }
        .unwrap();
        assert_eq!(report.text, text);
        assert_eq!(report.json["changed"], true);
        for key in unread {
            assert_eq!(report.json.get(key), Some(&Value::Null), "{text}: {key}");
        }
        assert_eq!(records(&admin).await.len(), before + 1);

        sqlx::raw_sql(&format!(
            "DROP FUNCTION break CASCADE; ALTER TABLE {other} RENAME COLUMN gone TO {column};"
        ))
        .execute(&admin.pool)
        .await
        .unwrap();
    }
}

#[sqlx::test(migrations = false)]
async fn suspend_prints_json(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    seeded(&admin, "acme", "ada").await;
    seeded(&admin, "acme", "bob").await;
    let user = |changed: bool, suspended: bool| {
        json!({
            "changed": changed,
            "org": "acme",
            "username": "ada",
            "suspended": suspended,
            "orgSuspended": false,
        })
    };
    let org = |changed: bool| {
        json!({
            "changed": changed,
            "org": "acme",
            "username": null,
            "suspended": true,
            "users": 2,
        })
    };
    for changed in [true, false] {
        let report = suspend(&admin, &ADA, "abuse").await.unwrap();
        assert_eq!(report.json, user(changed, true));
    }
    for changed in [true, false] {
        let report = resume(&admin, &ADA).await.unwrap();
        assert_eq!(report.json, user(changed, false));
    }
    for changed in [true, false] {
        let report = suspend(&admin, &ACME, "unpaid").await.unwrap();
        assert_eq!(report.json, org(changed));
    }
    for changed in [true, false] {
        let report = resume(&admin, &ACME).await.unwrap();
        assert_eq!(
            report.json,
            json!({
                "changed": changed,
                "org": "acme",
                "username": null,
                "suspended": false,
                "usersStillSuspended": 0,
            })
        );
    }
}

// ---- Deleting ----

const SECRET_KEY: [u8; 32] = [7; 32];
const TOKEN: &str = "the-refresh-token";
const SUB: &str = "001.the-apple-sub";
const RELAY_EMAIL: &str = "relay@privaterelay.appleid.com";

/// A revoker that keeps every refresh token it is handed, and refuses each when `fail`.
#[derive(Clone, Default)]
struct Recording {
    seen: Arc<Mutex<Vec<String>>>,
    fail: bool,
}

impl Recording {
    fn refusing() -> Recording {
        Recording {
            fail: true,
            ..Recording::default()
        }
    }

    fn seen(&self) -> Vec<String> {
        self.seen.lock().unwrap().clone()
    }
}

impl AppleRevoker for Recording {
    async fn revoke(&self, grant: &AppleGrant) -> Result<(), RevokeError> {
        self.seen.lock().unwrap().push(grant.refresh_token.clone());
        match self.fail {
            true => Err(RevokeError::Failed("the test revoker refuses")),
            false => Ok(()),
        }
    }
}

struct Personal {
    who: Principal,
    token: String,
}

/// `ada`, the owner of the personal org `acme`, signed up with `identity` on a Mac.
async fn personal(admin: &Db, app: &Db, identity: Identity) -> Personal {
    let device = DeviceSpec {
        name: "Mac".into(),
        platform: devices::Platform::Macos,
    };
    let created = accounts::create_personal(app, identity, device)
        .await
        .unwrap();
    sqlx::query("UPDATE orgs SET slug = 'acme' WHERE id = $1")
        .bind(created.org_id)
        .execute(&admin.pool)
        .await
        .unwrap();
    sqlx::query("UPDATE users SET username = 'ada', email = 'ada@example.com' WHERE id = $1")
        .bind(created.user_id)
        .execute(&admin.pool)
        .await
        .unwrap();
    Personal {
        who: Principal {
            org_id: created.org_id,
            user_id: created.user_id,
        },
        token: created.token,
    }
}

/// An Apple ID holding `refresh`, sealed under `key`.
fn apple_id(key: &[u8; 32], sub: &str, refresh: &str) -> Identity {
    let id = new_uuid();
    let grant = AppleGrant {
        client_id: "run.b4.app".into(),
        refresh_token: refresh.into(),
    };
    Identity::Apple {
        id,
        sub: sub.into(),
        email: Some(RELAY_EMAIL.into()),
        refresh_enc: Some(seal_refresh_token(key, id, &grant).unwrap()),
    }
}

fn a_passkey() -> Identity {
    Identity::Passkey {
        credential_id: b"credential-id".to_vec(),
        passkey_json: json!({}),
        user_handle: b"user-handle".to_vec(),
        name: "iCloud Keychain".into(),
    }
}

const DELETE_ADA: [&str; 9] = [
    "delete",
    "--org",
    "acme",
    "--user",
    "ada",
    "--confirm",
    "ada",
    "--operator",
    "brian",
];

async fn delete(db: &Db, args: &[&str], revoker: &Recording) -> Result<Report, CliError> {
    run_with(db, args, || {
        Ok(AppleAccess {
            secret_key: SECRET_KEY,
            revoker: Arc::new(revoker.clone()),
        })
    })
    .await
}

/// Runs `delete` for ada through `cli::run`, with the owner's URL and `settings`.
async fn delete_with_settings(pool: &PgPool, settings: &[(&str, &str)]) -> Result<(), CliError> {
    let cli = Cli::try_parse_from(["b4hub", "accounts"].iter().chain(&DELETE_ADA)).unwrap();
    let url = admin_url(pool);
    let pairs = [&[("DATABASE_ADMIN_URL", url.as_str())], settings].concat();
    cli::run(cli, &Settings::from_pairs(pairs)).await
}

/// `[7; 32]`, as `B4HUB_SECRET_KEY` holds it.
const SECRET_KEY_BASE64: &str = "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=";

/// Checks that nothing of ada's went, nothing was signalled, and nothing was recorded.
async fn assert_untouched(admin: &Db, app: &Db, ada: &Personal, listener: &mut Listener) {
    assert!(devices::authenticate(app, &ada.token)
        .await
        .unwrap()
        .is_some());
    let identities = accounts::list_identities(admin, ada.who).await.unwrap();
    assert_eq!(identities.len(), 1);
    assert!(rechecked(listener, admin).await.is_empty());
    assert!(records(admin).await.is_empty());
}

/// Checks that `text` names nothing private of ada's.
fn assert_holds_no_secret(text: &str) {
    for secret in [TOKEN, SUB, RELAY_EMAIL, "ada@example.com", "@"] {
        assert!(!text.contains(secret), "{secret} in {text}");
    }
}

#[sqlx::test(migrations = false)]
async fn delete_removes_the_account_and_is_recorded(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, a_passkey()).await;
    let bob = seeded(&admin, "other", "bob").await;
    let bobs = enroll(&admin, &app, &bob).await;
    // A suspended account can be deleted.
    accounts::suspend_user(&admin, ada.who.org_id, ada.who.user_id, "abuse")
        .await
        .unwrap();
    let mut listener = Listener::connect(&admin).await.unwrap();

    let report = delete(&admin, &DELETE_ADA, &Recording::default())
        .await
        .unwrap();
    assert_eq!(report.text, "deleted acme/ada");
    let user_id = ada.who.user_id.to_string();
    assert_eq!(
        report.json,
        json!({ "changed": true, "org": "acme", "username": "ada", "userId": user_id })
    );
    assert!(devices::session(&app, &ada.token).await.unwrap().is_none());
    assert!(devices::authenticate(&app, &ada.token)
        .await
        .unwrap()
        .is_none());
    assert_eq!(rechecked(&mut listener, &admin).await, [ada.who.user_id]);
    // Only bob is left.
    assert!(devices::authenticate(&app, &bobs).await.unwrap().is_some());
    let left = run(&admin, &["list"]).await.unwrap();
    assert_eq!(left.json["accounts"].as_array().unwrap().len(), 1);
    assert_eq!(left.json["accounts"][0]["username"], "bob");

    let records = records(&admin).await;
    assert_eq!(records.len(), 1);
    let record = &records[0];
    assert_eq!(
        (record.operator.as_str(), record.action.as_str()),
        ("brian", "accounts.delete")
    );
    assert_eq!(
        (record.org_slug.as_deref(), record.username.as_deref()),
        (Some("acme"), Some("ada"))
    );
    assert_eq!(
        (record.org_id, record.user_id),
        (Some(ada.who.org_id), Some(ada.who.user_id))
    );
    assert_eq!(record.detail, json!({ "userId": user_id }));
}

#[sqlx::test(migrations = false)]
async fn delete_revokes_at_apple_first(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, apple_id(&SECRET_KEY, SUB, TOKEN)).await;
    accounts::add_identity(&app, ada.who, apple_id(&SECRET_KEY, "001.b", "another"))
        .await
        .unwrap();
    let revoker = Recording::default();
    delete(&admin, &DELETE_ADA, &revoker).await.unwrap();
    assert_eq!(revoker.seen(), [TOKEN, "another"]);
    assert!(devices::session(&app, &ada.token).await.unwrap().is_none());
}

#[sqlx::test(migrations = false)]
async fn delete_fails_and_changes_nothing_when_apple_refuses(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, apple_id(&SECRET_KEY, SUB, TOKEN)).await;
    let before = accounts::apple_tokens_to_revoke(&admin, ada.who)
        .await
        .unwrap();
    let mut listener = Listener::connect(&admin).await.unwrap();

    let revoker = Recording::refusing();
    let error = delete(&admin, &DELETE_ADA, &revoker).await.unwrap_err();
    assert_eq!(revoker.seen(), [TOKEN]);
    assert_eq!(error.exit_code(), 1);
    assert_eq!(
        error.to_string(),
        "could not delete acme/ada: revoking an Apple refresh token failed: \
         the test revoker refuses"
    );
    assert_holds_no_secret(&format!("{error} {error:?}"));
    assert_untouched(&admin, &app, &ada, &mut listener).await;
    let after = accounts::apple_tokens_to_revoke(&admin, ada.who)
        .await
        .unwrap();
    assert!(after == before, "the stored tokens changed");
}

#[sqlx::test(migrations = false)]
async fn delete_revokes_nothing_when_a_token_does_not_open(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, apple_id(&[8; 32], SUB, TOKEN)).await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    let revoker = Recording::default();
    let error = delete(&admin, &DELETE_ADA, &revoker).await.unwrap_err();
    assert_eq!(
        error.to_string(),
        "could not delete acme/ada: a sealed Apple refresh token does not open"
    );
    assert!(revoker.seen().is_empty());
    assert_untouched(&admin, &app, &ada, &mut listener).await;
}

#[sqlx::test(migrations = false)]
async fn delete_refuses_an_account_in_a_shared_org(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada").await;
    let token = enroll(&admin, &app, &ada).await;
    let who = Principal {
        org_id: ada.org_id,
        user_id: ada.user_id,
    };
    accounts::add_identity(&app, who, apple_id(&SECRET_KEY, SUB, TOKEN))
        .await
        .unwrap();
    let mut listener = Listener::connect(&admin).await.unwrap();

    let revoker = Recording::default();
    let error = delete(&admin, &DELETE_ADA, &revoker).await.unwrap_err();
    assert_eq!(error.exit_code(), 1);
    assert_eq!(
        error.to_string(),
        "could not delete acme/ada: the account belongs to a shared org"
    );
    assert!(revoker.seen().is_empty());
    let ada = Personal { who, token };
    assert_untouched(&admin, &app, &ada, &mut listener).await;
}

#[sqlx::test(migrations = false)]
async fn delete_needs_the_username_repeated(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, a_passkey()).await;
    let mut listener = Listener::connect(&admin).await.unwrap();

    let error = Cli::try_parse_from(["b4hub", "accounts", "delete", "--org", "acme"])
        .unwrap_err()
        .to_string();
    assert!(error.contains("--confirm"), "{error}");
    for confirm in ["bob", "Ada", "acme/ada"] {
        let mut args = DELETE_ADA;
        args[6] = confirm;
        // Before Apple's settings are read, too.
        let error = run(&admin, &args).await.unwrap_err();
        assert_eq!(error.to_string(), "--confirm must repeat the username");
        assert_eq!(error.exit_code(), 2);
    }
    assert_untouched(&admin, &app, &ada, &mut listener).await;
}

#[sqlx::test(migrations = false)]
async fn delete_needs_an_operator(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, a_passkey()).await;
    let mut listener = Listener::connect(&admin).await.unwrap();
    // Before the confirmation is compared.
    for confirm in ["ada", "bob"] {
        let mut args = DELETE_ADA;
        args[6] = confirm;
        let error = run(&admin, &args[..7]).await.unwrap_err();
        assert!(matches!(error, CliError::OperatorRequired), "{error}");
    }
    assert_untouched(&admin, &app, &ada, &mut listener).await;
}

#[sqlx::test(migrations = false)]
async fn delete_of_an_unknown_user_is_the_usual_error(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, a_passkey()).await;
    let mut listener = Listener::connect(&admin).await.unwrap();
    for (org, user, expected) in [
        ("acme", "nope", "--user: no user nope in org acme"),
        ("nope", "ada", "--org: no org has the slug nope"),
    ] {
        let mut args = DELETE_ADA;
        (args[2], args[4], args[6]) = (org, user, user);
        let error = delete(&admin, &args, &Recording::default())
            .await
            .unwrap_err();
        assert_eq!(
            error.to_string(),
            format!("configuration error: {expected}")
        );
    }
    assert_untouched(&admin, &app, &ada, &mut listener).await;
}

#[sqlx::test(migrations = false)]
async fn the_record_holds_no_email(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    personal(&admin, &app, apple_id(&SECRET_KEY, SUB, TOKEN)).await;
    let report = delete(&admin, &DELETE_ADA, &Recording::default())
        .await
        .unwrap();
    assert_holds_no_secret(&format!("{} {}", report.text, report.json));
    let row: String = sqlx::query_scalar("SELECT to_jsonb(a)::text FROM operator_actions a")
        .fetch_one(&admin.pool)
        .await
        .unwrap();
    assert!(row.contains("accounts.delete"), "{row}");
    assert_holds_no_secret(&row);
}

#[sqlx::test(migrations = false)]
async fn a_deletion_that_cannot_be_recorded_stands_and_is_signalled(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, a_passkey()).await;
    let mut listener = Listener::connect(&admin).await.unwrap();
    // The serving role may delete but may not write the record.
    let error = delete(&app, &DELETE_ADA, &Recording::default())
        .await
        .unwrap_err();
    assert!(matches!(error, CliError::NotRecorded { .. }), "{error}");
    assert!(devices::session(&app, &ada.token).await.unwrap().is_none());
    assert_eq!(rechecked(&mut listener, &admin).await, [ada.who.user_id]);
}

#[sqlx::test(migrations = false)]
async fn without_apple_configured_delete_works_unless_a_token_is_held(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, apple_id(&SECRET_KEY, SUB, TOKEN)).await;
    let mut listener = Listener::connect(&admin).await.unwrap();
    let settings = [("B4HUB_SECRET_KEY", SECRET_KEY_BASE64)];
    let error = delete_with_settings(&pool, &settings).await.unwrap_err();
    assert_eq!(error.exit_code(), 1);
    assert!(
        error
            .to_string()
            .ends_with("Sign in with Apple is not configured on this hub"),
        "{error}"
    );
    assert_untouched(&admin, &app, &ada, &mut listener).await;

    sqlx::query("UPDATE user_identities SET apple_refresh_token_enc = NULL")
        .execute(&admin.pool)
        .await
        .unwrap();
    delete_with_settings(&pool, &settings).await.unwrap();
    assert!(devices::session(&app, &ada.token).await.unwrap().is_none());
    assert_eq!(records(&admin).await.len(), 1);
}

#[sqlx::test(migrations = false)]
async fn delete_with_bad_settings_changes_nothing(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = personal(&admin, &app, a_passkey()).await;
    let mut listener = Listener::connect(&admin).await.unwrap();
    let key = ("B4HUB_SECRET_KEY", SECRET_KEY_BASE64);
    for (settings, name) in [
        (vec![], "B4HUB_SECRET_KEY"),
        (vec![("B4HUB_SECRET_KEY", "short")], "B4HUB_SECRET_KEY"),
        (
            vec![key, ("B4HUB_APPLE_TEAM_ID", "ABCDE12345")],
            "B4HUB_APPLE_KEY_ID",
        ),
        (
            vec![
                key,
                ("B4HUB_APPLE_TEAM_ID", "ABCDE12345"),
                ("B4HUB_APPLE_KEY_ID", "KEY1234567"),
                ("B4HUB_APPLE_PRIVATE_KEY", "not a key"),
                ("B4HUB_APPLE_AUDIENCES", "run.b4.app"),
            ],
            "B4HUB_APPLE_PRIVATE_KEY",
        ),
    ] {
        let error = delete_with_settings(&pool, &settings).await.unwrap_err();
        assert_eq!(error.exit_code(), 2);
        match error {
            CliError::Config(error) => assert_eq!(error.name, name),
            other => panic!("expected a configuration error, got {other}"),
        }
    }
    assert_untouched(&admin, &app, &ada, &mut listener).await;
}
