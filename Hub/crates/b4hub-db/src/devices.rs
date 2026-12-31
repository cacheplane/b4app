//! Enrollment codes, device tokens, and the device record: everything the hub does to turn an
//! operator's one-time code into a bearer credential and to check that credential afterwards.
//!
//! Only SHA-256 hashes of codes and tokens are stored. `device_tokens` and `enrollment_codes` are
//! looked up by those hashes before the org is known, so they have no row-level security; the
//! lookups here read the org from the matching row and then set the tenant context on the same
//! transaction before touching `devices` or `users`.

use std::fmt;
use std::time::Duration;

use b4hub_core::tokens::{hash_code, hash_token, new_code};
use sqlx::types::Uuid;
use sqlx::{Postgres, Transaction};

use crate::accounts::{self, DeviceSpec, Principal};
use crate::tenant::set_tenant;
use crate::{Db, Error, Result};

/// What kind of device enrolled, which decides what it may write: a `macos` device writes any
/// column, an `ios` or `cli` device only the phone-writable ones.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Platform {
    Macos,
    Ios,
    Cli,
}

impl Platform {
    pub fn parse(text: &str) -> Option<Platform> {
        match text {
            "macos" => Some(Platform::Macos),
            "ios" => Some(Platform::Ios),
            "cli" => Some(Platform::Cli),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Platform::Macos => "macos",
            Platform::Ios => "ios",
            Platform::Cli => "cli",
        }
    }
}

/// A device that proved its token: the principal of every protected request. It comes only from
/// the verified token row and the device row it points at.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AuthedDevice {
    pub org_id: Uuid,
    pub user_id: Uuid,
    pub device_id: Uuid,
    pub platform: Platform,
}

/// What a live token stands for. A token that is unknown or revoked, or whose device is, has no
/// session at all: the device must sign in again. A suspended account keeps its sessions, so its
/// devices have to be told apart from those and refused without being signed out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Session {
    Active(AuthedDevice),
    /// The device's user or its org is suspended: refuse it, but the token works again once the
    /// account is resumed.
    Suspended(AuthedDevice),
}

/// What redeeming a code yields. `token` is shown to the caller once and stored nowhere.
#[derive(Clone, PartialEq, Eq)]
pub struct Enrolled {
    pub org_id: Uuid,
    pub user_id: Uuid,
    pub device_id: Uuid,
    pub token: String,
    pub org_slug: String,
    pub org_name: String,
    pub username: String,
    pub display_name: String,
}

impl fmt::Debug for Enrolled {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Enrolled")
            .field("org_id", &self.org_id)
            .field("user_id", &self.user_id)
            .field("device_id", &self.device_id)
            .field("token", &"<redacted>")
            .field("org_slug", &self.org_slug)
            .field("username", &self.username)
            .finish_non_exhaustive()
    }
}

/// A device and the org and user it belongs to, as `GET /v1/me` reports them.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct DeviceInfo {
    pub device_id: Uuid,
    pub device_name: String,
    pub platform: String,
    /// RFC 3339 in UTC with microseconds, rendered by the database.
    pub created_at: String,
    pub org_slug: String,
    pub org_name: String,
    pub username: String,
    pub display_name: String,
    /// The full name the user gave at onboarding; `None` until then.
    pub full_name: Option<String>,
    pub onboarded: bool,
}

/// One of a user's devices as `GET /v1/devices` lists it. Timestamps are RFC 3339 in UTC with
/// microseconds, rendered by the database; `last_seen_at` is `None` for a device never seen and
/// `revoked_at` for one not revoked.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct DeviceSummary {
    pub revision: Uuid,
    pub id: Uuid,
    pub name: String,
    pub platform: String,
    pub last_seen_at: Option<String>,
    pub revoked_at: Option<String>,
}

/// Mints an enrollment code for `user_id` in `org_id` that stays redeemable for `ttl`, and
/// returns it. Only its hash is stored. `ttl` of zero yields a code that is already expired.
pub async fn create_enrollment_code(
    db: &Db,
    org_id: Uuid,
    user_id: Uuid,
    ttl: Duration,
) -> Result<String> {
    // 28^8 codes make a collision with a stored hash vanishingly rare, but a collision must
    // never overwrite or fail an unrelated code, so draw again.
    for _ in 0..5 {
        let code = new_code();
        let mut tx = db.untenanted_tx().await?;
        let inserted = sqlx::query(
            "INSERT INTO enrollment_codes (code_hash, org_id, user_id, expires_at) \
             VALUES ($1, $2, $3, now() + make_interval(secs => $4)) \
             ON CONFLICT (code_hash) DO NOTHING",
        )
        .bind(&hash_code(&code)[..])
        .bind(org_id)
        .bind(user_id)
        .bind(ttl.as_secs_f64())
        .execute(&mut *tx)
        .await?
        .rows_affected();
        tx.commit().await?;
        if inserted == 1 {
            return Ok(code);
        }
    }
    Err(Error::Entropy)
}

