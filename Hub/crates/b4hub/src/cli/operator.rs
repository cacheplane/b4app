//! Who is running an operator command, the record each change leaves, and `operator log`.

use b4hub_db::operator::{self, Recorded, Subject};
use b4hub_db::Db;
use clap::builder::RangedU64ValueParser;
use clap::Subcommand;
use serde_json::json;
use uuid::Uuid;

use super::entitlements::{on_one_line, subject};
use super::{parse_non_empty, parse_slug, CliError, Report, Settings};

/// The longest operator name, in characters.
const MAX_OPERATOR_CHARS: usize = 64;

/// The name a change is recorded under.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Operator(String);

/// The operator `--operator` names, else `B4HUB_OPERATOR`, trimmed. A flag that is no name is
/// refused, not replaced by the environment's.
pub fn operator(flag: Option<&str>, settings: &Settings) -> Result<Operator, CliError> {
    let name = flag
        .or_else(|| settings.var("B4HUB_OPERATOR"))
        .unwrap_or_default()
        .trim();
    if name.is_empty() || name.chars().count() > MAX_OPERATOR_CHARS {
        return Err(CliError::OperatorRequired);
    }
    Ok(Operator(name.to_string()))
}

/// Records a change that has been made. `detail` is kept for good, so it must hold no email address
/// and no secret.
pub(crate) async fn record_action(
    db: &Db,
    operator: &Operator,
    action: &str,
    subject: &Subject,
    detail: serde_json::Value,
) -> Result<(), CliError> {
    operator::record(db, &operator.0, action, subject, &detail)
        .await
        .map_err(|error| {
            tracing::error!(action, %error, "an operator action could not be recorded");
            CliError::NotRecorded {
                action: action.to_string(),
            }
        })
}

#[derive(Debug, Subcommand)]
pub enum OperatorAction {
    /// Print the changes operators made, newest first.
    Log {
        /// Org slug; every org, and the hub's own settings, when omitted.
        #[arg(long, value_parser = parse_slug)]
        org: Option<String>,
        /// Username in the org.
        #[arg(long, requires = "org", value_parser = parse_non_empty)]
        user: Option<String>,
        /// How many changes to print.
        #[arg(long, default_value_t = 50,
              value_parser = RangedU64ValueParser::<usize>::new().range(1..))]
        limit: usize,
    },
}

/// Runs an `operator` command and returns what it prints.
pub async fn run_operator(action: OperatorAction, db: &Db) -> Result<Report, CliError> {
    let OperatorAction::Log { org, user, limit } = action;
    let actions = match &org {
        Some(slug) => match log_subject(db, slug, user.as_deref()).await? {
            Some((org_id, user_id)) => operator::list(db, Some(org_id), user_id, limit).await?,
            None => Vec::new(),
        },
        None => operator::list(db, None, None, limit).await?,
    };
    Ok(Report {
        text: if actions.is_empty() {
            "no actions recorded".to_string()
        } else {
            let lines: Vec<String> = actions.iter().map(describe_action).collect();
            lines.join("\n")
        },
        json: json!({ "actions": actions.iter().map(action_json).collect::<Vec<_>>() }),
    })
}

/// The org, and the user in it when one is named. A record outlives its account, so one that no
/// longer exists is looked up by the names in its latest record that has the ids. `None` when records
/// name the user but none has their id: listing by the org alone would show everyone's.
async fn log_subject(
    db: &Db,
    slug: &str,
    username: Option<&str>,
) -> Result<Option<(Uuid, Option<Uuid>)>, CliError> {
    let unknown = match subject(db, slug, username).await {
        Err(error @ CliError::Config(_)) => error,
        found => return found.map(Some),
    };
    let mut named = operator::list(db, None, None, usize::MAX)
        .await?
        .into_iter()
        .filter(|a| a.org_slug.as_deref() == Some(slug))
        .filter(|a| username.is_none() || a.username.as_deref() == username)
        .peekable();
    if named.peek().is_none() {
        return Err(unknown);
    }
    Ok(named.find_map(|a| match username {
        Some(_) => Some((a.org_id?, Some(a.user_id?))),
        None => Some((a.org_id?, None)),
    }))
}

fn describe_action(action: &Recorded) -> String {
    let whom = match (&action.org_slug, &action.username) {
        (Some(org), Some(username)) => format!("{org}/{username}"),
        (Some(org), None) => org.clone(),
        // A change to the hub itself.
        (None, _) => "-".to_string(),
    };
    on_one_line(&format!(
        "{}  {}  {}  {whom}  {}",
        action.at, action.operator, action.action, action.detail
    ))
}

fn action_json(action: &Recorded) -> serde_json::Value {
    json!({
        "at": action.at,
        "operator": action.operator,
        "action": action.action,
        "org": action.org_slug,
        "username": action.username,
        "orgId": action.org_id.map(|id| id.to_string()),
        "userId": action.user_id.map(|id| id.to_string()),
        "detail": action.detail,
    })
}
