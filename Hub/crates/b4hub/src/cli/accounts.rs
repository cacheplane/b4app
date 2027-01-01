//! The `accounts` operator commands: which accounts exist, which one a person means, and what the
//! hub holds for it. No output carries a credential, only that a way to sign in exists.

use b4hub_db::accounts::{self, IdentitySummary, Principal, Suspension};
use b4hub_db::directory::{self, Account};
use b4hub_db::usage::{self, ProjectTotals};
use b4hub_db::{devices, entitlements, orgs, Db};
use clap::builder::RangedU64ValueParser;
use clap::Subcommand;
use serde_json::{json, Value};
use uuid::Uuid;

use super::devices::{describe_device, device_json, recheck_links};
use super::entitlements::{
    account, counted, describe_value, find_org, on_one_line, recorded_subject, subject,
    unknown_user, value_json, AccountArgs,
};
use super::operator::{record_action, Operator};
use super::{parse_non_empty, parse_slug, CliError, ConfigError, Report};
use crate::deletion::{delete_account, AppleAccess};

/// The most accounts `find` prints.
const FIND_LIMIT: usize = 50;

#[derive(Debug, Subcommand)]
pub enum AccountsAction {
    /// Print the accounts, newest first.
    List {
        /// Org slug; every org when omitted.
        #[arg(long, value_parser = parse_slug)]
        org: Option<String>,
        /// How many accounts to print.
        #[arg(long, default_value_t = 50,
              value_parser = RangedU64ValueParser::<usize>::new().range(1..))]
        limit: usize,
    },
    /// Print the accounts a text identifies, newest first, at most 50.
    Find {
        /// Part of an email address, username, display name, org slug or name, or device name, in
        /// any case; or the whole id of a user, org or device.
        #[arg(value_parser = parse_non_empty)]
        text: String,
    },
    /// Print an account: its sign-in methods, devices, usage, entitlements, and any suspension.
    Show(AccountArgs),
    /// End every session of an account. Its devices stay enrolled and can sign in again.
    SignOut(AccountArgs),
    /// Suspend an account, or a whole org: every request is refused and open links are closed.
    /// Nothing is deleted, and its devices work again once it is resumed.
    Suspend {
        /// Org slug.
        #[arg(long, value_parser = parse_slug)]
        org: String,
        /// Username in the org; the whole org when omitted.
        #[arg(long, value_parser = parse_non_empty)]
        user: Option<String>,
        /// Why, for the next operator; `show` and `operator log` print it.
        #[arg(long, value_parser = parse_non_empty)]
        reason: String,
    },
    /// Lift the suspension of an account, or of a whole org. An account stays suspended while
    /// either its own suspension or its org's is left.
    Resume {
        /// Org slug.
        #[arg(long, value_parser = parse_slug)]
        org: String,
        /// Username in the org; the org's own suspension when omitted.
        #[arg(long, value_parser = parse_non_empty)]
        user: Option<String>,
    },
    /// Delete an account and everything the hub holds for it, for good, once its Apple sign-in is
    /// revoked at Apple. Only the owner of a personal org can be deleted; the org goes too. Needs
    /// B4HUB_SECRET_KEY and, for an account that signed in with Apple, the B4HUB_APPLE_* settings
    /// `serve` has.
    Delete {
        /// Org slug.
        #[arg(long, value_parser = parse_slug)]
        org: String,
        /// Username in the org.
        #[arg(long, value_parser = parse_non_empty)]
        user: String,
        /// The username again.
        #[arg(long, value_parser = parse_non_empty)]
        confirm: String,
    },
}

/// Runs an `accounts` command and returns what it prints. The commands that change something need
/// an `operator` and record the change under that name; the others ignore it. Only `delete` calls
/// `apple`, once its arguments are accepted, so no other command needs those settings.
pub async fn run_accounts(
    action: AccountsAction,
    db: &Db,
    operator: Option<&Operator>,
    apple: impl FnOnce() -> Result<AppleAccess, ConfigError>,
) -> Result<Report, CliError> {
    match action {
        AccountsAction::List { org, limit } => {
            let org_id = match org {
                Some(slug) => Some(find_org(db, &slug).await?),
                None => None,
            };
            let accounts = directory::list(db, org_id, limit.saturating_add(1)).await?;
            Ok(accounts_report(accounts, limit))
        }
        AccountsAction::Find { text } => {
            let accounts = directory::find(db, &text, FIND_LIMIT + 1).await?;
            Ok(accounts_report(accounts, FIND_LIMIT))
        }
        AccountsAction::Show(args) => show(db, &args).await,
        AccountsAction::SignOut(args) => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            sign_out(db, operator, &args).await
        }
        AccountsAction::Suspend { org, user, reason } => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            suspend(db, operator, &org, user.as_deref(), &reason).await
        }
        AccountsAction::Resume { org, user } => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            resume(db, operator, &org, user.as_deref()).await
        }
        AccountsAction::Delete { org, user, confirm } => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            if confirm != user {
                return Err(CliError::NotConfirmed);
            }
            delete(db, operator, &AccountArgs { org, user }, &apple()?).await
        }
    }
}

