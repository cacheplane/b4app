//! The `entitlements` and `usage` operator commands. Nothing else writes assignments or defaults,
//! so this is where an operator's input is checked.

use std::time::Duration;

use b4hub_core::entitlements::{spec, Allowance, Source, KEYS};
use b4hub_db::accounts::{account_summary, Principal};
use b4hub_db::entitlements::{self, Assignment};
use b4hub_db::orgs::{self, OrgChoice};
use b4hub_db::{usage, Db};
use clap::{Args, Subcommand};
use uuid::Uuid;

use super::{parse_non_empty, parse_slug, CliError, ConfigError, SECONDS_PER_DAY};

#[derive(Debug, Subcommand)]
pub enum EntitlementsAction {
    /// The values that apply where no assignment does.
    Defaults {
        #[command(subcommand)]
        action: DefaultsAction,
    },
    /// Give a user, or a whole org, a value for an entitlement, replacing the one it has.
    Assign(AssignArgs),
    /// Remove the assignment of an entitlement from a user, or from a whole org.
    Remove(RemoveArgs),
    /// Print what applies to a user and where it comes from, then the stored assignments.
    Show(AccountArgs),
}

#[derive(Debug, Subcommand)]
pub enum DefaultsAction {
    /// Print the value of every entitlement for an account with no assignment.
    Show,
    /// Set the hub's default for an entitlement.
    Set {
        /// Entitlement key.
        #[arg(long, value_parser = parse_key)]
        key: &'static str,
        /// A whole number, or `unlimited`.
        #[arg(long, value_parser = parse_allowance)]
        value: Allowance,
    },
    /// Remove the hub's default for an entitlement.
    Clear {
        /// Entitlement key; it may be one this build does not know.
        #[arg(long, value_parser = parse_non_empty)]
        key: String,
    },
}

#[derive(Debug, Args)]
pub struct AssignArgs {
    /// Org slug.
    #[arg(long, value_parser = parse_slug)]
    pub org: String,
    /// Username in the org; the whole org when omitted.
    #[arg(long, value_parser = parse_non_empty)]
    pub user: Option<String>,
    /// Entitlement key.
    #[arg(long, value_parser = parse_key)]
    pub key: &'static str,
    /// A whole number, or `unlimited`.
    #[arg(long, value_parser = parse_allowance)]
    pub value: Allowance,
    /// Days until the assignment stops applying; never when omitted.
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..=36_500))]
    pub expires_in_days: Option<u32>,
    /// Why, for the next operator; `show` prints it.
    #[arg(long, value_parser = parse_non_empty)]
    pub note: Option<String>,
}

#[derive(Debug, Args)]
pub struct RemoveArgs {
    /// Org slug.
    #[arg(long, value_parser = parse_slug)]
    pub org: String,
    /// Username in the org; the whole org when omitted.
    #[arg(long, value_parser = parse_non_empty)]
    pub user: Option<String>,
    /// Entitlement key; it may be one this build does not know.
    #[arg(long, value_parser = parse_non_empty)]
    pub key: String,
}

#[derive(Debug, Args)]
pub struct AccountArgs {
    /// Org slug.
    #[arg(long, value_parser = parse_slug)]
    pub org: String,
    /// Username in the org.
    #[arg(long, value_parser = parse_non_empty)]
    pub user: String,
}

#[derive(Debug, Subcommand)]
pub enum UsageAction {
    /// Print the bytes stored for a user and when they were last recounted.
    Show(AccountArgs),
    /// Print the users with the most stored bytes, largest first.
    Top {
        /// How many users to print.
        #[arg(long, default_value_t = 20, value_parser = clap::value_parser!(u32).range(1..))]
        limit: u32,
    },
    /// Recompute stored bytes from the rows and print every number that was wrong.
    Recount {
        /// Org slug; every org when omitted.
        #[arg(long, value_parser = parse_slug)]
        org: Option<String>,
    },
}

fn parse_key(value: &str) -> Result<&'static str, String> {
    spec(value)
        .map(|spec| spec.key)
        .ok_or_else(|| format!("must be one of {}", KEYS.map(|spec| spec.key).join(", ")))
}

