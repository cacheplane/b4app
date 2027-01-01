//! The `window` operator commands: which threads' transcripts an account is served, and why.
//! Their output names threads by id only, never by title.

use std::collections::BTreeMap;

use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, HISTORY_SERVED_DAYS};
use b4hub_db::window::{self, Explained, Verdict};
use b4hub_db::{entitlements, orgs, Db};
use clap::{Args, Subcommand};
use serde_json::json;
use uuid::Uuid;

use super::entitlements::{
    account, describe_allowance, describe_value, find_org, on_one_line, username, value_json,
    AccountArgs,
};
use super::{parse_non_empty, parse_slug, CliError, ConfigError, Report};
use crate::serve::unix_seconds;

#[derive(Debug, Subcommand)]
pub enum WindowAction {
    /// Print a user's limits and how much is served, or why one thread is or is not.
    Show(ShowArgs),
    /// Recompute the window from the rows, decide it again, and print what changed.
    Recompute {
        /// Org slug; every org when omitted.
        #[arg(long, value_parser = parse_slug)]
        org: Option<String>,
    },
}

#[derive(Debug, Args)]
pub struct ShowArgs {
    #[command(flatten)]
    pub account: AccountArgs,
    /// Thread id; prints only whether that thread is served, and why not.
    #[arg(long, value_parser = parse_non_empty)]
    pub thread: Option<String>,
}

/// Runs a `window` command and returns what it prints.
pub async fn run_window(action: WindowAction, db: &Db) -> Result<Report, CliError> {
    match action {
        WindowAction::Show(args) => show(db, &args).await,
        WindowAction::Recompute { org } => recompute(db, org).await,
    }
}

async fn show(db: &Db, args: &ShowArgs) -> Result<Report, CliError> {
    let (org_id, user_id) = account(db, &args.account).await?;
    let (mut days, mut bytes) = (Allowance::Unlimited, Allowance::Unlimited);
    let (mut lines, mut limits) = (Vec::new(), Vec::new());
    for limit in entitlements::effective(db, org_id, user_id).await? {
        match limit.key {
            HISTORY_SERVED_DAYS => days = limit.allowance,
            HISTORY_SERVED_BYTES => bytes = limit.allowance,
            _ => continue,
        }
        lines.push(describe_value(limit.key, limit.allowance, limit.source));
        limits.push(value_json(limit.key, limit.allowance, limit.source));
    }
    let threads = window::explain(db, org_id, user_id, days, bytes, unix_seconds()).await?;
    let AccountArgs { org, user } = &args.account;
    // With no limit set the hub records every thread as served, deleted ones too, and the rule
    // agrees. No device shows a deleted thread, so it is reported as withheld all the same.
    let threads: Vec<Explained> = threads
        .into_iter()
        .map(|thread| match thread {
            Explained {
                deleted: true,
                verdict: Verdict::Served,
                ..
            } => Explained {
                served: false,
                verdict: Verdict::Deleted,
                ..thread
            },
            thread => thread,
        })
        .collect();
    if let Some(id) = &args.thread {
        let reason = || format!("no thread {id} for user {user} in org {org}");
        let thread = threads
            .iter()
            .find(|thread| thread.thread_id == *id)
            .ok_or_else(|| ConfigError::new("--thread", reason()))?;
        return Ok(Report {
            text: describe_thread(thread),
            json: json!({
                "org": org,
                "username": user,
                "threadId": id,
                "served": thread.served,
                "verdict": verdict_name(thread.verdict),
                "outOfDate": out_of_date(thread),
            }),
        });
    }
    let served: Vec<_> = threads.iter().filter(|thread| thread.served).collect();
    // Counted as the rule counts: a size that drifted below zero is nothing.
    let served_bytes: u64 = served
        .iter()
        .map(|thread| thread.transcript_bytes.max(0).unsigned_abs())
        .fold(0, u64::saturating_add);
    let withheld = threads.len() - served.len();
    lines.extend([
        format!("threads served {}", served.len()),
        format!("threads withheld {withheld}"),
        format!(
            "bytes served {served_bytes} of {}",
            describe_allowance(bytes)
        ),
    ]);
    Ok(Report {
        text: lines.join("\n"),
        json: json!({
            "org": org,
            "username": user,
            "entitlements": limits,
            "threadsServed": served.len(),
            "threadsWithheld": withheld,
            "bytesServed": served_bytes,
        }),
    })
}

