//! Listing and finding accounts across orgs, against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.
//!
//! The reads run as `b4hub_app`: like a hosted hub's owner, and unlike the superuser that owns the
//! test tables, it is subject to row-level security.

mod common;

use std::time::Duration;

use b4hub_core::ids::new_uuid;
use b4hub_db::accounts::{self, Identity, Principal};
use b4hub_db::directory::{self, Account};
use b4hub_db::orgs::{self, SeedOutcome};
use b4hub_db::{devices, Db};
use common::migrated;
use sqlx::types::Uuid;
use sqlx::PgPool;

async fn seeded(admin: &Db, org: &str, username: &str, name: &str, email: &str) -> SeedOutcome {
    orgs::seed(admin, org, &format!("{org} Inc"), username, name, email)
        .await
        .unwrap()
}

/// Seeds a user nothing but the username tells apart from the others.
async fn plain(admin: &Db, org: &str, username: &str) -> SeedOutcome {
    seeded(admin, org, username, "Someone", "someone@example.com").await
}

async fn enroll(admin: &Db, app: &Db, who: &SeedOutcome, name: &str) -> Uuid {
    let ttl = Duration::from_secs(600);
    let code = devices::create_enrollment_code(admin, who.org_id, who.user_id, ttl)
        .await
        .unwrap();
    devices::redeem(app, &code, name, "macos")
        .await
        .unwrap()
        .device_id
}

/// Makes the account `days` days old.
async fn age(admin: &Db, who: &SeedOutcome, days: i32) {
    sqlx::query("UPDATE users SET created_at = now() - make_interval(days => $2) WHERE id = $1")
        .bind(who.user_id)
        .bind(days)
        .execute(&admin.pool)
        .await
        .unwrap();
}

fn usernames(accounts: &[Account]) -> Vec<&str> {
    accounts.iter().map(|a| a.username.as_str()).collect()
}

/// Each account `text` finds, as its username and what matched.
async fn find(db: &Db, text: &str) -> Vec<(String, String)> {
    let found = directory::find(db, text, 50).await.unwrap();
    found
        .into_iter()
        .map(|a| (a.username, a.matched.expect("a find says what matched")))
        .collect()
}

fn hit(username: &str, matched: &str) -> Vec<(String, String)> {
    vec![(username.into(), matched.into())]
}

#[sqlx::test(migrations = false)]
async fn find_matches_email_username_and_display_name_case_insensitively(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = seeded(&admin, "acme", "ada", "Countess Lovelace", "Al@Example.com").await;
    seeded(&admin, "acme", "bob", "Robert", "bob@other.test").await;

    assert_eq!(find(&app, "al@EXAMPLE").await, hit("ada", "email"));
    assert_eq!(find(&app, "ADA").await, hit("ada", "username"));
    assert_eq!(find(&app, "lovelace").await, hit("ada", "display name"));
    assert_eq!(find(&app, "nobody").await, []);

    let found = directory::find(&app, "al@", 50).await.unwrap().remove(0);
    assert_eq!((found.org_id, found.user_id), (ada.org_id, ada.user_id));
    assert_eq!(
        (&*found.org_slug, &*found.org_name, &*found.display_name),
        ("acme", "acme Inc", "Countess Lovelace")
    );
    assert_eq!(found.email, "Al@Example.com");
    assert!(found.created_at.contains('T') && found.created_at.ends_with('Z'));
}

#[sqlx::test(migrations = false)]
async fn find_matches_an_apple_email_and_a_device_name(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = plain(&admin, "acme", "ada").await;
    let bob = plain(&admin, "acme", "bob").await;
    let apple = Identity::Apple {
        id: new_uuid(),
        sub: "secret-sub".into(),
        email: Some("xyz@privaterelay.appleid.com".into()),
        refresh_enc: None,
    };
    let principal = Principal {
        org_id: ada.org_id,
        user_id: ada.user_id,
    };
    accounts::add_identity(&app, principal, apple)
        .await
        .unwrap();
    // Two that match are still one account.
    enroll(&admin, &app, &bob, "Bob's Studio").await;
    enroll(&admin, &app, &bob, "Studio 2").await;

    assert_eq!(find(&app, "XYZ@private").await, hit("ada", "apple email"));
    assert_eq!(find(&app, "studio").await, hit("bob", "device name"));
    assert_eq!(find(&app, "secret-sub").await, []);

    // An account made by signing in has no email of its own.
    let own = Identity::Apple {
        id: new_uuid(),
        sub: "other-sub".into(),
        email: Some("relay2@privaterelay.appleid.com".into()),
        refresh_enc: None,
    };
    accounts::create_personal_with(&app, own, "Grace", None)
        .await
        .unwrap();
    let found = directory::find(&app, "relay2", 50).await.unwrap();
    assert_eq!(found.len(), 1);
    assert_eq!((&*found[0].display_name, &*found[0].email), ("Grace", ""));
    assert_eq!(
        found[0].apple_email.as_deref(),
        Some("relay2@privaterelay.appleid.com")
    );
}