/// How long a pairing code stays redeemable.
pub const PAIRING_TTL: Duration = Duration::from_secs(300);

/// The most pairing codes one user may mint in an hour.
pub const PAIRING_MINTS_PER_HOUR: i64 = 10;

/// Mints a pairing code for `user_id`, on behalf of the Mac `device_id`: an enrollment code of the
/// same alphabet and hashing that stays redeemable for [`PAIRING_TTL`] and remembers which device
/// minted it. Returns the code, receipt ID and expiry (RFC 3339 in UTC with microseconds, rendered by the
/// database like the other timestamps). The user's tenth code within an hour is the last: the
/// next is [`Error::RateLimited`] and stores nothing.
pub async fn create_pairing_code(
    db: &Db,
    org_id: Uuid,
    user_id: Uuid,
    device_id: Uuid,
) -> Result<(String, String, Uuid)> {
    let mut tx = db.tenant_tx(org_id).await?;
    // Serialise one user's mints so two at once cannot both see room for the last slot.
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1::text, 0))")
        .bind(user_id.to_string())
        .execute(&mut *tx)
        .await?;
    // An already authenticated mint must serialize with withdrawal on device removal.
    let active: Option<Uuid> = sqlx::query_scalar(
        "SELECT id FROM devices WHERE id=$1 AND org_id=$2 AND user_id=$3 \
          AND platform='macos' AND revoked_at IS NULL FOR UPDATE",
    )
    .bind(device_id)
    .bind(org_id)
    .bind(user_id)
    .fetch_optional(&mut *tx)
    .await?;
    if active.is_none() {
        return Err(Error::InvalidCode);
    }
    let pairing_id = b4hub_core::ids::new_uuid();
    // The (limit)th most recent mint of the last hour: once it is an hour old there is room again.
    let blocking: Option<f64> = sqlx::query_scalar(
        "SELECT extract(epoch FROM minted_at + interval '1 hour' - clock_timestamp())::float8 \
         FROM pairing_mints \
         WHERE org_id = $1 AND user_id = $2 AND minted_at > clock_timestamp() - interval '1 hour' \
         ORDER BY minted_at DESC OFFSET $3 LIMIT 1",
    )
    .bind(org_id)
    .bind(user_id)
    .bind(PAIRING_MINTS_PER_HOUR - 1)
    .fetch_optional(&mut *tx)
    .await?;
    if let Some(seconds) = blocking {
        return Err(Error::RateLimited {
            retry_after: Duration::from_secs_f64(seconds.max(0.0)),
        });
    }

    for _ in 0..5 {
        let code = new_code();
        let expires_at: Option<String> = sqlx::query_scalar(
            "INSERT INTO enrollment_codes (code_hash, org_id, user_id, expires_at, created_by_device_id, pairing_id) \
             VALUES ($1, $2, $3, now() + make_interval(secs => $4), $5, $6) \
             ON CONFLICT (code_hash) DO NOTHING \
             RETURNING to_char(expires_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"')",
        )
        .bind(&hash_code(&code)[..])
        .bind(org_id)
        .bind(user_id)
        .bind(PAIRING_TTL.as_secs_f64())
        .bind(device_id)
        .bind(pairing_id)
        .fetch_optional(&mut *tx)
        .await?;
        if let Some(expires_at) = expires_at {
            sqlx::query("INSERT INTO pairing_mints (org_id, user_id) VALUES ($1, $2)")
                .bind(org_id)
                .bind(user_id)
                .execute(&mut *tx)
                .await?;
            tx.commit().await?;
            return Ok((code, expires_at, pairing_id));
        }
    }
    Err(Error::Entropy)
}

/// Redeems `code`: marks it used, creates the device, and issues its token, atomically. A code
/// that is unknown, expired, or already used is [`Error::InvalidCode`]; nothing is changed then.
/// `platform` must be one the `devices` table accepts.
pub async fn redeem(db: &Db, code: &str, name: &str, platform: &str) -> Result<Enrolled> {
    let platform = Platform::parse(platform)
        .ok_or_else(|| sqlx::Error::Decode("unknown device platform".into()))?;
    let device = DeviceSpec {
        name: name.to_string(),
        platform,
    };
    redeem_reusing(db, code, &device, &[], None).await
}