/// `unlimited`, or a limit that both an assignment's `bigint` and a default can hold.
fn parse_allowance(value: &str) -> Result<Allowance, String> {
    if value == "unlimited" {
        return Ok(Allowance::Unlimited);
    }
    value
        .parse::<u64>()
        .ok()
        // `parse` also takes a leading `+`.
        .filter(|limit| i64::try_from(*limit).is_ok() && !value.starts_with('+'))
        .map(Allowance::Limit)
        .ok_or_else(|| {
            format!(
                "must be `unlimited` or a whole number from 0 to {}",
                i64::MAX
            )
        })
}

/// Runs an `entitlements` command and returns the text it prints.
pub async fn run_entitlements(action: EntitlementsAction, db: &Db) -> Result<String, CliError> {
    match action {
        EntitlementsAction::Defaults { action } => run_defaults(action, db).await,
        EntitlementsAction::Assign(args) => {
            let (org_id, user_id) = subject(db, &args.org, args.user.as_deref()).await?;
            let expires_in = args
                .expires_in_days
                .map(|days| Duration::from_secs(u64::from(days) * SECONDS_PER_DAY));
            entitlements::assign(
                db,
                org_id,
                user_id,
                args.key,
                args.value,
                expires_in,
                args.note.as_deref(),
            )
            .await?;
            Ok(format!(
                "assigned {} {} to {}{}",
                args.key,
                describe_allowance(args.value),
                describe_subject(&args.org, args.user.as_deref()),
                args.expires_in_days
                    .map(|days| format!(", expiring in {days} days"))
                    .unwrap_or_default()
            ))
        }
        EntitlementsAction::Remove(args) => {
            let (org_id, user_id) = subject(db, &args.org, args.user.as_deref()).await?;
            let whom = describe_subject(&args.org, args.user.as_deref());
            Ok(
                if entitlements::remove(db, org_id, user_id, &args.key).await? {
                    format!("removed the assignment of {} from {whom}", args.key)
                } else {
                    format!("no assignment of {} for {whom}", args.key)
                },
            )
        }
        EntitlementsAction::Show(args) => {
            let (org_id, user_id) = account(db, &args).await?;
            let mut lines: Vec<String> = entitlements::effective(db, org_id, user_id)
                .await?
                .iter()
                .map(|e| describe_value(e.key, e.allowance, e.source))
                .collect();
            let assignments = entitlements::list(db, org_id, user_id).await?;
            if assignments.is_empty() {
                lines.push("no assignments".to_string());
            }
            lines.extend(assignments.iter().map(describe_assignment));
            Ok(lines.join("\n"))
        }
    }
}

async fn run_defaults(action: DefaultsAction, db: &Db) -> Result<String, CliError> {
    match action {
        DefaultsAction::Show => {
            let defaults = entitlements::defaults(db).await?;
            let lines = KEYS.map(|spec| match defaults.get(spec.key) {
                Some(value) => describe_value(spec.key, *value, Source::Default),
                None => describe_value(spec.key, spec.fallback, Source::Fallback),
            });
            Ok(lines.join("\n"))
        }
        DefaultsAction::Set { key, value } => {
            entitlements::set_default(db, key, Some(value)).await?;
            Ok(format!("default {key} {}", describe_allowance(value)))
        }
        DefaultsAction::Clear { key } => {
            entitlements::set_default(db, &key, None).await?;
            Ok(format!("cleared the default of {key}"))
        }
    }
}

/// Runs a `usage` command and returns the text it prints.
pub async fn run_usage(action: UsageAction, db: &Db) -> Result<String, CliError> {
    match action {
        UsageAction::Show(args) => {
            let (org_id, user_id) = account(db, &args).await?;
            let usage = usage::usage(db, org_id, user_id).await?;
            Ok(format!(
                "storedBytes {}\nrecountedAt {}",
                usage.stored_bytes,
                usage.recounted_at.as_deref().unwrap_or("never")
            ))
        }
        UsageAction::Top { limit } => {
            let limit = usize::try_from(limit).unwrap_or(usize::MAX);
            let lines: Vec<String> = usage::largest(db, limit)
                .await?
                .iter()
                .map(|user| format!("{} {} {}", user.org_slug, user.username, user.stored_bytes))
                .collect();
            if lines.is_empty() {
                return Ok("no stored bytes recorded".to_string());
            }
            Ok(lines.join("\n"))
        }
        UsageAction::Recount { org } => recount(db, org).await,
    }
}