#[sqlx::test(migrations = false)]
async fn the_apple_email_is_the_oldest_one_and_apart_from_the_users_own(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = plain(&admin, "acme", "ada").await;
    plain(&admin, "acme", "bob").await;
    let principal = Principal {
        org_id: ada.org_id,
        user_id: ada.user_id,
    };
    // A merge can leave an account with several Apple IDs, and Apple may give no email.
    for (sub, email, days) in [
        ("newer", Some("newer@example.com"), 1),
        ("older", Some("older@example.com"), 2),
        ("oldest", None, 3),
    ] {
        let identity = Identity::Apple {
            id: new_uuid(),
            sub: sub.into(),
            email: email.map(str::to_string),
            refresh_enc: None,
        };
        let id = accounts::add_identity(&app, principal, identity)
            .await
            .unwrap();
        sqlx::query(
            "UPDATE user_identities SET created_at = now() - make_interval(days => $2) \
             WHERE id = $1",
        )
        .bind(id)
        .bind(days)
        .execute(&admin.pool)
        .await
        .unwrap();
    }

    let mut listed = directory::list(&app, None, 10).await.unwrap();
    listed.sort_by(|a, b| a.username.cmp(&b.username));
    let emails: Vec<_> = listed
        .iter()
        .map(|a| (a.email.as_str(), a.apple_email.as_deref()))
        .collect();
    assert_eq!(
        emails,
        [
            ("someone@example.com", Some("older@example.com")),
            ("someone@example.com", None)
        ]
    );
}

#[sqlx::test(migrations = false)]
async fn find_matches_ids_exactly(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = plain(&admin, "acme", "ada").await;
    let bob = plain(&admin, "other", "bob").await;
    let mac = enroll(&admin, &app, &bob, "Mac").await;

    assert_eq!(
        find(&app, &ada.user_id.to_string()).await,
        hit("ada", "user id")
    );
    assert_eq!(
        find(&app, &ada.org_id.to_string().to_uppercase()).await,
        hit("ada", "org id")
    );
    assert_eq!(find(&app, &mac.to_string()).await, hit("bob", "device id"));
    assert_eq!(find(&app, &new_uuid().to_string()).await, []);
    // Part of an id is not an id.
    assert_eq!(find(&app, &ada.user_id.to_string()[..20]).await, []);
}

#[sqlx::test(migrations = false)]
async fn find_treats_wildcards_literally(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    seeded(&admin, "acme", "percent", "Someone", "a%b@example.com").await;
    seeded(&admin, "acme", "underscore", "Someone", "c_d@example.com").await;
    seeded(&admin, "acme", "backslash", "Someone", r"e\f@example.com").await;

    assert_eq!(find(&app, "%b").await, hit("percent", "email"));
    assert_eq!(find(&app, "a_b").await, []);
    assert_eq!(find(&app, "_").await, hit("underscore", "email"));
    assert_eq!(find(&app, r"\").await, hit("backslash", "email"));
    assert_eq!(find(&app, r"\%").await, []);
}

#[sqlx::test(migrations = false)]
async fn find_spans_orgs_and_reports_what_matched(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let by_email = seeded(&admin, "one", "ada", "Someone", "needle@example.com").await;
    let by_username = plain(&admin, "two", "needle").await;
    let by_slug = plain(&admin, "needle-org", "carol").await;
    let by_device = plain(&admin, "three", "dan").await;
    enroll(&admin, &app, &by_device, "Needle").await;
    plain(&admin, "four", "erin").await;
    for (days, who) in [&by_email, &by_username, &by_slug, &by_device]
        .iter()
        .enumerate()
    {
        age(&admin, who, i32::try_from(days).unwrap()).await;
    }

    let expected = [
        ("ada", "email"),
        ("needle", "username"),
        ("carol", "org slug"),
        ("dan", "device name"),
    ]
    .map(|(username, matched)| (username.to_string(), matched.to_string()));
    assert_eq!(find(&app, "needle").await, expected);
    assert_eq!(find(&app, "three Inc").await, hit("dan", "org name"));

    let first = directory::find(&app, "needle", 2).await.unwrap();
    assert_eq!(usernames(&first), ["ada", "needle"]);
}

#[sqlx::test(migrations = false)]
async fn list_is_newest_first_and_honours_org_and_limit(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let oldest = plain(&admin, "one", "oldest").await;
    let middle = plain(&admin, "two", "middle").await;
    let newest = plain(&admin, "one", "newest").await;
    for (who, days) in [(&oldest, 3), (&middle, 2), (&newest, 1)] {
        age(&admin, who, days).await;
    }

    let all = directory::list(&app, None, 10).await.unwrap();
    assert_eq!(usernames(&all), ["newest", "middle", "oldest"]);
    assert!(all.iter().all(|a| a.matched.is_none()));
    let two = directory::list(&app, None, 2).await.unwrap();
    assert_eq!(usernames(&two), ["newest", "middle"]);
    let one = directory::list(&app, Some(oldest.org_id), 10)
        .await
        .unwrap();
    assert_eq!(usernames(&one), ["newest", "oldest"]);
    let none = directory::list(&app, Some(new_uuid()), 10).await.unwrap();
    assert_eq!(none, []);

    // One account is read from its own org only.
    let read = directory::account(&app, middle.org_id, middle.user_id)
        .await
        .unwrap();
    assert_eq!(read.as_ref(), Some(&all[1]));
    let elsewhere = directory::account(&admin, oldest.org_id, middle.user_id)
        .await
        .unwrap();
    assert_eq!(elsewhere, None);
}

#[sqlx::test(migrations = false)]
async fn a_suspended_account_is_flagged(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = plain(&admin, "one", "ada").await;
    plain(&admin, "one", "bob").await;
    let carol = plain(&admin, "two", "carol").await;
    accounts::suspend_user(&app, ada.org_id, ada.user_id, "abuse")
        .await
        .unwrap();
    accounts::suspend_org(&app, carol.org_id, "unpaid")
        .await
        .unwrap();

    let listed = directory::list(&app, None, 10).await.unwrap();
    let found = directory::find(&app, "someone@", 10).await.unwrap();
    for accounts in [listed, found] {
        let mut flags: Vec<(&str, bool)> = accounts
            .iter()
            .map(|a| (a.username.as_str(), a.suspended))
            .collect();
        flags.sort_unstable();
        assert_eq!(flags, [("ada", true), ("bob", false), ("carol", true)]);
    }
}