async fn delete(
    db: &Db,
    operator: &Operator,
    args: &AccountArgs,
    apple: &AppleAccess,
) -> Result<Report, CliError> {
    let (org_id, user_id) = account(db, args).await?;
    let subject = recorded_subject(org_id, &args.org, Some(user_id), Some(&args.user));
    let whom = on_one_line(&describe_subject(&args.org, Some(&args.user)));
    let principal = Principal { org_id, user_id };
    delete_account(db, &apple.secret_key, apple.revoker.as_ref(), principal)
        .await
        .map_err(|cause| CliError::NotDeleted {
            account: whom.clone(),
            cause,
        })?;
    // Before the record, so that the user's links close even if that fails.
    recheck_links(db, org_id, user_id).await;
    let detail = json!({ "userId": user_id.to_string() });
    record_action(db, operator, "accounts.delete", &subject, detail).await?;
    Ok(Report {
        text: format!("deleted {whom}"),
        json: json!({
            "changed": true,
            "org": args.org,
            "username": args.user,
            "userId": user_id.to_string(),
        }),
    })
}

async fn sign_out(db: &Db, operator: &Operator, args: &AccountArgs) -> Result<Report, CliError> {
    let (org_id, user_id) = account(db, args).await?;
    let sessions = devices::end_all_sessions(db, org_id, user_id).await?;
    // Before the record, so that the user's links close even if that fails.
    recheck_links(db, org_id, user_id).await;
    let subject = recorded_subject(org_id, &args.org, Some(user_id), Some(&args.user));
    let detail = json!({ "sessions": sessions });
    record_action(db, operator, "accounts.sign-out", &subject, detail).await?;
    Ok(Report {
        text: on_one_line(&format!(
            "signed {}/{} out of {}",
            args.org,
            args.user,
            counted(sessions as usize, "session")
        )),
        json: json!({
            "changed": sessions > 0,
            "org": args.org,
            "username": args.user,
            "sessions": sessions,
        }),
    })
}

async fn suspend(
    db: &Db,
    operator: &Operator,
    org: &str,
    user: Option<&str>,
    reason: &str,
) -> Result<Report, CliError> {
    let (org_id, user_id) = subject(db, org, user).await?;
    let changed = match user_id {
        Some(user_id) => accounts::suspend_user(db, org_id, user_id, reason).await?,
        None => accounts::suspend_org(db, org_id, reason).await?,
    };
    // The change is made: from here a read that fails leaves its value out of the report.
    let users = org_users(db, org_id, user_id).await;
    if changed {
        recheck_users(db, org_id, user_id, users.as_deref()).await;
        let subject = recorded_subject(org_id, org, user_id, user);
        let detail = json!({ "reason": reason });
        record_action(db, operator, "accounts.suspend", &subject, detail).await?;
    }
    let whom = describe_subject(org, user);
    let mut text = if changed {
        format!("suspended {whom}")
    } else {
        format!("{whom} was already suspended")
    };
    let mut json = json!({
        "changed": changed,
        "org": org,
        "username": user,
        "suspended": true,
    });
    if user_id.is_some() {
        // Not from `accounts::suspension`: that names the user's own, which now hides the org's.
        json["orgSuspended"] = json!(for_report(accounts::org_suspended(db, org_id).await));
    } else {
        let users = users.map(|users| users.len());
        json["users"] = json!(users);
        if let Some(users) = users.filter(|_| changed) {
            text.push_str(&format!(" ({})", counted(users, "user")));
        }
    }
    Ok(Report {
        text: on_one_line(&text),
        json,
    })
}