/// Recounts one org, or all of them. An org that fails gets a line and the rest still run; the
/// report then comes back in [`CliError::RecountIncomplete`].
async fn recount(db: &Db, org: Option<String>) -> Result<String, CliError> {
    let orgs = match org {
        Some(slug) => vec![(find_org(db, &slug).await?, slug)],
        None => orgs::list(db).await?,
    };
    let total = orgs.len();
    let (mut lines, mut corrected, mut failed) = (Vec::new(), 0, 0);
    for (org_id, slug) in orgs {
        let drifts = match usage::recount(db, org_id).await {
            Ok(drifts) => drifts,
            Err(error) => {
                failed += 1;
                lines.push(format!("failed {slug}: {error}"));
                continue;
            }
        };
        corrected += drifts.len();
        for drift in drifts {
            let user = username(db, org_id, drift.user_id).await;
            lines.push(format!(
                "corrected {slug} {user} from {} to {}",
                drift.recorded, drift.actual
            ));
        }
    }
    lines.push(format!("{corrected} corrected"));
    let report = lines.join("\n");
    if failed > 0 {
        return Err(CliError::RecountIncomplete {
            failed,
            total,
            report,
        });
    }
    Ok(report)
}

/// The user's name for a report, or the id when the name cannot be read: what the report says is
/// already stored, so that must not lose it.
pub(super) async fn username(db: &Db, org_id: Uuid, user_id: Uuid) -> String {
    match account_summary(db, Principal { org_id, user_id }).await {
        Ok(Some(account)) => account.username,
        _ => user_id.to_string(),
    }
}

pub(super) async fn find_org(db: &Db, slug: &str) -> Result<Uuid, CliError> {
    match orgs::resolve_org(db, Some(slug)).await? {
        OrgChoice::Found(id) => Ok(id),
        _ => Err(ConfigError::new("--org", format!("no org has the slug {slug}")).into()),
    }
}

async fn find_user(db: &Db, org_id: Uuid, slug: &str, username: &str) -> Result<Uuid, CliError> {
    let reason = || format!("no user {username} in org {slug}");
    Ok(orgs::find_user(db, org_id, username)
        .await?
        .ok_or_else(|| ConfigError::new("--user", reason()))?)
}

pub(super) async fn account(db: &Db, args: &AccountArgs) -> Result<(Uuid, Uuid), CliError> {
    let org_id = find_org(db, &args.org).await?;
    let user_id = find_user(db, org_id, &args.org, &args.user).await?;
    Ok((org_id, user_id))
}

/// Whom an assignment is for: the org, and the user in it when one is named.
async fn subject(
    db: &Db,
    slug: &str,
    username: Option<&str>,
) -> Result<(Uuid, Option<Uuid>), CliError> {
    let org_id = find_org(db, slug).await?;
    let user_id = match username {
        Some(username) => Some(find_user(db, org_id, slug, username).await?),
        None => None,
    };
    Ok((org_id, user_id))
}

fn describe_subject(slug: &str, username: Option<&str>) -> String {
    match username {
        Some(username) => format!("user {username} in org {slug}"),
        None => format!("org {slug}"),
    }
}

pub(super) fn describe_allowance(value: Allowance) -> String {
    match value {
        Allowance::Unlimited => "unlimited".to_string(),
        Allowance::Limit(limit) => limit.to_string(),
    }
}

pub(super) fn describe_value(key: &str, value: Allowance, source: Source) -> String {
    let source = match source {
        Source::User => "user",
        Source::Org => "org",
        Source::Default => "default",
        Source::Fallback => "fallback",
    };
    format!("{key} {} {source}", describe_allowance(value))
}

fn describe_assignment(assignment: &Assignment) -> String {
    let source = match assignment.subject_user {
        Some(_) => Source::User,
        None => Source::Org,
    };
    let mut line = format!(
        "assignment {}",
        describe_value(&assignment.key, assignment.value, source)
    );
    if let Some(at) = &assignment.expires_at {
        let verb = if assignment.expired {
            "expired"
        } else {
            "expires"
        };
        line.push_str(&format!(" {verb} {at}"));
    }
    if let Some(note) = &assignment.note {
        line.push_str(&format!(" note: {}", on_one_line(note)));
    }
    line
}

/// `text` with its control characters escaped, so a line break in it cannot start another line.
pub(super) fn on_one_line(text: &str) -> String {
    text.chars()
        .map(|c| match c.is_control() {
            true => c.escape_default().to_string(),
            false => c.to_string(),
        })
        .collect()
}
