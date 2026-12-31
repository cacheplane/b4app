//! PostgreSQL access for the hub: the pool, migrations, and the queries behind the CLI commands.

use std::str::FromStr;
use std::time::Duration;

use sqlx::postgres::{PgConnectOptions, PgPoolOptions};
use sqlx::{ConnectOptions, PgPool};

pub mod accounts;
pub mod ceremonies;
pub mod changes;
pub mod devices;
pub mod directory;
pub mod entitlements;
pub mod instances;
pub mod migrate;
pub mod operator;
pub mod orgs;
pub mod prune;
pub mod push;
pub mod relay;
pub mod settings;
pub mod signals;
pub mod snapshot;
mod tenant;
pub mod usage;
pub mod window;

/// Everything that can go wrong in this crate. Messages never include a connection URL.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("the client protocol is below the required minimum {minimum}")]
    ClientTooOld { minimum: u32 },
    #[error("the stored client protocol floor is missing, malformed, or unsupported")]
    InvalidProtocolFloor,
    #[error("the client protocol floor cannot decrease")]
    ProtocolFloorDecrease,
    #[error("the requested client protocol is unsupported")]
    UnsupportedProtocolFloor,
    #[error("all registered Hub instances must drain before raising the protocol floor")]
    ProtocolInstancesPresent,
    #[error("protocol 2 writes have not been activated")]
    ProtocolNotActivated,
    #[error("private protocol data cannot enter the sync feed")]
    PrivateProtocolData,
    #[error("database error: {0}")]
    Sqlx(#[from] sqlx::Error),
    #[error("migration error: {0}")]
    Migrate(#[from] sqlx::migrate::MigrateError),
    #[error("DATABASE_URL {0}")]
    InvalidUrl(&'static str),
    #[error("the operating system has no source of randomness")]
    Entropy,
    #[error("the enrollment code is invalid, expired, or already used")]
    InvalidCode,
    /// A pull cursor older than the retained feed; the reader restores from the snapshot.
    #[error("the cursor is older than the retained changes")]
    ResyncRequired,
    /// A user already minted the most pairing codes an hour allows; `retry_after` is how long
    /// until the oldest of them is an hour old.
    #[error("too many pairing codes minted; try again in {} ms", .retry_after.as_millis())]
    RateLimited { retry_after: std::time::Duration },
    #[error("the b4hub_app role has SUPERUSER or BYPASSRLS; refusing to continue")]
    PrivilegedRole,
    /// A ceremony or handoff that is unknown, expired, already used, of another kind, or (for a
    /// handoff) presented with the wrong verifier; the cases are indistinguishable.
    #[error("the sign-in expired or was already used")]
    CeremonyExpired,
    /// Removing the identity would leave the user unable to sign in.
    #[error("the last identity of an account cannot be removed")]
    LastIdentity,
    /// The account to merge away has (or had) a Mac, is not a personal account, or is the
    /// account it would merge into; the reason, when it is one of those (`None` when its user row
    /// is gone).
    #[error("this account cannot be merged into another")]
    MergeRefused(Option<MergeRefusal>),
    /// The Apple ID or passkey already belongs to an account (its `apple_sub` or `credential_id`
    /// is taken), so nothing was created or added.
    #[error("that sign-in method already belongs to an account")]
    IdentityTaken,
    /// The account already has an Apple ID; one is all an account may link.
    #[error("the account already has an Apple ID")]
    AppleLinked,
    /// Deleting a user is only implemented for the owner of a personal org.
    #[error("the account belongs to a shared org")]
    SharedOrg,
    /// An entitlement key this build does not define.
    #[error("unknown entitlement {0}")]
    UnknownEntitlement(String),
    /// A Mac's push while its account stores at least as much as `storage.retainedBytes` allows;
    /// nothing of the push was recorded.
    #[error("the account stores {stored_bytes} bytes, at or over its ceiling of {ceiling}")]
    StorageCeiling { stored_bytes: i64, ceiling: u64 },
    /// The user has no thread of that id, or it is deleted.
    #[error("no such thread")]
    ThreadNotFound,
    /// The thread's transcript is outside the account's window (`thread_window`).
    #[error("the thread's transcript is withheld")]
    TranscriptWithheld,
    /// The session is live, but its user or org is suspended.
    #[error("this account is suspended")]
    AccountSuspended,
}

/// Why [`Error::MergeRefused`] refused, as `merge_refused`'s `details.reason` names it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MergeRefusal {
    /// The code's org is the caller's own: the phone is already in it (another user of the same
    /// org counts too).
    SameAccount,
    /// The caller's account has, or ever had, a `macos` device.
    HasMac,
    /// The caller is not the owner of a personal org (a member of a shared one).
    SharedOrg,
}

impl MergeRefusal {
    /// The wire value: `same_account`, `has_mac`, or `shared_org`.
    pub fn as_str(self) -> &'static str {
        match self {
            MergeRefusal::SameAccount => "same_account",
            MergeRefusal::HasMac => "has_mac",
            MergeRefusal::SharedOrg => "shared_org",
        }
    }
}

pub type Result<T> = std::result::Result<T, Error>;

/// A connection pool. The service holds one connected as `b4hub_app`; operator commands hold one
/// connected as the owner.
#[derive(Clone, Debug)]
pub struct Db {
    pub pool: PgPool,
}

impl Db {
    /// Connects to `url`, with sqlx's statement logging (every statement at DEBUG, slow ones at
    /// WARN) switched off, so SQL never reaches the hub's log whatever `B4HUB_LOG` allows. TLS
    /// settings (`sslmode`, `sslrootcert`) still come from the URL.
    pub async fn connect(url: &str) -> Result<Db> {
        let options = PgConnectOptions::from_str(url)?.disable_statement_logging();
        let pool = PgPoolOptions::new()
            .max_connections(10)
            .acquire_timeout(Duration::from_secs(5))
            .connect_with(options)
            .await?;
        Ok(Db { pool })
    }

    /// A pool of one connection with this pool's settings, kept open and never recycled, for work
    /// that must not queue behind requests: the instance heartbeat and the `LISTEN` of
    /// [`signals::Listener`]. It connects on first use.
    pub fn dedicated(&self) -> Db {
        let options = (*self.pool.connect_options()).clone();
        let pool = PgPoolOptions::new()
            .max_connections(1)
            .idle_timeout(None)
            .max_lifetime(None)
            .acquire_timeout(Duration::from_secs(5))
            .connect_lazy_with(options);
        Db { pool }
    }
}