async fn resume(
    db: &Db,
    operator: &Operator,
    org: &str,
    user: Option<&str>,
) -> Result<Report, CliError> {
    let (org_id, user_id) = subject(db, org, user).await?;
    let changed = match user_id {
        Some(user_id) => accounts::resume_user(db, org_id, user_id).await?,
        None => accounts::resume_org(db, org_id).await?,
    };
    // The change is made: from here a read that fails leaves its value out of the report.
    if changed {
        let users = org_users(db, org_id, user_id).await;
        recheck_users(db, org_id, user_id, users.as_deref()).await;
        let subject = recorded_subject(org_id, org, user_id, user);
        record_action(db, operator, "accounts.resume", &subject, json!({})).await?;
    }
    let whom = describe_subject(org, user);
    let mut text = on_one_line(&if changed {
        format!("resumed {whom}")
    } else {
        format!("{whom} was not suspended")
    });
    let mut json = json!({
        "changed": changed,
        "org": org,
        "username": user,
        "suspended": false,
    });
    match user_id {
        Some(user_id) => {
            // The user's own suspension is lifted, so one that is left is the org's.
            let left = for_report(accounts::suspension(db, org_id, user_id).await);
            let by_org = left
                .as_ref()
                .map(|left| left.as_ref().is_some_and(|s| s.by_org));
            json["suspended"] = json!(left.map(|left| left.is_some()));
            json["orgSuspended"] = json!(by_org);
            if by_org == Some(true) {
                text.push_str(&format!("\norg {org} is still suspended"));
            }
        }
        None => {
            // The org's suspension is lifted, so an account's that is left is its user's own.
            let accounts = for_report(directory::list(db, Some(org_id), usize::MAX).await);
            let left = accounts.map(|all| all.iter().filter(|a| a.suspended).count());
            json["usersStillSuspended"] = json!(left);
            if let Some(left) = left.filter(|left| *left > 0) {
                let are = if left == 1 { "is" } else { "are" };
                let users = counted(left, "user");
                text.push_str(&format!("\n{users} in org {org} {are} still suspended"));
            }
        }
    }
    Ok(Report { text, json })
}

/// What a command's report reads once its change is made; `None` when that failed. The change stands
/// and must still be reported, so the failure is only logged.
fn for_report<T>(read: b4hub_db::Result<T>) -> Option<T> {
    read.inspect_err(|error| {
        tracing::warn!(%error, "reading a value for a command's report failed");
    })
    .ok()
}

/// The org's users when no user is named, or `None` when one is or they could not be read.
async fn org_users(db: &Db, org_id: Uuid, user_id: Option<Uuid>) -> Option<Vec<(Uuid, String)>> {
    match user_id {
        Some(_) => None,
        None => for_report(orgs::users_of(db, org_id).await),
    }
}

/// [`recheck_links`] for the user, or for the org's `users` when none is named.
async fn recheck_users(
    db: &Db,
    org_id: Uuid,
    user_id: Option<Uuid>,
    users: Option<&[(Uuid, String)]>,
) {
    let users = users.unwrap_or_default().iter().map(|(id, _)| *id);
    for user_id in user_id.into_iter().chain(users) {
        recheck_links(db, org_id, user_id).await;
    }
}

/// `org/username`, or `org <org>` when no user is named.
fn describe_subject(org: &str, user: Option<&str>) -> String {
    match user {
        Some(user) => format!("{org}/{user}"),
        None => format!("org {org}"),
    }
}

async fn show(db: &Db, args: &AccountArgs) -> Result<Report, CliError> {
    let (org_id, user_id) = account(db, args).await?;
    let who = directory::account(db, org_id, user_id)
        .await?
        .ok_or_else(|| unknown_user(&args.org, &args.user))?;
    let suspension = accounts::suspension(db, org_id, user_id).await?;
    let identities = accounts::list_identities(db, Principal { org_id, user_id }).await?;
    let devices = devices::list(db, org_id, user_id).await?;
    let usage = usage::usage(db, org_id, user_id).await?;
    let projects = usage::project_usage(db, org_id, user_id).await?;
    let effective = entitlements::effective(db, org_id, user_id).await?;

    let mut lines = vec!["account:".to_string()];
    lines.extend(
        [
            format!("org {} ({})", who.org_slug, who.org_name),
            format!("username {}", who.username),
            format!("display name {}", who.display_name),
            format!("email {}", email(&who).unwrap_or("-")),
            format!("created {}", who.created_at),
            format!("user id {user_id}"),
            format!("org id {org_id}"),
        ]
        .map(indented),
    );
    lines.push(describe_suspension(suspension.as_ref()));
    push_section(
        &mut lines,
        "sign-in:",
        identities.iter().map(describe_identity),
    );
    push_section(&mut lines, "devices:", devices.iter().map(describe_device));
    let stored = format!("storedBytes {}", usage.stored_bytes);
    let recounted = usage.recounted_at.as_deref().unwrap_or("never");
    let recounted = format!("recountedAt {recounted}");
    let owned = match &projects {
        ProjectTotals::NotInstalled => "projects not installed".to_string(),
        ProjectTotals::NotReadable => "projects not readable by this role".to_string(),
        ProjectTotals::Known(p) => {
            format!("projects {} · retainedBytes {}", p.count, p.retained_bytes)
        }
    };
    push_section(&mut lines, "usage:", [stored, recounted, owned]);
    let values = effective
        .iter()
        .map(|e| describe_value(e.key, e.allowance, e.source));
    push_section(&mut lines, "entitlements:", values);

    Ok(Report {
        text: lines.join("\n"),
        json: json!({
            "org": who.org_slug,
            "orgName": who.org_name,
            "username": who.username,
            "displayName": who.display_name,
            "email": email(&who),
            "createdAt": who.created_at,
            "orgId": org_id.to_string(),
            "userId": user_id.to_string(),
            "suspended": suspension.is_some(),
            "suspension": suspension.map(|s| json!({
                "at": s.at,
                "reason": s.reason,
                "byOrg": s.by_org,
            })),
            "signIn": identities.iter().map(identity_json).collect::<Vec<_>>(),
            "devices": devices.iter().map(device_json).collect::<Vec<_>>(),
            "usage": {
                "storedBytes": usage.stored_bytes,
                "recountedAt": usage.recounted_at,
            },
            "projects": match projects {
                ProjectTotals::NotInstalled => Value::Null,
                ProjectTotals::NotReadable => json!({ "readable": false }),
                ProjectTotals::Known(p) => json!({
                    "count": p.count,
                    "retainedBytes": p.retained_bytes,
                }),
            },
            "entitlements": effective
                .iter()
                .map(|e| value_json(e.key, e.allowance, e.source))
                .collect::<Vec<_>>(),
        }),
    })
}

