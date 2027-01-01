//! Command line, environment settings, and the commands (`serve`, `migrate`, `seed`, `enroll`,
//! `prune`, `maintenance`, `accounts`, `devices`, `entitlements`, `usage`, `window`, `operator`).
//!
//! A missing or malformed setting is a [`ConfigError`] that names the setting and never echoes
//! its value (the database URLs carry passwords); `main` prints it on one line and exits 2.
//! So do [`CliError::OperatorRequired`] and [`CliError::NotConfirmed`]. Everything else that fails
//! exits 1.

use std::collections::HashMap;
use std::fmt;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use clap::{Args, Parser, Subcommand};
use serde_json::json;
use tokio::net::TcpListener;
use tracing_subscriber::EnvFilter;
use url::Url;

use b4hub_db::orgs::{self, OrgChoice};
use b4hub_db::settings::Maintenance;
use b4hub_db::Db;

use crate::config::{self, Config};
use crate::deletion::{AppleAccess, DeleteError};
use crate::instances::InstancesState;
use crate::maintenance;
use crate::push::{ApnsConfig, ApnsSender, PushError, PushSender, SpoolSender};
use crate::serve::{self, AppState};

mod accounts;
mod devices;
mod entitlements;
mod operator;
mod report;
mod window;

pub use accounts::{run_accounts, AccountsAction};
pub use devices::{run_devices, DevicesAction};
pub use entitlements::{run_entitlements, run_usage, EntitlementsAction, UsageAction};
pub use operator::{operator, run_operator, Operator, OperatorAction};
pub use report::Report;
pub use window::{run_window, WindowAction};

const DEFAULT_PORT: u16 = 8080;
const DEFAULT_SHUTDOWN_WAIT_MS: u64 = 30_000;
const DEFAULT_RETENTION_DAYS: u32 = 30;
const DEFAULT_MAINTENANCE_POLL_MS: u64 = 5000;
const DEFAULT_HEARTBEAT_MS: u64 = 5000;
const SECONDS_PER_DAY: u64 = 24 * 60 * 60;

/// How long an enrollment code stays redeemable.
const ENROLLMENT_TTL: Duration = Duration::from_secs(600);

#[derive(Debug, Parser)]
#[command(
    name = "b4hub",
    version,
    about = "The Personal Agent Workspace sync hub"
)]
pub struct Cli {
    /// Print one JSON document instead of text. `serve`, `migrate`, `seed`, `enroll` and `prune`
    /// ignore it.
    #[arg(long, global = true)]
    pub json: bool,
    /// Your name, recorded with each change to an account or a limit; at most 64 characters.
    /// Defaults to B4HUB_OPERATOR. Other commands ignore it.
    #[arg(long, global = true, value_name = "name")]
    pub operator: Option<String>,
    #[command(subcommand)]
    pub command: Command,
}

#[derive(Debug, Subcommand)]
pub enum Command {
    /// Inspect or monotonically raise the floor after the complete fleet has drained.
    Protocol {
        #[command(subcommand)]
        action: ProtocolAction,
    },
    /// Run the HTTP service (connects with DATABASE_URL).
    Serve {
        /// Address to listen on; defaults to 0.0.0.0 on B4HUB_PORT (8080).
        #[arg(long)]
        bind: Option<SocketAddr>,
    },
    /// Apply migrations and provision the b4hub_app role (DATABASE_ADMIN_URL and DATABASE_URL).
    Migrate,
    /// Create an org and a user in it if they do not exist (connects with DATABASE_ADMIN_URL).
    Seed(SeedArgs),
    /// Print a one-time enrollment code for a user (connects with DATABASE_ADMIN_URL).
    Enroll(EnrollArgs),
    /// Delete change-log entries older than a number of days, once (connects with
    /// DATABASE_ADMIN_URL). `serve` does this itself every 24 hours.
    Prune(PruneArgs),
    /// Pause writes on every hub instance while reads continue, or resume them (connects with
    /// DATABASE_ADMIN_URL). `serve` notices within B4HUB_MAINTENANCE_POLL_MS (5 s).
    Maintenance {
        #[command(subcommand)]
        action: MaintenanceAction,
    },
    /// List accounts, find the one a person means, show what the hub holds for it, sign it out,
    /// suspend or resume it, and delete it (connects with DATABASE_ADMIN_URL).
    Accounts {
        #[command(subcommand)]
        action: AccountsAction,
    },
    /// List a user's devices and revoke one (connects with DATABASE_ADMIN_URL).
    Devices {
        #[command(subcommand)]
        action: DevicesAction,
    },
    /// Read and change what accounts are allowed (connects with DATABASE_ADMIN_URL).
    Entitlements {
        #[command(subcommand)]
        action: EntitlementsAction,
    },
    /// Read and recount the bytes stored for each user (connects with DATABASE_ADMIN_URL).
    Usage {
        #[command(subcommand)]
        action: UsageAction,
    },
    /// Read and recompute which threads' transcripts are served to devices (connects with
    /// DATABASE_ADMIN_URL).
    Window {
        #[command(subcommand)]
        action: WindowAction,
    },
    /// Read the record of what operators changed (connects with DATABASE_ADMIN_URL).
    Operator {
        #[command(subcommand)]
        action: OperatorAction,
    },
}

#[derive(Debug, Subcommand)]
pub enum ProtocolAction {
    Status,
    /// Requires no registered instances; no force mode and no heartbeat-expiry shortcut.
    Raise {
        minimum: u32,
    },
}

#[derive(Debug, Subcommand)]
pub enum MaintenanceAction {
    /// Refuse writes (503 `maintenance`) until `off`.
    On {
        /// Text for clients, shown in the error message.
        #[arg(long, value_parser = parse_non_empty)]
        message: Option<String>,
    },
    /// Accept writes again.
    Off,
    /// Print whether writes are paused.
    Status,
}

#[derive(Debug, Args)]
pub struct PruneArgs {
    /// Keep changes received within this many days; delete older ones.
    #[arg(long = "older-than-days", value_parser = clap::value_parser!(u32).range(1..))]
    pub older_than_days: u32,
    /// Org slug; every org when omitted.
    #[arg(long = "org", value_parser = parse_slug)]
    pub org: Option<String>,
}

#[derive(Debug, Args)]
pub struct EnrollArgs {
    /// Username of the user the device will belong to.
    #[arg(long = "user", value_parser = parse_non_empty)]
    pub user: String,
    /// Org slug; optional when exactly one org exists.
    #[arg(long = "org", value_parser = parse_slug)]
    pub org: Option<String>,
}

#[derive(Debug, Args)]
pub struct SeedArgs {
    /// Org slug: lowercase letters, digits, and hyphens.
    #[arg(long = "org", value_parser = parse_slug)]
    pub org: String,
    /// Org display name.
    #[arg(long = "org-name", value_parser = parse_non_empty)]
    pub org_name: String,
    /// Username, unique within the org.
    #[arg(long = "user", value_parser = parse_non_empty)]
    pub user: String,
    /// The user's display name.
    #[arg(long = "name", value_parser = parse_non_empty)]
    pub name: String,
    /// The user's email address.
    #[arg(long = "email", value_parser = parse_email)]
    pub email: String,
}

