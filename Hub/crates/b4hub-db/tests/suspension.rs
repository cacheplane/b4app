//! Suspending an account or its org, and what a suspended account's token then resolves to. Run
//! with `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub_core::protocol::ClientProtocol;
use b4hub_core::tokens::hash_token;
use b4hub_db::accounts::{self, Suspension};
use b4hub_db::devices::{self, AuthedDevice, Platform, Session, SessionKey};
use b4hub_db::relay::Admission;
use b4hub_db::{orgs, Db, Error};
use common::migrated;
use sqlx::types::Uuid;
use sqlx::PgPool;

/// Enrolls a Mac for `username` of the org `slug`; returns its token and the device.
async fn device(admin: &Db, app: &Db, slug: &str, username: &str) -> (String, AuthedDevice) {
    let seeded = orgs::seed(admin, slug, slug, username, username, "a@example.test")
        .await
        .unwrap();
    let code = devices::create_enrollment_code(
        admin,
        seeded.org_id,
        seeded.user_id,
        Duration::from_secs(600),
    )
    .await
    .unwrap();
    let enrolled = devices::redeem(app, &code, "Mac", "macos").await.unwrap();
    let device = AuthedDevice {
        org_id: enrolled.org_id,
        user_id: enrolled.user_id,
        device_id: enrolled.device_id,
        platform: Platform::Macos,
    };
    (enrolled.token, device)
}

async fn session(app: &Db, token: &str) -> Option<Session> {
    let found = devices::session(app, token).await.unwrap();
    let key = SessionKey::of(token);
    assert_eq!(devices::session_of(app, &key).await.unwrap(), found);
    // Whatever only asks "who is this" gets nobody for a suspended account.
    let active = match found {
        Some(Session::Active(device)) => Some(device),
        _ => None,
    };
    assert_eq!(devices::authenticate(app, token).await.unwrap(), active);
    found
}

async fn suspension(app: &Db, who: &AuthedDevice) -> Option<Suspension> {
    accounts::suspension(app, who.org_id, who.user_id)
        .await
        .unwrap()
}

#[sqlx::test(migrations = false)]
async fn a_suspended_user_has_no_active_session_but_keeps_its_token(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (token, ada) = device(&admin, &app, "acme", "ada").await;
    assert_eq!(session(&app, &token).await, Some(Session::Active(ada)));
    assert_eq!(suspension(&app, &ada).await, None);

    assert!(
        accounts::suspend_user(&app, ada.org_id, ada.user_id, "abuse")
            .await
            .unwrap()
    );
    assert_eq!(session(&app, &token).await, Some(Session::Suspended(ada)));
    let found = suspension(&app, &ada).await.unwrap();
    assert_eq!((found.reason.as_str(), found.by_org), ("abuse", false));
    assert!(
        found.at.contains('T') && found.at.ends_with('Z'),
        "{found:?}"
    );
    let kept: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM device_tokens WHERE token_hash = $1 AND revoked_at IS NULL",
    )
    .bind(&hash_token(&token)[..])
    .fetch_one(&admin.pool)
    .await
    .unwrap();
    assert_eq!(kept, 1);

    assert!(accounts::resume_user(&app, ada.org_id, ada.user_id)
        .await
        .unwrap());
    assert_eq!(session(&app, &token).await, Some(Session::Active(ada)));
    assert_eq!(suspension(&app, &ada).await, None);

    // Suspension never makes an unknown or ended session look like a suspended one.
    accounts::suspend_user(&app, ada.org_id, ada.user_id, "again")
        .await
        .unwrap();
    assert_eq!(session(&app, "unknown").await, None);
    devices::revoke_self(&app, ada.org_id, ada.device_id)
        .await
        .unwrap();
    assert_eq!(session(&app, &token).await, None);
}

#[sqlx::test(migrations = false)]
async fn a_suspended_org_suspends_every_user_in_it(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (ada_token, ada) = device(&admin, &app, "acme", "ada").await;
    let (bob_token, bob) = device(&admin, &app, "acme", "bob").await;
    assert_eq!(
        orgs::users_of(&app, ada.org_id).await.unwrap(),
        [(ada.user_id, "ada".into()), (bob.user_id, "bob".into())]
    );

    assert!(accounts::suspend_org(&app, ada.org_id, "unpaid")
        .await
        .unwrap());
    for (token, who) in [(&ada_token, ada), (&bob_token, bob)] {
        assert_eq!(session(&app, token).await, Some(Session::Suspended(who)));
        let found = suspension(&app, &who).await.unwrap();
        assert_eq!((found.reason.as_str(), found.by_org), ("unpaid", true));
    }

    // A user's own suspension is the one reported, though the org's still stands.
    accounts::suspend_user(&app, ada.org_id, ada.user_id, "abuse")
        .await
        .unwrap();
    let found = suspension(&app, &ada).await.unwrap();
    assert_eq!((found.reason.as_str(), found.by_org), ("abuse", false));
    assert!(accounts::org_suspended(&app, ada.org_id).await.unwrap());

    // Resuming the org leaves the user suspended on their own row suspended.
    assert!(accounts::resume_org(&app, ada.org_id).await.unwrap());
    assert!(!accounts::org_suspended(&app, ada.org_id).await.unwrap());
    assert_eq!(
        session(&app, &ada_token).await,
        Some(Session::Suspended(ada))
    );
    assert_eq!(session(&app, &bob_token).await, Some(Session::Active(bob)));
}

