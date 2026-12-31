//! The `entitlements` and `usage` operator commands. Nothing else writes assignments or defaults,
//! so this is where an operator's input is checked.

use std::time::Duration;

use b4hub_core::entitlements::{
    spec, Allowance, Source, HISTORY_SERVED_BYTES, HISTORY_SERVED_DAYS, KEYS,
};
use b4hub_db::accounts::{account_summary, Principal};
use b4hub_db::entitlements::{self, Assignment};
use b4hub_db::operator::Subject;
use b4hub_db::orgs::{self, OrgChoice};
use b4hub_db::{usage, Db};
use clap::{Args, Subcommand};
use serde_json::{json, Value};
use uuid::Uuid;

use super::operator::{record_action, Operator};
use super::{parse_non_empty, parse_slug, CliError, ConfigError, Report, SECONDS_PER_DAY};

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

/// Whether the value limits what is served by the recorded activity and sizes of transcripts, which
/// an org has in full only once it is measured.
fn needs_measurement(key: &str, value: Allowance) -> bool {
    matches!(key, HISTORY_SERVED_DAYS | HISTORY_SERVED_BYTES)
        && matches!(value, Allowance::Limit(_))
}

/// Runs an `entitlements` command and returns what it prints. The commands that change something
/// need an `operator` and record the change under that name; the others ignore it.
pub async fn run_entitlements(
    action: EntitlementsAction,
    db: &Db,
    operator: Option<&Operator>,
) -> Result<Report, CliError> {
    match action {
        EntitlementsAction::Defaults { action } => run_defaults(action, db, operator).await,
        EntitlementsAction::Assign(args) => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            let (org_id, user_id) = subject(db, &args.org, args.user.as_deref()).await?;
            if needs_measurement(args.key, args.value) && !orgs::is_measured(db, org_id).await? {
                let org = &args.org;
                return Err(CliError::NotMeasured(format!(
                    "org {org} has not been measured: \
                     run `b4hub window recompute --org {org}` first"
                )));
            }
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
            let mut detail = json!({ "key": args.key, "value": allowance_json(args.value) });
            if let Some(days) = args.expires_in_days {
                detail["expiresInDays"] = json!(days);
            }
            if let Some(note) = &args.note {
                detail["note"] = json!(note);
            }
            let whom = recorded_subject(org_id, &args.org, user_id, args.user.as_deref());
            record_action(db, operator, "entitlements.assign", &whom, detail).await?;
            Ok(Report {
                text: format!(
                    "assigned {} {} to {}{}",
                    args.key,
                    describe_allowance(args.value),
                    describe_subject(&args.org, args.user.as_deref()),
                    args.expires_in_days
                        .map(|days| format!(", expiring in {days} days"))
                        .unwrap_or_default()
                ),
                json: json!({
                    "changed": true,
                    "org": args.org,
                    "username": args.user,
                    "key": args.key,
                    "value": allowance_json(args.value),
                    "expiresInDays": args.expires_in_days,
                    "note": args.note,
                }),
            })
        }
        EntitlementsAction::Remove(args) => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            let (org_id, user_id) = subject(db, &args.org, args.user.as_deref()).await?;
            let whom = describe_subject(&args.org, args.user.as_deref());
            let removed = entitlements::remove(db, org_id, user_id, &args.key).await?;
            if removed {
                let subject = recorded_subject(org_id, &args.org, user_id, args.user.as_deref());
                let detail = json!({ "key": args.key });
                record_action(db, operator, "entitlements.remove", &subject, detail).await?;
            }
            Ok(Report {
                text: if removed {
                    format!("removed the assignment of {} from {whom}", args.key)
                } else {
                    format!("no assignment of {} for {whom}", args.key)
                },
                json: json!({
                    "changed": removed,
                    "org": args.org,
                    "username": args.user,
                    "key": args.key,
                }),
            })
        }
        EntitlementsAction::Show(args) => {
            let (org_id, user_id) = account(db, &args).await?;
            let effective = entitlements::effective(db, org_id, user_id).await?;
            let mut lines: Vec<String> = effective
                .iter()
                .map(|e| describe_value(e.key, e.allowance, e.source))
                .collect();
            let assignments = entitlements::list(db, org_id, user_id).await?;
            if assignments.is_empty() {
                lines.push("no assignments".to_string());
            }
            lines.extend(assignments.iter().map(describe_assignment));
            Ok(Report {
                text: lines.join("\n"),
                json: json!({
                    "org": args.org,
                    "username": args.user,
                    "entitlements": effective
                        .iter()
                        .map(|e| value_json(e.key, e.allowance, e.source))
                        .collect::<Vec<_>>(),
                    "assignments": assignments.iter().map(assignment_json).collect::<Vec<_>>(),
                }),
            })
        }
    }
}