fn parse_non_empty(value: &str) -> Result<String, String> {
    let value = value.trim();
    if value.is_empty() {
        Err("must not be empty".to_string())
    } else {
        Ok(value.to_string())
    }
}

fn parse_slug(value: &str) -> Result<String, String> {
    let ok = !value.is_empty()
        && value.len() <= 63
        && value
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        && !value.starts_with('-')
        && !value.ends_with('-');
    if ok {
        Ok(value.to_string())
    } else {
        Err("must be 1-63 lowercase letters, digits, or hyphens, not starting or ending with a hyphen".to_string())
    }
}

fn parse_email(value: &str) -> Result<String, String> {
    let value = parse_non_empty(value)?;
    match value.split_once('@') {
        Some((local, domain)) if !local.is_empty() && !domain.is_empty() => Ok(value),
        _ => Err("must look like name@example.com".to_string()),
    }
}

/// A setting that is missing or malformed. Displays as `<NAME>: <reason>`.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{name}: {reason}")]
pub struct ConfigError {
    pub name: String,
    pub reason: String,
}

impl ConfigError {
    pub fn new(name: &str, reason: impl Into<String>) -> ConfigError {
        ConfigError {
            name: name.to_string(),
            reason: reason.into(),
        }
    }
}

/// Why a command stopped.
#[derive(Debug, thiserror::Error)]
pub enum CliError {
    /// Exit status 2.
    #[error("configuration error: {0}")]
    Config(#[from] ConfigError),
    /// Exit status 1.
    #[error("{0}")]
    Db(#[from] b4hub_db::Error),
    /// Exit status 1.
    #[error("{0}")]
    Io(#[from] std::io::Error),
    /// Exit status 1: the push sender cannot start.
    #[error("{0}")]
    Push(#[from] PushError),
    /// Exit status 2: a command that changes an account or a limit was not told, in at most 64
    /// characters, who runs it. Nothing was changed.
    #[error("name the operator with --operator <name> or B4HUB_OPERATOR")]
    OperatorRequired,
    /// Exit status 2: `accounts delete` was not given the same username twice. Nothing was changed.
    #[error("--confirm must repeat the username")]
    NotConfirmed,
    /// Exit status 1: `accounts delete` stopped and the account is still there. `account` is
    /// `org/username`.
    #[error("could not delete {account}: {cause}")]
    NotDeleted { account: String, cause: DeleteError },
    /// Exit status 1: a history limit was refused, because the sizes it would act on may be missing.
    /// The text says of what, and the command to run first. Nothing was changed.
    #[error("{0}")]
    NotMeasured(String),
    /// Exit status 1: the change stands, but `operator log` will not show it.
    #[error("the change was made but could not be recorded: {action}")]
    NotRecorded { action: String },
    /// Exit status 1: `usage recount` did not finish every org. `report` is what it prints,
    /// with a line for each org that failed.
    #[error("{failed} of {total} orgs could not be recounted")]
    RecountIncomplete {
        failed: usize,
        total: usize,
        report: Report,
    },
    /// Exit status 1: `window recompute` did not finish every org. `report` is as above.
    #[error("{failed} of {total} orgs could not be recomputed")]
    RecomputeIncomplete {
        failed: usize,
        total: usize,
        report: Report,
    },
}

impl CliError {
    pub fn exit_code(&self) -> u8 {
        match self {
            CliError::Config(_) | CliError::OperatorRequired | CliError::NotConfirmed => 2,
            CliError::Db(_)
            | CliError::Io(_)
            | CliError::Push(_)
            | CliError::NotDeleted { .. }
            | CliError::NotMeasured(_)
            | CliError::NotRecorded { .. }
            | CliError::RecountIncomplete { .. }
            | CliError::RecomputeIncomplete { .. } => 1,
        }
    }
}

/// How `b4hub` writes its log: one line of text, or one JSON object per line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LogFormat {
    Text,
    Json,
}

/// Which push sender `B4HUB_PUSH_SENDER` chose.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PushChoice {
    None,
    Spool(PathBuf),
    /// `Debug` leaves out the private key.
    Apns(ApnsConfig),
}

/// A snapshot of the environment, so settings parse the same way in tests as in production.
/// `Debug` prints the variable names only, sorted, never a value: the environment holds
/// `B4HUB_SECRET_KEY`, `B4HUB_APPLE_PRIVATE_KEY`, and the database passwords.
#[derive(Clone, Default)]
pub struct Settings {
    vars: HashMap<String, String>,
}

impl fmt::Debug for Settings {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mut names: Vec<&str> = self.vars.keys().map(String::as_str).collect();
        names.sort_unstable();
        f.debug_struct("Settings").field("vars", &names).finish()
    }
}

impl Settings {
    pub fn from_env() -> Settings {
        Settings::from_pairs(std::env::vars())
    }

    pub fn from_pairs<K: Into<String>, V: Into<String>>(
        pairs: impl IntoIterator<Item = (K, V)>,
    ) -> Settings {
        Settings {
            vars: pairs
                .into_iter()
                .map(|(k, v)| (k.into(), v.into()))
                .collect(),
        }
    }

    /// The variable `name`, when it is set and not empty.
    pub(crate) fn var(&self, name: &str) -> Option<&str> {
        self.vars
            .get(name)
            .map(String::as_str)
            .filter(|v| !v.is_empty())
    }

    /// Whether `name` or its `NAME_FILE` form is set (and not empty). It does not read the file.
    pub(crate) fn secret_is_set(&self, name: &str) -> bool {
        self.var(name).is_some() || self.var(&format!("{name}_FILE")).is_some()
    }

    /// The secret `name`: the variable itself, or the contents of the file `NAME_FILE` names, with
    /// the file's trailing line ending (`\n` or `\r\n`) removed and nothing else touched, so a
    /// multi-line PEM keeps its inner newlines. `None` when neither is set.
    ///
    /// Setting both is an error naming both, and so is a file that cannot be read (missing, a
    /// directory, not UTF-8) naming `NAME_FILE`. No error carries the value or the file's bytes.
    pub(crate) fn secret_value(&self, name: &str) -> Result<Option<String>, ConfigError> {
        let file_name = format!("{name}_FILE");
        match (self.var(name), self.var(&file_name)) {
            (Some(_), Some(_)) => Err(ConfigError::new(
                name,
                format!("and {file_name} are both set; set only one"),
            )),
            (Some(value), None) => Ok(Some(value.to_string())),
            (None, Some(path)) => {
                let contents = std::fs::read_to_string(path)
                    .map_err(|_| ConfigError::new(&file_name, "the file cannot be read"))?;
                Ok(Some(contents.trim_end_matches(['\r', '\n']).to_string()))
            }
            (None, None) => Ok(None),
        }
    }

    /// `B4HUB_PORT`, default 8080.
    pub fn port(&self) -> Result<u16, ConfigError> {
        match self.var("B4HUB_PORT") {
            None => Ok(DEFAULT_PORT),
            Some(raw) => raw
                .parse::<u16>()
                .ok()
                .filter(|port| *port != 0)
                .ok_or_else(|| {
                    ConfigError::new("B4HUB_PORT", "must be a port number from 1 to 65535")
                }),
        }
    }