/// The account's own email address, when it has one.
fn email(account: &Account) -> Option<&str> {
    Some(account.email.as_str()).filter(|email| !email.is_empty())
}

/// The first `limit` of `accounts`, which were read with a limit of one more, so that one too many
/// tells the list was cut.
fn accounts_report(mut accounts: Vec<Account>, limit: usize) -> Report {
    let truncated = accounts.len() > limit;
    accounts.truncate(limit);
    let mut text = describe_accounts(&accounts);
    if truncated {
        text.push_str(&format!("\nshowing the first {limit}"));
    }
    Report {
        text,
        json: json!({ "accounts": accounts_json(&accounts), "truncated": truncated }),
    }
}

fn describe_accounts(accounts: &[Account]) -> String {
    if accounts.is_empty() {
        return "no accounts".to_string();
    }
    let lines: Vec<String> = accounts.iter().map(describe_account).collect();
    lines.join("\n")
}

fn describe_account(account: &Account) -> String {
    let created = account.created_at.split('T').next().unwrap_or_default();
    let mut line = format!(
        "{}/{}  {}  {created}",
        account.org_slug,
        account.username,
        email(account)
            .or(account.apple_email.as_deref())
            .unwrap_or("-")
    );
    if account.suspended {
        line.push_str("  suspended");
    }
    if let Some(matched) = &account.matched {
        line.push_str(&format!("  matched: {matched}"));
    }
    on_one_line(&line)
}

fn accounts_json(accounts: &[Account]) -> Vec<Value> {
    accounts
        .iter()
        .map(|account| {
            json!({
                "org": account.org_slug,
                "orgName": account.org_name,
                "username": account.username,
                "displayName": account.display_name,
                "email": email(account),
                "appleEmail": account.apple_email,
                "createdAt": account.created_at,
                "suspended": account.suspended,
                "matched": account.matched,
                "orgId": account.org_id.to_string(),
                "userId": account.user_id.to_string(),
            })
        })
        .collect()
}

/// A line of a section; a section's heading is the only line that is not indented.
fn indented(line: String) -> String {
    format!("  {}", on_one_line(&line))
}

fn push_section(lines: &mut Vec<String>, heading: &str, entries: impl IntoIterator<Item = String>) {
    lines.push(heading.to_string());
    let before = lines.len();
    lines.extend(entries.into_iter().map(indented));
    if lines.len() == before {
        lines.push("  none".to_string());
    }
}

fn describe_suspension(suspension: Option<&Suspension>) -> String {
    let Some(Suspension { at, reason, by_org }) = suspension else {
        return "suspended: no".to_string();
    };
    let cause = if *by_org { " by org" } else { "" };
    on_one_line(&format!("suspended: since {at} ({reason}){cause}"))
}

/// The email address of an Apple ID. A passkey's `name` is what its device called it.
fn apple_email(identity: &IdentitySummary) -> Option<&str> {
    match identity.kind.as_str() {
        "apple" => identity.name.as_deref(),
        _ => None,
    }
}

fn describe_identity(identity: &IdentitySummary) -> String {
    let email = apple_email(identity)
        .map(|email| format!("  {email}"))
        .unwrap_or_default();
    format!(
        "{}  {}{email}  created {}  last used {}",
        identity.id,
        identity.kind,
        identity.created_at,
        identity.last_used_at.as_deref().unwrap_or("never")
    )
}

fn identity_json(identity: &IdentitySummary) -> Value {
    json!({
        "id": identity.id.to_string(),
        "kind": identity.kind,
        "appleEmail": apple_email(identity),
        "createdAt": identity.created_at,
        "lastUsedAt": identity.last_used_at,
    })
}