#[sqlx::test(migrations = false)]
async fn resuming_a_user_in_a_suspended_org_leaves_it_suspended(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (token, ada) = device(&admin, &app, "acme", "ada").await;
    accounts::suspend_user(&app, ada.org_id, ada.user_id, "abuse")
        .await
        .unwrap();
    accounts::suspend_org(&app, ada.org_id, "unpaid")
        .await
        .unwrap();

    assert!(accounts::resume_user(&app, ada.org_id, ada.user_id)
        .await
        .unwrap());
    assert_eq!(session(&app, &token).await, Some(Session::Suspended(ada)));
    let found = suspension(&app, &ada).await.unwrap();
    assert_eq!((found.reason.as_str(), found.by_org), ("unpaid", true));
}

#[sqlx::test(migrations = false)]
async fn suspending_twice_keeps_the_first_reason(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (_, ada) = device(&admin, &app, "acme", "ada").await;
    let (org, user) = (ada.org_id, ada.user_id);

    assert!(!accounts::resume_user(&app, org, user).await.unwrap());
    assert!(!accounts::resume_org(&app, org).await.unwrap());

    assert!(accounts::suspend_org(&app, org, "first").await.unwrap());
    let first = suspension(&app, &ada).await;
    assert!(!accounts::suspend_org(&app, org, "second").await.unwrap());
    assert_eq!(suspension(&app, &ada).await, first);
    assert!(accounts::resume_org(&app, org).await.unwrap());

    assert!(accounts::suspend_user(&app, org, user, "first")
        .await
        .unwrap());
    let first = suspension(&app, &ada).await;
    assert!(!accounts::suspend_user(&app, org, user, "second")
        .await
        .unwrap());
    assert_eq!(suspension(&app, &ada).await, first);
    assert_eq!(first.unwrap().reason, "first");

    // Nobody to suspend is nothing changed.
    let nobody = Uuid::from_u128(1);
    assert!(!accounts::suspend_user(&app, org, nobody, "x")
        .await
        .unwrap());
    assert!(!accounts::suspend_org(&app, nobody, "x").await.unwrap());
}

#[sqlx::test(migrations = false)]
async fn suspension_does_not_cross_orgs(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (_, ada) = device(&admin, &app, "acme", "ada").await;
    let (token, eve) = device(&admin, &app, "other", "eve").await;

    // Naming another org's user under this org changes nothing.
    assert!(!accounts::suspend_user(&app, ada.org_id, eve.user_id, "x")
        .await
        .unwrap());
    assert_eq!(
        accounts::suspension(&app, ada.org_id, eve.user_id)
            .await
            .unwrap(),
        None
    );
    accounts::suspend_org(&app, ada.org_id, "unpaid")
        .await
        .unwrap();
    assert_eq!(session(&app, &token).await, Some(Session::Active(eve)));
    assert_eq!(suspension(&app, &eve).await, None);
    assert_eq!(
        orgs::users_of(&app, eve.org_id).await.unwrap(),
        [(eve.user_id, "eve".into())]
    );
}

#[sqlx::test(migrations = false)]
async fn relay_admission_tells_suspended_from_ended(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (token, ada) = device(&admin, &app, "acme", "ada").await;
    let (key, client) = (SessionKey::of(&token), ClientProtocol::SUPPORTED);
    accounts::suspend_user(&app, ada.org_id, ada.user_id, "abuse")
        .await
        .unwrap();
    assert!(matches!(
        Admission::open(&app, &key, client).await,
        Err(Error::AccountSuspended)
    ));
    let unknown = SessionKey::of("unknown");
    assert!(Admission::open(&app, &unknown, client)
        .await
        .unwrap()
        .is_none());

    accounts::resume_user(&app, ada.org_id, ada.user_id)
        .await
        .unwrap();
    let admitted = Admission::open(&app, &key, client).await.unwrap().unwrap();
    assert_eq!(admitted.identity(), &ada);
    admitted.commit().await.unwrap();
}

/// As the superuser, whom row-level security does not stop, and as the serving role.
#[sqlx::test(migrations = false)]
async fn revoking_a_device_under_another_org_does_nothing(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (token, ada) = device(&admin, &app, "acme", "ada").await;
    let (_, eve) = device(&admin, &app, "other", "eve").await;
    for db in [&admin, &app] {
        devices::revoke_self(db, eve.org_id, ada.device_id)
            .await
            .unwrap();
        // The device is not revoked, and its token was not deleted either.
        assert_eq!(session(&app, &token).await, Some(Session::Active(ada)));
    }
    devices::revoke_self(&admin, ada.org_id, ada.device_id)
        .await
        .unwrap();
    assert_eq!(session(&app, &token).await, None);
}