    /// `B4HUB_SHUTDOWN_WAIT_MS`, default 30000.
    pub fn shutdown_wait(&self) -> Result<Duration, ConfigError> {
        match self.var("B4HUB_SHUTDOWN_WAIT_MS") {
            None => Ok(Duration::from_millis(DEFAULT_SHUTDOWN_WAIT_MS)),
            Some(raw) => raw.parse::<u64>().map(Duration::from_millis).map_err(|_| {
                ConfigError::new(
                    "B4HUB_SHUTDOWN_WAIT_MS",
                    "must be a whole number of milliseconds",
                )
            }),
        }
    }

    /// `B4HUB_RETENTION_DAYS`, default 30: how long `serve` keeps the change log. A whole number
    /// of days, at least 1 (0 would delete the feed on every pass).
    pub fn retention(&self) -> Result<Duration, ConfigError> {
        let days = match self.var("B4HUB_RETENTION_DAYS") {
            None => DEFAULT_RETENTION_DAYS,
            Some(raw) => raw
                .parse::<u32>()
                .ok()
                .filter(|days| *days >= 1)
                .ok_or_else(|| {
                    ConfigError::new(
                        "B4HUB_RETENTION_DAYS",
                        "must be a whole number of days, at least 1",
                    )
                })?,
        };
        Ok(Duration::from_secs(u64::from(days) * SECONDS_PER_DAY))
    }

    /// `B4HUB_MAINTENANCE_POLL_MS`, default 5000: how often `serve` reads the maintenance
    /// switch. A whole number of milliseconds, at least 1.
    pub fn maintenance_poll(&self) -> Result<Duration, ConfigError> {
        match self.var("B4HUB_MAINTENANCE_POLL_MS") {
            None => Ok(Duration::from_millis(DEFAULT_MAINTENANCE_POLL_MS)),
            Some(raw) => raw
                .parse::<u64>()
                .ok()
                .filter(|ms| *ms >= 1)
                .map(Duration::from_millis)
                .ok_or_else(|| {
                    ConfigError::new(
                        "B4HUB_MAINTENANCE_POLL_MS",
                        "must be a whole number of milliseconds, at least 1",
                    )
                }),
        }
    }

    /// `B4HUB_HEARTBEAT_MS`, default 5000: how often `serve` writes its instance heartbeat. Four
    /// heartbeats are the liveness window (20 s by default) after which other instances take this
    /// one's users; every instance of one hub must use the same value. A whole number of
    /// milliseconds, at least 1.
    pub fn heartbeat(&self) -> Result<Duration, ConfigError> {
        match self.var("B4HUB_HEARTBEAT_MS") {
            None => Ok(Duration::from_millis(DEFAULT_HEARTBEAT_MS)),
            Some(raw) => raw
                .parse::<u64>()
                .ok()
                .filter(|ms| *ms >= 1)
                .map(Duration::from_millis)
                .ok_or_else(|| {
                    ConfigError::new(
                        "B4HUB_HEARTBEAT_MS",
                        "must be a whole number of milliseconds, at least 1",
                    )
                }),
        }
    }

    /// `B4HUB_PUBLIC_URL`, when set: the URL clients reach the hub at.
    pub fn public_url(&self) -> Result<Option<Url>, ConfigError> {
        match self.var("B4HUB_PUBLIC_URL") {
            None => Ok(None),
            Some(raw) => match Url::parse(raw) {
                Ok(url) if matches!(url.scheme(), "http" | "https") && url.has_host() => {
                    Ok(Some(url))
                }
                _ => Err(ConfigError::new(
                    "B4HUB_PUBLIC_URL",
                    "must be an http or https URL",
                )),
            },
        }
    }

    /// `B4HUB_PUSH_SENDER`: `none` (the default), `spool` (writes `.apns` files into
    /// `B4HUB_PUSH_SPOOL_DIR`), or `apns` (needs `B4HUB_APNS_KEY_ID`, `B4HUB_APNS_TEAM_ID`, and
    /// `B4HUB_APNS_PRIVATE_KEY`, each also as `NAME_FILE`, the same rule as the sign-in secrets).
    /// The key's shape is checked here; whether it signs, when the sender is built.
    pub fn push_sender(&self) -> Result<PushChoice, ConfigError> {
        match self.var("B4HUB_PUSH_SENDER") {
            None | Some("none") => Ok(PushChoice::None),
            Some("spool") => match self.var("B4HUB_PUSH_SPOOL_DIR") {
                Some(dir) => Ok(PushChoice::Spool(PathBuf::from(dir))),
                None => Err(ConfigError::new(
                    "B4HUB_PUSH_SPOOL_DIR",
                    "is required when B4HUB_PUSH_SENDER is spool",
                )),
            },
            Some("apns") => {
                let required = |name: &str| {
                    self.secret_value(name)?.ok_or_else(|| {
                        ConfigError::new(
                            name,
                            format!(
                                "is required when B4HUB_PUSH_SENDER is apns \
                                 (set {name} or {name}_FILE)"
                            ),
                        )
                    })
                };
                let key_id = config::apple_id("B4HUB_APNS_KEY_ID", required("B4HUB_APNS_KEY_ID")?)?;
                let team_id =
                    config::apple_id("B4HUB_APNS_TEAM_ID", required("B4HUB_APNS_TEAM_ID")?)?;
                let private_key_pem = config::p8_pem(
                    "B4HUB_APNS_PRIVATE_KEY",
                    &required("B4HUB_APNS_PRIVATE_KEY")?,
                )?;
                Ok(PushChoice::Apns(ApnsConfig {
                    key_id,
                    team_id,
                    private_key_pem,
                }))
            }
            Some(_) => Err(ConfigError::new(
                "B4HUB_PUSH_SENDER",
                "must be none, spool, or apns",
            )),
        }
    }

    /// `B4HUB_LOG`, a tracing filter, default `info`. Whatever it allows, the subscriber in
    /// [`crate::logging`] still drops webauthn-rs's own events.
    pub fn log_filter(&self) -> Result<EnvFilter, ConfigError> {
        EnvFilter::try_new(self.var("B4HUB_LOG").unwrap_or("info"))
            .map_err(|_| ConfigError::new("B4HUB_LOG", "is not a valid tracing filter"))
    }

    /// `B4HUB_LOG_FORMAT`, `text` or `json`; by default `text` when stderr is a terminal and
    /// `json` otherwise, so a local run stays readable and a container gets one object per line.
    pub fn log_format(&self, stderr_is_terminal: bool) -> Result<LogFormat, ConfigError> {
        match self.var("B4HUB_LOG_FORMAT") {
            None if stderr_is_terminal => Ok(LogFormat::Text),
            None => Ok(LogFormat::Json),
            Some("text") => Ok(LogFormat::Text),
            Some("json") => Ok(LogFormat::Json),
            Some(_) => Err(ConfigError::new("B4HUB_LOG_FORMAT", "must be text or json")),
        }
    }

    /// `B4HUB_TRUST_X_FORWARDED_FOR` (`1` or `true`), default false: the hub is behind a proxy
    /// that appends the client address to `X-Forwarded-For`, and the sign-in routes' per-client
    /// limits key on that address (`Config::trust_forwarded_for`). The request id never depends
    /// on it.
    pub fn trust_proxy(&self) -> Result<bool, ConfigError> {
        match self.var("B4HUB_TRUST_X_FORWARDED_FOR") {
            None | Some("0" | "false") => Ok(false),
            Some("1" | "true") => Ok(true),
            Some(_) => Err(ConfigError::new(
                "B4HUB_TRUST_X_FORWARDED_FOR",
                "must be 1, true, 0, or false",
            )),
        }
    }