/// `1 org`, `2 orgs`.
pub(super) fn counted(n: usize, noun: &str) -> String {
    let plural = if n == 1 { "" } else { "s" };
    format!("{n} {noun}{plural}")
}

async fn run_defaults(
    action: DefaultsAction,
    db: &Db,
    operator: Option<&Operator>,
) -> Result<Report, CliError> {
    // A default is the hub's, not any account's.
    let hub = Subject::default();
    match action {
        DefaultsAction::Show => {
            let defaults = entitlements::defaults(db).await?;
            let values = KEYS.map(|spec| match defaults.get(spec.key) {
                Some(value) => (spec.key, *value, Source::Default),
                None => (spec.key, spec.fallback, Source::Fallback),
            });
            Ok(Report {
                text: values
                    .map(|(key, value, source)| describe_value(key, value, source))
                    .join("\n"),
                json: json!({
                    "defaults": values.map(|(key, value, source)| value_json(key, value, source)),
                }),
            })
        }
        DefaultsAction::Set { key, value } => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            if needs_measurement(key, value) {
                let unmeasured = orgs::unmeasured(db).await?.len();
                if unmeasured > 0 {
                    let have = if unmeasured == 1 { "has" } else { "have" };
                    return Err(CliError::NotMeasured(format!(
                        "{} {have} not been measured: run `b4hub window recompute` first",
                        counted(unmeasured, "org")
                    )));
                }
            }
            entitlements::set_default(db, key, Some(value)).await?;
            let detail = json!({ "key": key, "value": allowance_json(value) });
            record_action(db, operator, "entitlements.defaults.set", &hub, detail).await?;
            Ok(Report {
                text: format!("default {key} {}", describe_allowance(value)),
                json: json!({ "changed": true, "key": key, "value": allowance_json(value) }),
            })
        }
        DefaultsAction::Clear { key } => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            let cleared = entitlements::set_default(db, &key, None).await?;
            if cleared {
                let detail = json!({ "key": key });
                record_action(db, operator, "entitlements.defaults.clear", &hub, detail).await?;
            }
            Ok(Report {
                text: if cleared {
                    format!("cleared the default of {key}")
                } else {
                    format!("no default was set for {key}")
                },
                json: json!({ "changed": cleared, "key": key }),
            })
        }
    }
}

/// Runs a `usage` command and returns what it prints.
pub async fn run_usage(action: UsageAction, db: &Db) -> Result<Report, CliError> {
    match action {
        UsageAction::Show(args) => {
            let (org_id, user_id) = account(db, &args).await?;
            let usage = usage::usage(db, org_id, user_id).await?;
            Ok(Report {
                text: format!(
                    "storedBytes {}\nrecountedAt {}",
                    usage.stored_bytes,
                    usage.recounted_at.as_deref().unwrap_or("never")
                ),
                json: json!({
                    "org": args.org,
                    "username": args.user,
                    "storedBytes": usage.stored_bytes,
                    "recountedAt": usage.recounted_at,
                }),
            })
        }
        UsageAction::Top { limit } => {
            let limit = usize::try_from(limit).unwrap_or(usize::MAX);
            let largest = usage::largest(db, limit).await?;
            let lines: Vec<String> = largest
                .iter()
                .map(|user| format!("{} {} {}", user.org_slug, user.username, user.stored_bytes))
                .collect();
            let users: Vec<Value> = largest
                .iter()
                .map(|user| {
                    json!({
                        "org": user.org_slug,
                        "username": user.username,
                        "storedBytes": user.stored_bytes,
                    })
                })
                .collect();
            Ok(Report {
                text: if lines.is_empty() {
                    "no stored bytes recorded".to_string()
                } else {
                    lines.join("\n")
                },
                json: json!({ "users": users }),
            })
        }
        UsageAction::Recount { org } => recount(db, org).await,
    }
}