/// Redeems `code` for `device`, reusing a device the client already has: the first of
/// `candidates` that is an unrevoked device of the code's user on `device`'s platform is renamed
/// and its earlier tokens are deleted (the rule sign-in follows, [`accounts::issue_session`]),
/// otherwise a new device is made. Candidates are only ever matched against the code's own user.
///
/// With `merge_from`, the phone signed in to the phone-only account `from` is paired: in the same
/// transaction the code is claimed, `from` is merged into the code's account
/// ([`accounts::merge_phone_only`]: its identities move, its devices, tokens, user, and org are
/// deleted), and the device is enrolled. Any failure rolls all of it back:
/// [`Error::InvalidCode`] for the code, [`Error::MergeRefused`] for an account that cannot be
/// merged (one that has had a Mac, a shared org's member, or the code's own account).
pub async fn redeem_reusing(
    db: &Db,
    code: &str,
    device: &DeviceSpec,
    candidates: &[Uuid],
    merge_from: Option<Principal>,
) -> Result<Enrolled> {
    let mut tx = db.untenanted_tx().await?;
    let enrolled = redeem_in(&mut tx, code, device, candidates, merge_from).await?;
    tx.commit().await?;
    Ok(enrolled)
}

async fn redeem_in(
    tx: &mut Transaction<'_, Postgres>,
    code: &str,
    device: &DeviceSpec,
    candidates: &[Uuid],
    merge_from: Option<Principal>,
) -> Result<Enrolled> {
    // A single conditional UPDATE is the whole single-use guarantee: of two concurrent
    // redemptions the second waits on the row lock, then finds `used_at` set and matches nothing.
    // A pairing code (one a Mac minted, `created_by_device_id` set) pairs a phone and nothing else:
    // redeemed as any other platform it matches nothing and stays usable, so its holder cannot
    // take over the Mac's own device through `candidateDeviceIds`.
    let claimed: Option<(Uuid, Uuid)> = sqlx::query_as(
        "UPDATE enrollment_codes SET used_at = now() \
         WHERE code_hash = $1 AND used_at IS NULL AND expires_at > now() \
           AND (created_by_device_id IS NULL OR $2 = 'ios') \
         RETURNING org_id, user_id",
    )
    .bind(&hash_code(code)[..])
    .bind(device.platform.as_str())
    .fetch_optional(&mut **tx)
    .await?;
    let Some((org_id, user_id)) = claimed else {
        return Err(Error::InvalidCode);
    };
    let principal = Principal { org_id, user_id };
    if let Some(from) = merge_from {
        accounts::merge_in(tx, from, principal).await?;
    }

    set_tenant(tx, org_id).await?;
    let session = accounts::create_session(tx, principal, device, candidates).await?;
    sqlx::query(
        "UPDATE enrollment_codes SET redeemed_device_id=$2 \
         WHERE code_hash=$1 AND pairing_id IS NOT NULL",
    )
    .bind(&hash_code(code)[..])
    .bind(session.device_id)
    .execute(&mut **tx)
    .await?;
    let info = describe(tx, session.device_id)
        .await?
        .ok_or(Error::InvalidCode)?;

    Ok(Enrolled {
        org_id,
        user_id,
        device_id: session.device_id,
        token: session.token,
        org_slug: info.org_slug,
        org_name: info.org_name,
        username: info.username,
        display_name: info.display_name,
    })
}

/// Takes `code` as a step-up's proof (D-151) for `principal`, who is already signed in: marks it
/// used, once, when it is unused, unexpired, issued for `principal`'s own org and user, and an
/// operator's (minted by `b4hub enroll`, so `created_by_device_id` is unset); whether it was. The
/// code is compared as [`redeem`] compares it (its hash, ignoring case).
///
/// A pairing code never counts: a Mac's token mints one (`POST /v1/pairing-codes`), so a stolen
/// token could otherwise step itself up. An unknown, expired, used, pairing, or another user's code
/// is `false`, indistinguishably, and changes nothing (another user's code stays redeemable). One
/// conditional `UPDATE` is the whole single-use guarantee, as in [`redeem`].
pub async fn take_operator_code(db: &Db, code: &str, principal: Principal) -> Result<bool> {
    let taken = sqlx::query(
        "UPDATE enrollment_codes SET used_at = now() \
         WHERE code_hash = $1 AND org_id = $2 AND user_id = $3 \
           AND used_at IS NULL AND expires_at > now() AND created_by_device_id IS NULL",
    )
    .bind(&hash_code(code)[..])
    .bind(principal.org_id)
    .bind(principal.user_id)
    .execute(&db.pool)
    .await?
    .rows_affected();
    Ok(taken == 1)
}