/// What the rule says of a thread now, which its recorded state may not follow yet.
fn verdict_name(verdict: Verdict) -> &'static str {
    match verdict {
        Verdict::Served => "served",
        Verdict::Deleted => "deleted",
        Verdict::OutsideDays => "outsideDays",
        Verdict::DoesNotFit => "doesNotFit",
    }
}

/// Whether the thread's recorded state is no longer what the rule says.
fn out_of_date(thread: &Explained) -> bool {
    thread.served != (thread.verdict == Verdict::Served)
}

/// The thread's recorded state, with the rule's reason when it is withheld, and a second line when
/// the rule no longer agrees. A thread that is withheld but would now be served has no reason left
/// to give.
fn describe_thread(thread: &Explained) -> String {
    let verdict = match thread.verdict {
        Verdict::Served => "served",
        Verdict::Deleted => "withheld: deleted",
        Verdict::OutsideDays => "withheld: outside the days",
        Verdict::DoesNotFit => "withheld: does not fit the size",
    };
    if !out_of_date(thread) {
        return verdict.to_string();
    }
    let stored = if thread.served { "served" } else { "withheld" };
    format!("{stored}\nout of date: now {verdict}; the next push or recompute will change it")
}

/// Recomputes one org, or all of them. An org that fails gets a line and the rest still run; the
/// report then comes back in [`CliError::RecomputeIncomplete`].
async fn recompute(db: &Db, org: Option<String>) -> Result<Report, CliError> {
    let orgs = match org {
        Some(slug) => vec![(find_org(db, &slug).await?, slug)],
        None => orgs::list(db).await?,
    };
    let total = orgs.len();
    let (mut lines, mut changed) = (Vec::new(), 0);
    let (mut corrections, mut transitions, mut failures) = (Vec::new(), Vec::new(), Vec::new());
    for (org_id, slug) in orgs {
        let recomputed = match window::recompute(db, org_id, unix_seconds()).await {
            Ok(recomputed) => recomputed,
            Err(error) => {
                lines.push(format!("failed {slug}: {error}"));
                failures.push(json!({ "org": slug, "error": error.to_string() }));
                continue;
            }
        };
        changed += recomputed.transitions.len();
        for drift in recomputed.drift {
            let user = username(db, org_id, drift.user_id).await;
            lines.push(format!(
                "corrected {slug} {user} {} from {} to {}",
                on_one_line(&drift.thread_id),
                drift.recorded_bytes,
                drift.actual_bytes
            ));
            corrections.push(json!({
                "org": slug,
                "username": user,
                "threadId": drift.thread_id,
                "recordedBytes": drift.recorded_bytes,
                "actualBytes": drift.actual_bytes,
            }));
        }
        // Counted rather than listed: a new limit can change every thread at once.
        let mut by_user: BTreeMap<Uuid, (usize, usize)> = BTreeMap::new();
        for (user_id, transition) in recomputed.transitions {
            let (served, withheld) = by_user.entry(user_id).or_default();
            *(if transition.served { served } else { withheld }) += 1;
        }
        for (user_id, (served, withheld)) in by_user {
            let user = username(db, org_id, user_id).await;
            lines.push(format!(
                "changed {slug} {user}: {served} now served, {withheld} now withheld"
            ));
            transitions.push(json!({
                "org": slug,
                "username": user,
                "nowServed": served,
                "nowWithheld": withheld,
            }));
        }
    }
    let corrected = corrections.len();
    lines.push(format!("{changed} changed, {corrected} corrected"));
    let failed = failures.len();
    let report = Report {
        text: lines.join("\n"),
        json: json!({
            "changed": changed > 0 || corrected > 0,
            "corrections": corrections,
            "transitions": transitions,
            "failures": failures,
        }),
    };
    if failed > 0 {
        return Err(CliError::RecomputeIncomplete {
            failed,
            total,
            report,
        });
    }
    Ok(report)
}