/// Recounts one org, or all of them. An org that fails gets a line and the rest still run; the
/// report then comes back in [`CliError::RecountIncomplete`].
async fn recount(db: &Db, org: Option<String>) -> Result<Report, CliError> {
    let orgs = match org {
        Some(slug) => vec![(find_org(db, &slug).await?, slug)],
        None => orgs::list(db).await?,
    };
    let total = orgs.len();
    let (mut lines, mut corrections, mut failures) = (Vec::new(), Vec::new(), Vec::new());
    for (org_id, slug) in orgs {
        let drifts = match usage::recount(db, org_id).await {
            Ok(drifts) => drifts,
            Err(error) => {
                lines.push(format!("failed {slug}: {error}"));
                failures.push(json!({ "org": slug, "error": error.to_string() }));
                continue;
            }
        };
        for drift in drifts {
            let user = username(db, org_id, drift.user_id).await;
            lines.push(format!(
                "corrected {slug} {user} from {} to {}",
                drift.recorded, drift.actual
            ));
            corrections.push(json!({
                "org": slug,
                "username": user,
                "recordedBytes": drift.recorded,
                "actualBytes": drift.actual,
            }));
        }
    }
    lines.push(format!("{} corrected", corrections.len()));
    let failed = failures.len();
    let report = Report {
        text: lines.join("\n"),
        json: json!({
            "changed": !corrections.is_empty(),
            "corrections": corrections,
            "failures": failures,
        }),
    };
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
    orgs::find_user(db, org_id, username)
        .await?
        .ok_or_else(|| unknown_user(slug, username))
}

pub(super) fn unknown_user(slug: &str, username: &str) -> CliError {
    ConfigError::new("--user", format!("no user {username} in org {slug}")).into()
}

pub(super) async fn account(db: &Db, args: &AccountArgs) -> Result<(Uuid, Uuid), CliError> {
    let org_id = find_org(db, &args.org).await?;
    let user_id = find_user(db, org_id, &args.org, &args.user).await?;
    Ok((org_id, user_id))
}

/// Whom an assignment is for: the org, and the user in it when one is named.
pub(super) async fn subject(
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

/// The same, as the operator record keeps it.
pub(super) fn recorded_subject(
    org_id: Uuid,
    slug: &str,
    user_id: Option<Uuid>,
    username: Option<&str>,
) -> Subject {
    Subject {
        org_id: Some(org_id),
        org_slug: Some(slug.to_string()),
        user_id,
        username: username.map(str::to_string),
    }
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

/// A number, or the string `unlimited`.
fn allowance_json(value: Allowance) -> Value {
    match value {
        Allowance::Unlimited => json!("unlimited"),
        Allowance::Limit(limit) => json!(limit),
    }
}

fn source_name(source: Source) -> &'static str {
    match source {
        Source::User => "user",
        Source::Org => "org",
        Source::Default => "default",
        Source::Fallback => "fallback",
    }
}

pub(super) fn describe_value(key: &str, value: Allowance, source: Source) -> String {
    format!(
        "{key} {} {}",
        describe_allowance(value),
        source_name(source)
    )
}

pub(super) fn value_json(key: &str, value: Allowance, source: Source) -> Value {
    json!({ "key": key, "value": allowance_json(value), "source": source_name(source) })
}

fn assignment_source(assignment: &Assignment) -> Source {
    match assignment.subject_user {
        Some(_) => Source::User,
        None => Source::Org,
    }
}

fn assignment_json(assignment: &Assignment) -> Value {
    json!({
        "key": assignment.key,
        "value": allowance_json(assignment.value),
        "source": source_name(assignment_source(assignment)),
        "expiresAt": assignment.expires_at,
        "expired": assignment.expired,
        "note": assignment.note,
    })
}

fn describe_assignment(assignment: &Assignment) -> String {
    let source = assignment_source(assignment);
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