/// Whose `code` is, without spending it (D-170): the org and user of a code an iPhone could redeem
/// now ([`redeem`]'s rule for `ios`: unused and unexpired, a pairing code or an operator's), compared
/// as [`redeem`] compares it. `None` for an unknown, expired, or used code, indistinguishably. A
/// plain `SELECT`: the code stays exactly as redeemable as it was.
pub async fn code_owner(db: &Db, code: &str) -> Result<Option<Principal>> {
    let owner: Option<(Uuid, Uuid)> = sqlx::query_as(
        "SELECT org_id, user_id FROM enrollment_codes \
         WHERE code_hash = $1 AND used_at IS NULL AND expires_at > now()",
    )
    .bind(&hash_code(code)[..])
    .fetch_optional(&db.pool)
    .await?;
    Ok(owner.map(|(org_id, user_id)| Principal { org_id, user_id }))
}

/// Only the issuer sees a receipt. An unused receipt has no phone name.
pub async fn pairing_status(
    db: &Db,
    issuer: &AuthedDevice,
    pairing_id: Uuid,
) -> Result<Option<Option<String>>> {
    let mut tx = db.tenant_tx(issuer.org_id).await?;
    let receipt = sqlx::query_scalar::<_, Option<String>>(
        "SELECT d.name FROM enrollment_codes c LEFT JOIN devices d \
         ON d.id=c.redeemed_device_id AND d.org_id=c.org_id AND d.user_id=c.user_id \
         AND d.platform='ios' AND d.revoked_at IS NULL \
         WHERE c.pairing_id=$1 AND c.created_by_device_id=$2 AND c.org_id=$3 AND c.user_id=$4",
    )
    .bind(pairing_id)
    .bind(issuer.device_id)
    .bind(issuer.org_id)
    .bind(issuer.user_id)
    .fetch_optional(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(receipt)
}

/// A session as the hub stores it: the SHA-256 of the token that opened it. A link keeps this, not
/// the token, to look its session up again ([`authenticate_session`]).
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct SessionKey([u8; 32]);

impl SessionKey {
    pub fn of(token: &str) -> SessionKey {
        SessionKey(hash_token(token))
    }
}

impl std::fmt::Debug for SessionKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SessionKey(..)")
    }
}

/// Resolves a presented token to its session. `None` when the token is unknown, or when the token
/// or its device has been revoked; the caller cannot tell those apart. Whatever answers a device
/// uses this rather than [`authenticate`], so that a suspended one is not told its token is dead.
pub async fn session(db: &Db, token: &str) -> Result<Option<Session>> {
    session_of(db, &SessionKey::of(token)).await
}

/// [`session`] for a token already hashed: what it resolves to now.
pub async fn session_of(db: &Db, session: &SessionKey) -> Result<Option<Session>> {
    let mut tx = db.untenanted_tx().await?;
    let found = session_in(&mut tx, session).await?;
    tx.commit().await?;
    Ok(found)
}

/// The device a presented token may act as: that of its [`session`], or `None` when there is none
/// or the account is suspended.
pub async fn authenticate(db: &Db, token: &str) -> Result<Option<AuthedDevice>> {
    authenticate_session(db, &SessionKey::of(token)).await
}

/// [`authenticate`] for a session already hashed: what it resolves to now, or `None` once its
/// token is deleted (log-out, account deletion), its device revoked, or its account suspended.
pub async fn authenticate_session(db: &Db, session: &SessionKey) -> Result<Option<AuthedDevice>> {
    let mut tx = db.untenanted_tx().await?;
    let device = authenticate_session_in(&mut tx, session).await?;
    tx.commit().await?;
    Ok(device)
}

/// [`authenticate_session`] in the caller's transaction.
pub(crate) async fn authenticate_session_in(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    session: &SessionKey,
) -> Result<Option<AuthedDevice>> {
    Ok(match session_in(tx, session).await? {
        Some(Session::Active(device)) => Some(device),
        Some(Session::Suspended(_)) | None => None,
    })
}