    /// `DATABASE_URL` (or the contents of the file `DATABASE_URL_FILE` names): the `b4hub_app`
    /// connection.
    pub fn database_url(&self) -> Result<String, ConfigError> {
        self.secret_url("DATABASE_URL")
    }

    /// `DATABASE_URL` as `migrate` needs it: the connection must be as `b4hub_app` with a usable
    /// password, because `migrate` provisions that role from it.
    pub fn provisioning_url(&self) -> Result<String, ConfigError> {
        let url = self.database_url()?;
        b4hub_db::migrate::validate_app_url(&url)
            .map_err(|reason| ConfigError::new("DATABASE_URL", reason))?;
        Ok(url)
    }

    /// `DATABASE_ADMIN_URL` (or `DATABASE_ADMIN_URL_FILE`): the owner connection.
    pub fn admin_url(&self) -> Result<String, ConfigError> {
        self.secret_url("DATABASE_ADMIN_URL")
    }

    fn secret_url(&self, name: &str) -> Result<String, ConfigError> {
        let value = self.secret_value(name)?.ok_or_else(|| {
            ConfigError::new(name, format!("is not set (set {name} or {name}_FILE)"))
        })?;
        match Url::parse(&value) {
            Ok(url) if matches!(url.scheme(), "postgres" | "postgresql") && url.has_host() => {
                Ok(value)
            }
            _ => Err(ConfigError::new(
                name,
                "must be a postgres:// or postgresql:// URL",
            )),
        }
    }
}

/// Runs a parsed command.
pub async fn run(cli: Cli, settings: &Settings) -> Result<(), CliError> {
    let json = cli.json;
    match cli.command {
        Command::Serve { bind } => serve_command(bind, settings).await,
        Command::Migrate => migrate_command(settings).await,
        Command::Seed(args) => seed_command(args, settings).await,
        Command::Enroll(args) => enroll_command(args, settings).await,
        Command::Prune(args) => prune_command(args, settings).await,
        Command::Maintenance { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            print(run_maintenance(action, &db).await, json)
        }
        Command::Protocol { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            print(run_protocol(action, &db).await, json)
        }
        Command::Accounts { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            let operator = operator(cli.operator.as_deref(), settings).ok();
            let apple = || AppleAccess::from_settings(settings);
            print(
                run_accounts(action, &db, operator.as_ref(), apple).await,
                json,
            )
        }
        Command::Devices { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            let operator = operator(cli.operator.as_deref(), settings).ok();
            print(run_devices(action, &db, operator.as_ref()).await, json)
        }
        Command::Entitlements { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            // Only the commands that change something need one, and they refuse without it.
            let operator = operator(cli.operator.as_deref(), settings).ok();
            print(run_entitlements(action, &db, operator.as_ref()).await, json)
        }
        Command::Usage { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            print(run_usage(action, &db).await, json)
        }
        Command::Window { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            print(run_window(action, &db).await, json)
        }
        Command::Operator { action } => {
            let db = Db::connect(&settings.admin_url()?).await?;
            print(run_operator(action, &db).await, json)
        }
    }
}

/// Prints the report of a command, also when it did not finish every org.
fn print(outcome: Result<Report, CliError>, json: bool) -> Result<(), CliError> {
    if let Ok(report)
    | Err(
        CliError::RecountIncomplete { report, .. } | CliError::RecomputeIncomplete { report, .. },
    ) = &outcome
    {
        println!("{}", report.render(json));
    }
    outcome.map(|_| ())
}

/// Runs a `protocol` command and returns what it prints.
pub async fn run_protocol(action: ProtocolAction, db: &Db) -> Result<Report, CliError> {
    let current = b4hub_db::settings::protocol_floor(db).await?;
    let supported = b4hub_core::protocol::ClientProtocol::SUPPORTED.value();
    let text = |minimum: u32| format!("minClientProtocol: {minimum} (binary supports {supported})");
    Ok(match action {
        ProtocolAction::Status => Report {
            text: text(current.minimum()),
            json: json!({
                "minClientProtocol": current.minimum(),
                "supportedProtocol": supported,
            }),
        },
        ProtocolAction::Raise { minimum } => {
            let floor = b4hub_db::settings::raise_protocol_floor(db, minimum).await?;
            Report {
                text: text(floor.minimum()),
                json: json!({
                    "changed": floor != current,
                    "minClientProtocol": floor.minimum(),
                    "supportedProtocol": supported,
                }),
            }
        }
    })
}

/// Runs a `maintenance` command and returns what it prints.
pub async fn run_maintenance(action: MaintenanceAction, db: &Db) -> Result<Report, CliError> {
    Ok(match action {
        MaintenanceAction::On { message } => {
            let maintenance = Maintenance::read_only(message);
            b4hub_db::settings::set_maintenance(db, Some(&maintenance)).await?;
            Report {
                text: format!("maintenance on: {}", describe_maintenance(&maintenance)),
                json: json!({
                    "changed": true,
                    "on": true,
                    "since": maintenance.since,
                    "message": maintenance.message,
                }),
            }
        }
        MaintenanceAction::Off => {
            // A stored value that cannot be read must not stop `off`, which removes it.
            let was_on = !matches!(b4hub_db::settings::maintenance(db).await, Ok(None));
            b4hub_db::settings::set_maintenance(db, None).await?;
            Report {
                text: "maintenance off: writes resume as each instance polls".to_string(),
                json: json!({ "changed": was_on, "on": false }),
            }
        }
        MaintenanceAction::Status => match b4hub_db::settings::maintenance(db).await? {
            Some(maintenance) => Report {
                text: format!("maintenance on: {}", describe_maintenance(&maintenance)),
                json: json!({
                    "on": true,
                    "since": maintenance.since,
                    "message": maintenance.message,
                }),
            },
            None => Report {
                text: "maintenance off".to_string(),
                json: json!({ "on": false, "since": null, "message": null }),
            },
        },
    })
}

fn describe_maintenance(maintenance: &Maintenance) -> String {
    format!(
        "writes paused since {}{}",
        maintenance.since,
        maintenance
            .message
            .as_deref()
            .map(|m| format!(" ({m})"))
            .unwrap_or_default()
    )
}

async fn serve_command(bind: Option<SocketAddr>, settings: &Settings) -> Result<(), CliError> {
    let addr = match bind {
        Some(addr) => addr,
        None => SocketAddr::from(([0, 0, 0, 0], settings.port()?)),
    };
    let wait = settings.shutdown_wait()?;
    let retention = settings.retention()?;
    let config = Config::from_settings(settings)?;
    let maintenance_poll = settings.maintenance_poll()?;
    let heartbeat = settings.heartbeat()?;
    // Before the database: a sender that cannot start stops `serve` before anything else does.
    let push: Option<Arc<dyn PushSender>> = match settings.push_sender()? {
        PushChoice::None => None,
        PushChoice::Spool(dir) => Some(Arc::new(SpoolSender::new(dir)?)),
        PushChoice::Apns(apns) => Some(Arc::new(ApnsSender::new(apns).map_err(
            |error| match error {
                PushError::BadKey => CliError::from(ConfigError::new(
                    "B4HUB_APNS_PRIVATE_KEY",
                    "is not a P-256 private key (the .p8 file's PEM contents)",
                )),
                other => CliError::from(other),
            },
        )?)),
    };
    tracing::info!(
        sender = push.as_ref().map_or("none", |p| p.name()),
        "push sender"
    );
    let db = Db::connect(&settings.database_url()?).await?;
    refuse_privileged_connection(&db).await?;
    let listener = TcpListener::bind(addr).await?;
    tracing::info!(
        %addr,
        public_url = config.public_url.as_ref().map(Url::as_str),
        shutdown_wait_ms = wait.as_millis() as u64,
        retention_days = retention.as_secs() / SECONDS_PER_DAY,
        signup = ?config.signup,
        rp_id = %config.rp_id,
        apple = config.apple.is_some(),
        trust_proxy = config.trust_forwarded_for,
        maintenance_poll_ms = maintenance_poll.as_millis() as u64,
        heartbeat_ms = heartbeat.as_millis() as u64,
        "serving"
    );
    let mut state = AppState::new(db.clone(), config)?;
    state.push = push;
    state.instances = InstancesState::new(heartbeat);
    // Know the switch before the first request, not one poll later.
    maintenance::refresh(&db, &state.maintenance).await;
    let pruning = tokio::spawn(serve::prune_loop(
        db.clone(),
        retention,
        state.instances.alive_within(),
        serve::PRUNE_INTERVAL,
        serve::RECOUNT_FRESH_FOR,
        state.shutdown.clone(),
    ));
    let polling = tokio::spawn(maintenance::poll_loop(
        db,
        state.maintenance.clone(),
        maintenance_poll,
        state.shutdown.clone(),
    ));
    let shutdown = state.shutdown.clone();
    let served = serve::run(listener, state, wait, serve::os_signal()).await;
    // However `run` ended, the background tasks stop with it; they end at once on the flag.
    shutdown.trigger();
    let _ = tokio::time::timeout(Duration::from_secs(2), pruning).await;
    let _ = tokio::time::timeout(Duration::from_secs(2), polling).await;
    served?;
    tracing::info!("stopped");
    Ok(())
}

/// `serve`'s startup check: the service must connect as `b4hub_app`, never as a role that the
/// tenant policies do not bind (a superuser, a `BYPASSRLS` role, or the table owner, such as the
/// admin URL pasted into `DATABASE_URL`). A configuration error, so `serve` exits 2 before binding.
pub async fn refuse_privileged_connection(db: &Db) -> Result<(), CliError> {
    if b4hub_db::migrate::connected_role_is_privileged(db).await? {
        return Err(ConfigError::new(
            "DATABASE_URL",
            "connects as a superuser, a BYPASSRLS role, or the table owner; \
             serve must connect as b4hub_app",
        )
        .into());
    }
    Ok(())
}

async fn migrate_command(settings: &Settings) -> Result<(), CliError> {
    let admin_url = settings.admin_url()?;
    let app_url = settings.provisioning_url()?;
    b4hub_db::migrate::run(&admin_url, &app_url).await?;
    let db = Db::connect(&admin_url).await?;
    let status = b4hub_db::migrate::status(&db).await?;
    println!(
        "migrated: {} applied, {} pending",
        status.applied.len(),
        status.pending
    );
    Ok(())
}

async fn prune_command(args: PruneArgs, settings: &Settings) -> Result<(), CliError> {
    let db = Db::connect(&settings.admin_url()?).await?;
    let retention = Duration::from_secs(u64::from(args.older_than_days) * SECONDS_PER_DAY);
    let orgs = match args.org.as_deref() {
        Some(slug) => match orgs::resolve_org(&db, Some(slug)).await? {
            OrgChoice::Found(id) => vec![(id, slug.to_string())],
            _ => return Err(ConfigError::new("--org", "no org has that slug").into()),
        },
        None => orgs::list(&db).await?,
    };
    for (org_id, slug) in orgs {
        let horizon = b4hub_db::prune::prune(&db, org_id, retention).await?;
        println!(
            "pruned org {slug}: changes up to hubSeq {horizon} are gone ({} days kept)",
            args.older_than_days
        );
    }
    Ok(())
}

async fn seed_command(args: SeedArgs, settings: &Settings) -> Result<(), CliError> {
    let db = Db::connect(&settings.admin_url()?).await?;
    let outcome = b4hub_db::orgs::seed(
        &db,
        &args.org,
        &args.org_name,
        &args.user,
        &args.name,
        &args.email,
    )
    .await?;
    println!(
        "{} org {} ({}) user {} ({})",
        if outcome.created {
            "seeded"
        } else {
            "already present:"
        },
        args.org,
        outcome.org_id,
        args.user,
        outcome.user_id,
    );
    Ok(())
}

async fn enroll_command(args: EnrollArgs, settings: &Settings) -> Result<(), CliError> {
    let db = Db::connect(&settings.admin_url()?).await?;
    let code = issue_enrollment_code(&db, &args.user, args.org.as_deref()).await?;
    println!(
        "Enrollment code: {code} (expires in {} minutes)",
        ENROLLMENT_TTL.as_secs() / 60
    );
    Ok(())
}

/// Resolves the org (by `org`, or the only org when there is exactly one) and the user in it,
/// then mints a code for that user. A missing, unknown, or ambiguous org and an unknown user are
/// configuration errors naming the flag to fix.
pub async fn issue_enrollment_code(
    db: &Db,
    username: &str,
    org: Option<&str>,
) -> Result<String, CliError> {
    let org_id = match orgs::resolve_org(db, org).await? {
        OrgChoice::Found(id) => id,
        OrgChoice::UnknownSlug => {
            return Err(ConfigError::new("--org", "no org has that slug").into())
        }
        OrgChoice::Ambiguous => {
            return Err(ConfigError::new(
                "--org",
                "several orgs exist; pass --org <slug> to choose one",
            )
            .into())
        }
        OrgChoice::NoOrgs => {
            return Err(ConfigError::new("--org", "no org exists; run `b4hub seed` first").into())
        }
    };
    let user_id = orgs::find_user(db, org_id, username)
        .await?
        .ok_or_else(|| ConfigError::new("--user", "no such user in that org"))?;
    Ok(b4hub_db::devices::create_enrollment_code(db, org_id, user_id, ENROLLMENT_TTL).await?)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings(pairs: &[(&str, &str)]) -> Settings {
        Settings::from_pairs(pairs.iter().copied())
    }

    #[test]
    fn defaults() {
        let s = settings(&[]);
        assert_eq!(s.port().unwrap(), 8080);
        assert_eq!(s.shutdown_wait().unwrap(), Duration::from_millis(30_000));
        assert_eq!(s.public_url().unwrap(), None);
        assert_eq!(s.retention().unwrap(), Duration::from_secs(30 * 86_400));
        assert!(s.log_filter().is_ok());
    }

    #[test]
    fn push_sender_choices() {
        assert_eq!(settings(&[]).push_sender().unwrap(), PushChoice::None);
        assert_eq!(
            settings(&[("B4HUB_PUSH_SENDER", "none")])
                .push_sender()
                .unwrap(),
            PushChoice::None
        );
        assert_eq!(
            settings(&[
                ("B4HUB_PUSH_SENDER", "spool"),
                ("B4HUB_PUSH_SPOOL_DIR", "/spool")
            ])
            .push_sender()
            .unwrap(),
            PushChoice::Spool(PathBuf::from("/spool"))
        );
        assert_eq!(
            settings(&[("B4HUB_PUSH_SENDER", "spool")])
                .push_sender()
                .unwrap_err()
                .name,
            "B4HUB_PUSH_SPOOL_DIR"
        );
        assert_eq!(
            settings(&[("B4HUB_PUSH_SENDER", "spool"), ("B4HUB_PUSH_SPOOL_DIR", "")])
                .push_sender()
                .unwrap_err()
                .name,
            "B4HUB_PUSH_SPOOL_DIR"
        );
        assert_eq!(
            settings(&[("B4HUB_PUSH_SENDER", "apns")])
                .push_sender()
                .unwrap_err()
                .name,
            "B4HUB_APNS_KEY_ID"
        );
        assert_eq!(
            settings(&[("B4HUB_PUSH_SENDER", "fcm")])
                .push_sender()
                .unwrap_err()
                .name,
            "B4HUB_PUSH_SENDER"
        );
    }

    /// The DER of a PKCS #8 `PrivateKeyInfo` for a P-256 key, up to the 32-byte scalar, as an
    /// Apple `.p8` file holds it.
    const P8_PREFIX: [u8; 35] = [
        0x30, 0x41, 0x02, 0x01, 0x00, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02,
        0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x04, 0x27, 0x30, 0x25,
        0x02, 0x01, 0x01, 0x04, 0x20,
    ];

    /// `scalar` as a `.p8` PEM.
    fn p8(scalar: [u8; 32]) -> String {
        use base64::Engine;
        let mut der = P8_PREFIX.to_vec();
        der.extend_from_slice(&scalar);
        format!(
            "-----BEGIN PRIVATE KEY-----\n{}\n-----END PRIVATE KEY-----",
            base64::engine::general_purpose::STANDARD.encode(der)
        )
    }

    /// A fresh P-256 key in Apple's `.p8` layout, generated per test (never a real key).
    fn p8_pem() -> String {
        let mut scalar = [0u8; 32];
        getrandom::fill(&mut scalar).expect("randomness");
        p256::ecdsa::SigningKey::from_bytes(&scalar.into()).expect("a valid scalar");
        p8(scalar)
    }

    #[test]
    fn apns_config_names_missing_values() {
        let pem = p8_pem();
        let all = [
            ("B4HUB_PUSH_SENDER", "apns"),
            ("B4HUB_APNS_KEY_ID", "KEY1234567"),
            ("B4HUB_APNS_TEAM_ID", "TEAM123456"),
            ("B4HUB_APNS_PRIVATE_KEY", pem.as_str()),
        ];
        match settings(&all).push_sender().unwrap() {
            PushChoice::Apns(config) => {
                assert_eq!(config.key_id, "KEY1234567");
                assert_eq!(config.team_id, "TEAM123456");
                assert_eq!(config.private_key_pem, pem);
                assert!(!format!("{config:?}").contains("PRIVATE KEY"));
            }
            other => panic!("expected apns, got {other:?}"),
        }
        // Each one missing (or empty) is named.
        for missing in 1..all.len() {
            let mut pairs = all.to_vec();
            pairs[missing].1 = "";
            let error = settings(&pairs).push_sender().unwrap_err();
            assert_eq!(error.name, all[missing].0);
            assert!(
                error.reason.contains("B4HUB_PUSH_SENDER is apns"),
                "{error}"
            );
            pairs.remove(missing);
            assert_eq!(
                settings(&pairs).push_sender().unwrap_err().name,
                all[missing].0
            );
        }
        // A malformed id is named and not echoed.
        let mut pairs = all.to_vec();
        pairs[1].1 = "key-1234";
        let error = settings(&pairs).push_sender().unwrap_err();
        assert_eq!(error.name, "B4HUB_APNS_KEY_ID");
        assert!(!error.to_string().contains("key-1234"));
        // The `_FILE` forms are read, as for the sign-in secrets.
        let dir = std::env::temp_dir().join(format!("b4hub-cli-{}", b4hub_core::ids::new_uuid()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("AuthKey.p8");
        std::fs::write(&path, format!("{pem}\n")).unwrap();
        let from_file = settings(&[
            ("B4HUB_PUSH_SENDER", "apns"),
            ("B4HUB_APNS_KEY_ID", "KEY1234567"),
            ("B4HUB_APNS_TEAM_ID", "TEAM123456"),
            ("B4HUB_APNS_PRIVATE_KEY_FILE", path.to_str().unwrap()),
        ]);
        match from_file.push_sender().unwrap() {
            PushChoice::Apns(config) => assert_eq!(config.private_key_pem, pem),
            other => panic!("expected apns, got {other:?}"),
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[tokio::test]
    async fn bad_key_refuses_to_start() {
        use base64::Engine;
        let secret_key = base64::engine::general_purpose::STANDARD.encode([7u8; 32]);
        // PEM-shaped, but not a P-256 key: the scalar is zero.
        let zero = p8([0; 32]);
        for key in [zero.as_str(), "/etc/AuthKey_ABC.p8", "not a key"] {
            let cli = Cli::try_parse_from(["b4hub", "serve", "--bind", "127.0.0.1:0"]).unwrap();
            let settings = settings(&[
                ("DATABASE_URL", "postgres://b4hub_app:pw@127.0.0.1:1/none"),
                ("B4HUB_WEBAUTHN_RP_ID", "local.b4.run"),
                ("B4HUB_SECRET_KEY", secret_key.as_str()),
                ("B4HUB_PUSH_SENDER", "apns"),
                ("B4HUB_APNS_KEY_ID", "KEY1234567"),
                ("B4HUB_APNS_TEAM_ID", "TEAM123456"),
                ("B4HUB_APNS_PRIVATE_KEY", key),
            ]);
            let error = run(cli, &settings).await.unwrap_err();
            match &error {
                CliError::Config(e) => assert_eq!(e.name, "B4HUB_APNS_PRIVATE_KEY", "{key}"),
                other => panic!("expected a configuration error, got {other}"),
            }
            assert_eq!(error.exit_code(), 2);
            assert!(!error.to_string().contains(key), "{error}");
        }
    }

    #[test]
    fn debug_names_the_variables_but_prints_no_value() {
        let s = settings(&[
            ("B4HUB_SECRET_KEY", "c2VjcmV0LWtleS12YWx1ZQ"),
            (
                "B4HUB_APPLE_PRIVATE_KEY",
                "-----BEGIN PRIVATE KEY-----pem-body",
            ),
            ("DATABASE_URL", "postgres://app:hunter2@db/b4hub"),
        ]);
        let printed = format!("{s:?}");
        assert_eq!(
            printed,
            r#"Settings { vars: ["B4HUB_APPLE_PRIVATE_KEY", "B4HUB_SECRET_KEY", "DATABASE_URL"] }"#
        );
        for value in ["c2VjcmV0", "pem-body", "hunter2"] {
            assert!(!printed.contains(value), "{printed}");
            assert!(!format!("{s:#?}").contains(value));
        }
    }

    #[test]
    fn heartbeat_is_milliseconds_with_a_five_second_default() {
        assert_eq!(
            settings(&[]).heartbeat().unwrap(),
            Duration::from_millis(5000)
        );
        assert_eq!(
            settings(&[("B4HUB_HEARTBEAT_MS", "250")])
                .heartbeat()
                .unwrap(),
            Duration::from_millis(250)
        );
        for bad in ["0", "-1", "soon"] {
            assert!(settings(&[("B4HUB_HEARTBEAT_MS", bad)])
                .heartbeat()
                .is_err());
        }
    }

    #[test]
    fn maintenance_poll_is_milliseconds_with_a_five_second_default() {
        assert_eq!(
            settings(&[]).maintenance_poll().unwrap(),
            Duration::from_millis(5000)
        );
        assert_eq!(
            settings(&[("B4HUB_MAINTENANCE_POLL_MS", "250")])
                .maintenance_poll()
                .unwrap(),
            Duration::from_millis(250)
        );
        for bad in ["0", "-1", "soon"] {
            let error = settings(&[("B4HUB_MAINTENANCE_POLL_MS", bad)])
                .maintenance_poll()
                .unwrap_err();
            assert_eq!(error.name, "B4HUB_MAINTENANCE_POLL_MS", "{bad}");
        }
    }

    #[test]
    fn trust_proxy_reads_the_shared_flag() {
        assert!(!settings(&[]).trust_proxy().unwrap());
        assert!(!settings(&[("B4HUB_TRUST_X_FORWARDED_FOR", "0")])
            .trust_proxy()
            .unwrap());
        assert!(!settings(&[("B4HUB_TRUST_X_FORWARDED_FOR", "false")])
            .trust_proxy()
            .unwrap());
        assert!(settings(&[("B4HUB_TRUST_X_FORWARDED_FOR", "1")])
            .trust_proxy()
            .unwrap());
        assert!(settings(&[("B4HUB_TRUST_X_FORWARDED_FOR", "true")])
            .trust_proxy()
            .unwrap());
        let error = settings(&[("B4HUB_TRUST_X_FORWARDED_FOR", "yes")])
            .trust_proxy()
            .unwrap_err();
        assert_eq!(error.name, "B4HUB_TRUST_X_FORWARDED_FOR");
    }

    #[test]
    fn log_format_defaults_by_terminal_and_accepts_text_or_json() {
        assert_eq!(settings(&[]).log_format(true).unwrap(), LogFormat::Text);
        assert_eq!(settings(&[]).log_format(false).unwrap(), LogFormat::Json);
        assert_eq!(
            settings(&[("B4HUB_LOG_FORMAT", "text")])
                .log_format(false)
                .unwrap(),
            LogFormat::Text
        );
        assert_eq!(
            settings(&[("B4HUB_LOG_FORMAT", "json")])
                .log_format(true)
                .unwrap(),
            LogFormat::Json
        );
        let error = settings(&[("B4HUB_LOG_FORMAT", "yaml")])
            .log_format(true)
            .unwrap_err();
        assert_eq!(error.name, "B4HUB_LOG_FORMAT");
        assert!(!error.to_string().contains("yaml"));
    }

    #[test]
    fn retention_is_a_whole_number_of_days() {
        let days = |raw: &str| settings(&[("B4HUB_RETENTION_DAYS", raw)]).retention();
        assert_eq!(days("7").unwrap(), Duration::from_secs(7 * 86_400));
        for bad in ["0", "-3", "1.5", "thirty", "30d"] {
            let error = days(bad).unwrap_err();
            assert_eq!(error.name, "B4HUB_RETENTION_DAYS", "{bad}");
        }
        assert!(!days("thirty").unwrap_err().to_string().contains("thirty"));
    }

    #[tokio::test]
    async fn serve_with_a_bad_retention_is_a_configuration_error() {
        let cli = Cli::try_parse_from(["b4hub", "serve", "--bind", "127.0.0.1:0"]).unwrap();
        let settings = settings(&[
            ("DATABASE_URL", "postgres://b4hub_app:pw@127.0.0.1:1/none"),
            ("B4HUB_RETENTION_DAYS", "soon"),
        ]);
        let error = run(cli, &settings).await.unwrap_err();
        assert!(matches!(error, CliError::Config(_)), "{error}");
        assert_eq!(error.exit_code(), 2);
    }

    #[tokio::test]
    async fn serve_without_the_sign_in_settings_is_a_configuration_error() {
        let cli = Cli::try_parse_from(["b4hub", "serve", "--bind", "127.0.0.1:0"]).unwrap();
        let bare = settings(&[("DATABASE_URL", "postgres://b4hub_app:pw@127.0.0.1:1/none")]);
        let error = run(cli, &bare).await.unwrap_err();
        match &error {
            CliError::Config(e) => assert_eq!(e.name, "B4HUB_WEBAUTHN_RP_ID"),
            other => panic!("expected a configuration error, got {other}"),
        }
        assert_eq!(error.exit_code(), 2);

        let cli = Cli::try_parse_from(["b4hub", "serve", "--bind", "127.0.0.1:0"]).unwrap();
        let short_key = settings(&[
            ("DATABASE_URL", "postgres://b4hub_app:pw@127.0.0.1:1/none"),
            ("B4HUB_WEBAUTHN_RP_ID", "local.b4.run"),
            ("B4HUB_SECRET_KEY", "dG9vIHNob3J0"),
        ]);
        let error = run(cli, &short_key).await.unwrap_err();
        assert!(matches!(&error, CliError::Config(e) if e.name == "B4HUB_SECRET_KEY"));
        assert!(!error.to_string().contains("dG9vIHNob3J0"));
    }

    #[test]
    fn malformed_settings_name_themselves_and_not_their_value() {
        let e = settings(&[("B4HUB_PORT", "eighty")]).port().unwrap_err();
        assert_eq!(e.name, "B4HUB_PORT");
        assert!(!e.to_string().contains("eighty"));
        assert_eq!(
            settings(&[("B4HUB_PORT", "0")]).port().unwrap_err().name,
            "B4HUB_PORT"
        );
        assert_eq!(
            settings(&[("B4HUB_SHUTDOWN_WAIT_MS", "-1")])
                .shutdown_wait()
                .unwrap_err()
                .name,
            "B4HUB_SHUTDOWN_WAIT_MS"
        );
        assert_eq!(
            settings(&[("B4HUB_PUBLIC_URL", "ftp://hub")])
                .public_url()
                .unwrap_err()
                .name,
            "B4HUB_PUBLIC_URL"
        );
        assert_eq!(
            settings(&[("B4HUB_LOG", "info,=bad[")])
                .log_filter()
                .unwrap_err()
                .name,
            "B4HUB_LOG"
        );
    }

    #[test]
    fn database_urls_are_required_validated_and_never_echoed() {
        let missing = settings(&[]).database_url().unwrap_err();
        assert_eq!(missing.name, "DATABASE_URL");

        let bad = settings(&[("DATABASE_ADMIN_URL", "mysql://root:hunter2@host/db")])
            .admin_url()
            .unwrap_err();
        assert_eq!(bad.name, "DATABASE_ADMIN_URL");
        assert!(!bad.to_string().contains("hunter2"));

        let both = settings(&[
            ("DATABASE_URL", "postgres://h/d"),
            ("DATABASE_URL_FILE", "/x"),
        ])
        .database_url()
        .unwrap_err();
        assert!(both.reason.contains("both set"));
    }

    #[test]
    fn url_file_variant_is_read_and_trimmed() {
        let dir = std::env::temp_dir().join(format!("b4hub-cli-{}", b4hub_core::ids::new_uuid()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("url");
        std::fs::write(&path, "postgres://b4hub_app:pw@db/b4hub\n").unwrap();
        let s = settings(&[("DATABASE_URL_FILE", path.to_str().unwrap())]);
        assert_eq!(
            s.database_url().unwrap(),
            "postgres://b4hub_app:pw@db/b4hub"
        );

        let missing = settings(&[("DATABASE_URL_FILE", dir.join("nope").to_str().unwrap())])
            .database_url()
            .unwrap_err();
        assert_eq!(missing.name, "DATABASE_URL_FILE");
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn secret_value_reads_the_variable_or_its_file() {
        let dir = std::env::temp_dir().join(format!("b4hub-cli-{}", b4hub_core::ids::new_uuid()));
        std::fs::create_dir_all(&dir).unwrap();
        let write = |name: &str, contents: &str| {
            let path = dir.join(name);
            std::fs::write(&path, contents).unwrap();
            path.to_str().unwrap().to_string()
        };

        assert_eq!(settings(&[]).secret_value("X").unwrap(), None);
        assert!(!settings(&[]).secret_is_set("X"));
        assert_eq!(
            settings(&[("X", " as is\n")]).secret_value("X").unwrap(),
            Some(" as is\n".to_string()),
            "the variable is never trimmed"
        );

        for (contents, want) in [
            ("v", "v"),
            ("v\n", "v"),
            ("v\r\n", "v"),
            ("a\nb\n", "a\nb"),
            (" v \n", " v "),
        ] {
            let path = write("f", contents);
            let s = settings(&[("X_FILE", &path)]);
            assert!(s.secret_is_set("X"));
            assert_eq!(s.secret_value("X").unwrap().as_deref(), Some(want));
        }

        let path = write("g", "v");
        let both = settings(&[("X", "v"), ("X_FILE", &path)])
            .secret_value("X")
            .unwrap_err();
        let text = both.to_string();
        assert!(text.contains("X") && text.contains("X_FILE") && text.contains("both set"));

        let missing = settings(&[("X_FILE", dir.join("nope").to_str().unwrap())])
            .secret_value("X")
            .unwrap_err();
        assert_eq!(missing.name, "X_FILE");
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn provisioning_url_must_be_b4hub_app_with_a_password() {
        let ok = settings(&[("DATABASE_URL", "postgres://b4hub_app:pw@db/b4hub")]);
        assert!(ok.provisioning_url().is_ok());

        for url in [
            "postgres://postgres:hunter2@db/b4hub",
            "postgres://b4hub_app@db/b4hub",
            "postgres://b4hub_app:@db/b4hub",
            "postgres://b4hub_app:p%C3%A9@db/b4hub",
        ] {
            let error = settings(&[("DATABASE_URL", url)])
                .provisioning_url()
                .unwrap_err();
            assert_eq!(error.name, "DATABASE_URL", "{url}");
            assert!(!error.to_string().contains("hunter2"));
        }
    }

    #[tokio::test]
    async fn migrate_with_a_bad_app_url_is_a_configuration_error_before_any_connection() {
        let cli = Cli::try_parse_from(["b4hub", "migrate"]).unwrap();
        let settings = settings(&[
            ("DATABASE_ADMIN_URL", "postgres://admin@127.0.0.1:1/none"),
            (
                "DATABASE_URL",
                "postgres://postgres:hunter2@127.0.0.1:1/none",
            ),
        ]);
        let error = run(cli, &settings).await.unwrap_err();
        assert!(matches!(error, CliError::Config(_)), "{error}");
        assert_eq!(error.exit_code(), 2);
        assert!(!error.to_string().contains("hunter2"));
    }

    #[test]
    fn config_errors_exit_2_and_everything_else_1() {
        let config = CliError::from(ConfigError::new("X", "bad"));
        assert_eq!(config.exit_code(), 2);
        let io = CliError::from(std::io::Error::other("boom"));
        assert_eq!(io.exit_code(), 1);
    }

    #[test]
    fn seed_arguments_are_validated() {
        assert!(parse_slug("acme-1").is_ok());
        assert!(parse_slug("Acme").is_err());
        assert!(parse_slug("-acme").is_err());
        assert!(parse_slug("").is_err());
        assert!(parse_email("brian@example.com").is_ok());
        assert!(parse_email("brian").is_err());
        assert!(parse_non_empty("  ").is_err());
    }

    #[test]
    fn entitlement_arguments_are_validated() {
        let parses = |line: &str| {
            Cli::try_parse_from(["b4hub"].into_iter().chain(line.split_whitespace())).is_ok()
        };
        let assign = "entitlements assign --org o --key storage.retainedBytes";
        let set = "entitlements defaults set --key storage.retainedBytes";
        // Both write paths take the same values.
        for command in [assign, set] {
            for good in ["unlimited", "0", "1", "9223372036854775807"] {
                assert!(parses(&format!("{command} --value {good}")), "{good}");
            }
            for bad in ["-1", "+1", "1.5", "9223372036854775808", "Unlimited", "5GB"] {
                assert!(!parses(&format!("{command} --value={bad}")), "{bad}");
            }
            assert!(!parses(&format!("{command} --value -1")));
            assert!(!parses(command));
        }
        for line in [
            "entitlements assign --org o --key nope.x --value 1",
            "entitlements defaults set --key nope.x --value 1",
            "entitlements defaults clear --key=",
            "entitlements remove --org o --key=",
            "entitlements assign --key storage.retainedBytes --value 1",
            "entitlements remove --key storage.retainedBytes",
            "entitlements show --org o",
            "usage show --org o",
        ] {
            assert!(!parses(line), "{line}");
        }
        // What a later build no longer knows can still be cleared.
        for line in [
            "entitlements defaults clear --key nope.x",
            "entitlements remove --org o --key nope.x",
        ] {
            assert!(parses(line), "{line}");
        }
        for (days, ok) in [("0", false), ("1", true), ("36500", true), ("36501", false)] {
            assert_eq!(
                parses(&format!("{assign} --value 1 --expires-in-days {days}")),
                ok,
                "{days}"
            );
        }
        assert!(parses(&format!("{assign} --value 1 --note trial")));
        assert!(!parses(&format!("{assign} --value 1 --note=")));
        assert!(parses("usage top"));
        assert!(parses("usage top --limit 1"));
        assert!(!parses("usage top --limit 0"));
        assert!(parses("usage recount"));
    }

    #[test]
    fn window_arguments_are_validated() {
        let parses = |line: &str| {
            Cli::try_parse_from(["b4hub"].into_iter().chain(line.split_whitespace())).is_ok()
        };
        for line in [
            "window show --org o --user ada",
            "window show --org o --user ada --thread thread-1",
            "window recompute",
            "window recompute --org o",
        ] {
            assert!(parses(line), "{line}");
        }
        for line in [
            "window",
            "window show",
            "window show --org o",
            "window show --user ada",
            "window show --org O --user ada",
            "window show --org o --user ada --thread=",
            "window recompute --org O",
            "window recompute --user ada",
        ] {
            assert!(!parses(line), "{line}");
        }
    }
}
