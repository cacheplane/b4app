//! The `devices` operator commands: a user's devices, and revoking one as its owner can from the
//! apps. No output carries a session token or its hash.

use b4hub_db::devices::{self, DeviceSummary};
use b4hub_db::{signals, Db};
use clap::Subcommand;
use serde_json::{json, Value};
use uuid::Uuid;

use super::entitlements::{
    account, find_org, on_one_line, recorded_subject, username, AccountArgs,
};
use super::operator::{record_action, Operator};
use super::{parse_slug, CliError, ConfigError, Report};

#[derive(Debug, Subcommand)]
pub enum DevicesAction {
    /// Print a user's devices, revoked ones included, oldest first.
    List(AccountArgs),
    /// Revoke a device: its session ends and it must be enrolled again. What it uploaded is kept.
    Revoke {
        /// Org slug.
        #[arg(long, value_parser = parse_slug)]
        org: String,
        /// Device id, as `devices list` prints it.
        #[arg(long)]
        device: Uuid,
    },
}

/// Runs a `devices` command and returns what it prints. `revoke` needs an `operator` and records
/// the change under that name; `list` ignores it.
pub async fn run_devices(
    action: DevicesAction,
    db: &Db,
    operator: Option<&Operator>,
) -> Result<Report, CliError> {
    match action {
        DevicesAction::List(args) => {
            let (org_id, user_id) = account(db, &args).await?;
            let devices = devices::list(db, org_id, user_id).await?;
            let lines: Vec<String> = devices
                .iter()
                .map(|device| on_one_line(&describe_device(device)))
                .collect();
            Ok(Report {
                text: if lines.is_empty() {
                    "no devices".to_string()
                } else {
                    lines.join("\n")
                },
                json: json!({ "devices": devices.iter().map(device_json).collect::<Vec<_>>() }),
            })
        }
        DevicesAction::Revoke { org, device } => {
            let operator = operator.ok_or(CliError::OperatorRequired)?;
            revoke(db, operator, &org, device).await
        }
    }
}

async fn revoke(
    db: &Db,
    operator: &Operator,
    org: &str,
    device_id: Uuid,
) -> Result<Report, CliError> {
    let org_id = find_org(db, org).await?;
    let (user_id, name, revoked) =
        devices::owner_of(db, org_id, device_id)
            .await?
            .ok_or_else(|| {
                ConfigError::new("--device", format!("no device {device_id} in org {org}"))
            })?;
    let username = username(db, org_id, user_id).await;
    let json = |changed: bool| {
        json!({
            "changed": changed,
            "org": org,
            "username": username,
            "deviceId": device_id.to_string(),
            "deviceName": name,
        })
    };
    if revoked {
        return Ok(Report {
            text: format!("device {device_id} was already revoked"),
            json: json(false),
        });
    }
    devices::revoke_self(db, org_id, device_id).await?;
    // Before the record, so that the device's link closes even if that fails.
    recheck_links(db, org_id, user_id).await;
    let subject = recorded_subject(org_id, org, Some(user_id), Some(&username));
    let detail = json!({ "deviceId": device_id.to_string(), "deviceName": name });
    record_action(db, operator, "devices.revoke", &subject, detail).await?;
    Ok(Report {
        text: on_one_line(&format!("revoked {name} ({device_id})")),
        json: json(true),
    })
}

/// Asks every hub instance to look the sessions of the user's links up again and close the dead
/// ones. Call it once the change that ended them has committed. A failure does not undo that
/// change, so it is only logged; the links then find out at their next minute's check.
pub(crate) async fn recheck_links(db: &Db, org_id: Uuid, user_id: Uuid) {
    // An instance skips its own signals. None has the nil id, so all of them act on this one.
    if let Err(error) = signals::recheck(db, org_id, user_id, Uuid::nil()).await {
        tracing::warn!(%error, "asking the hub's instances to check a user's links failed");
    }
}

/// A device for a line of text. Its name may hold a line break, so the line needs [`on_one_line`].
pub(super) fn describe_device(device: &DeviceSummary) -> String {
    let revoked = match device.revoked_at {
        Some(_) => "  revoked",
        None => "",
    };
    format!(
        "{}  {}  {}  last seen {}{revoked}",
        device.id,
        device.name,
        device.platform,
        device.last_seen_at.as_deref().unwrap_or("never")
    )
}

pub(super) fn device_json(device: &DeviceSummary) -> Value {
    json!({
        "id": device.id.to_string(),
        "name": device.name,
        "platform": device.platform,
        "lastSeenAt": device.last_seen_at,
        "revokedAt": device.revoked_at,
    })
}