/// Same native lookup, borrowed by floor-aware relay admission without another pool lease.
/// The floor barrier must already precede this helper's first SELECT.
pub(crate) async fn session_in(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    session: &SessionKey,
) -> Result<Option<Session>> {
    let found: Option<(Uuid, Uuid)> = sqlx::query_as(
        "SELECT org_id, device_id FROM device_tokens WHERE token_hash = $1 AND revoked_at IS NULL",
    )
    .bind(&session.0[..])
    .fetch_optional(&mut **tx)
    .await?;
    let Some((org_id, device_id)) = found else {
        return Ok(None);
    };

    set_tenant(tx, org_id).await?;
    let device: Option<(Uuid, String, bool)> = sqlx::query_as(
        "SELECT d.user_id, d.platform, \
                u.suspended_at IS NOT NULL OR o.suspended_at IS NOT NULL \
         FROM devices d JOIN users u ON u.id = d.user_id JOIN orgs o ON o.id = d.org_id \
         WHERE d.id = $1 AND d.revoked_at IS NULL",
    )
    .bind(device_id)
    .fetch_optional(&mut **tx)
    .await?;
    let Some((user_id, platform, suspended)) = device else {
        return Ok(None);
    };
    // The `devices` table only holds the three platforms.
    let platform = Platform::parse(&platform)
        .ok_or_else(|| sqlx::Error::Decode("unknown device platform".into()))?;
    let device = AuthedDevice {
        org_id,
        user_id,
        device_id,
        platform,
    };
    Ok(Some(if suspended {
        Session::Suspended(device)
    } else {
        Session::Active(device)
    }))
}

/// The device record behind `GET /v1/me`; `None` if the device is gone or revoked.
pub async fn me(db: &Db, org_id: Uuid, device_id: Uuid) -> Result<Option<DeviceInfo>> {
    let mut tx = db.tenant_tx(org_id).await?;
    let info = describe(&mut tx, device_id).await?;
    tx.commit().await?;
    Ok(info)
}

/// The user's devices, revoked ones included, oldest first.
pub async fn list(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Vec<DeviceSummary>> {
    const RFC3339: &str = "'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"'";
    let mut tx = db.tenant_tx(org_id).await?;
    let devices = sqlx::query_as(&format!(
        "SELECT id, name, platform, revision, \
                to_char(last_seen_at AT TIME ZONE 'UTC', {RFC3339}) AS last_seen_at, \
                to_char(revoked_at AT TIME ZONE 'UTC', {RFC3339}) AS revoked_at \
         FROM devices WHERE org_id = $1 AND user_id = $2 \
         ORDER BY created_at, id"
    ))
    .bind(org_id)
    .bind(user_id)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(devices)
}

/// Whose the org's device `device_id` is, its name, and whether it is revoked; `None` when the org
/// has no such device.
pub async fn owner_of(
    db: &Db,
    org_id: Uuid,
    device_id: Uuid,
) -> Result<Option<(Uuid, String, bool)>> {
    let mut tx = db.tenant_tx(org_id).await?;
    let found = sqlx::query_as(
        "SELECT user_id, name, revoked_at IS NOT NULL FROM devices WHERE org_id = $1 AND id = $2",
    )
    .bind(org_id)
    .bind(device_id)
    .fetch_optional(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(found)
}

/// Revokes the device: deletes its token rows, sets `devices.revoked_at`, and withdraws the pairing
/// codes it minted that are still unused. Uploaded history is kept. Idempotent.
pub async fn revoke_self(db: &Db, org_id: Uuid, device_id: Uuid) -> Result<()> {
    let mut tx = db.tenant_tx(org_id).await?;
    sqlx::query("UPDATE devices SET revoked_at = now() WHERE id = $1 AND revoked_at IS NULL")
        .bind(device_id)
        .execute(&mut *tx)
        .await?;
    withdraw(&mut tx, device_id).await?;
    tx.commit().await?;
    Ok(())
}

/// Lock both registrations in ID order so two devices retiring each other cannot deadlock.
/// Recheck the calling session after step-up. A stale target and a foreign ID look identical.
pub async fn revoke_other(
    db: &Db,
    caller: AuthedDevice,
    key: SessionKey,
    target: Uuid,
    revision: Uuid,
) -> Result<Option<Platform>> {
    if target == caller.device_id {
        return Ok(None);
    }
    let mut tx = db.tenant_tx(caller.org_id).await?;
    let locked = sqlx::query_scalar::<_, Uuid>(
        "SELECT id FROM devices WHERE org_id=$1 AND user_id=$2 AND revoked_at IS NULL \
         AND (id=$3 OR (id=$4 AND revision=$5)) ORDER BY id FOR UPDATE",
    )
    .bind(caller.org_id)
    .bind(caller.user_id)
    .bind(caller.device_id)
    .bind(target)
    .bind(revision)
    .fetch_all(&mut *tx)
    .await?;
    if locked.len() != 2 {
        return Ok(None);
    }
    let active = sqlx::query_scalar::<_, Uuid>(
        "SELECT device_id FROM device_tokens WHERE token_hash=$1 AND device_id=$2 \
         AND revoked_at IS NULL FOR SHARE",
    )
    .bind(&key.0[..])
    .bind(caller.device_id)
    .fetch_optional(&mut *tx)
    .await?;
    if active.is_none() {
        return Ok(None);
    }
    let platform: String =
        sqlx::query_scalar("UPDATE devices SET revoked_at=now() WHERE id=$1 RETURNING platform")
            .bind(target)
            .fetch_one(&mut *tx)
            .await?;
    withdraw(&mut tx, target).await?;
    tx.commit().await?;
    Ok(Platform::parse(&platform))
}

async fn withdraw(tx: &mut Transaction<'_, Postgres>, device_id: Uuid) -> Result<()> {
    sqlx::query("DELETE FROM push_tokens WHERE device_id=$1")
        .bind(device_id)
        .execute(&mut **tx)
        .await?;
    sqlx::query("DELETE FROM step_up_grants WHERE device_id=$1")
        .bind(device_id)
        .execute(&mut **tx)
        .await?;
    sqlx::query("DELETE FROM device_tokens WHERE device_id = $1")
        .bind(device_id)
        .execute(&mut **tx)
        .await?;
    // A pairing code this Mac minted and nobody redeemed yet is withdrawn with it.
    sqlx::query(
        "UPDATE enrollment_codes SET used_at = now() \
         WHERE created_by_device_id = $1 AND used_at IS NULL",
    )
    .bind(device_id)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

/// Ends the session `token` is: deletes that one token row and nothing else, so the device stays
/// enrolled and unrevoked and a later sign-in can reuse it. Idempotent.
pub async fn end_session(db: &Db, token: &str) -> Result<()> {
    sqlx::query("DELETE FROM device_tokens WHERE token_hash = $1")
        .bind(&hash_token(token)[..])
        .execute(&db.pool)
        .await?;
    Ok(())
}

/// Ends every session of the user, as [`end_session`] ends one, and returns how many there were.
/// The devices stay enrolled and unrevoked.
pub async fn end_all_sessions(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<u64> {
    // `device_tokens` has no row-level security, but `devices`, which says whose they are, does.
    let mut tx = db.tenant_tx(org_id).await?;
    let ended = sqlx::query(
        "DELETE FROM device_tokens WHERE org_id = $1 AND device_id IN \
             (SELECT id FROM devices WHERE org_id = $1 AND user_id = $2)",
    )
    .bind(org_id)
    .bind(user_id)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    tx.commit().await?;
    Ok(ended)
}

/// Records that the device was just seen. Callers throttle this (the service writes it at most
/// once a minute per device); this function always writes.
pub async fn touch_last_seen(db: &Db, org_id: Uuid, device_id: Uuid) -> Result<()> {
    let mut tx = db.tenant_tx(org_id).await?;
    sqlx::query("UPDATE devices SET last_seen_at = now() WHERE id = $1")
        .bind(device_id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(())
}

/// Reads an unrevoked device with its org and user. The transaction must carry the tenant
/// context.
async fn describe(
    tx: &mut Transaction<'_, Postgres>,
    device_id: Uuid,
) -> Result<Option<DeviceInfo>> {
    let info = sqlx::query_as(
        "SELECT d.id AS device_id, d.name AS device_name, d.platform, \
                to_char(d.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') \
                    AS created_at, \
                o.slug AS org_slug, o.name AS org_name, u.username, u.display_name, \
                u.full_name, u.onboarded_at IS NOT NULL AS onboarded \
         FROM devices d \
         JOIN users u ON u.id = d.user_id \
         JOIN orgs o ON o.id = d.org_id \
         WHERE d.id = $1 AND d.revoked_at IS NULL",
    )
    .bind(device_id)
    .fetch_optional(&mut **tx)
    .await?;
    Ok(info)
}
