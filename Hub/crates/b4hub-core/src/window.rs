//! The recent window: which threads' transcripts the hub serves an account.

use std::cmp::Reverse;
use std::collections::HashSet;

use crate::entitlements::Allowance;
use crate::time::{rfc3339_utc, SECONDS_PER_DAY};

/// What the rule needs to know about one thread.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Candidate<'a> {
    pub thread_id: &'a str,
    pub pinned: bool,
    /// Deleted by the hub or by the user.
    pub deleted: bool,
    /// Compared as text, never parsed.
    pub last_activity: &'a str,
    pub transcript_bytes: i64,
}

/// The threads whose transcripts are served. A thread qualifies when it is not deleted and is
/// pinned or active at or after `cutoff` (`None` is unlimited days). Pinned threads are taken
/// first, then the rest, each newest first; one that does not fit in what remains of `bytes` is
/// passed over and the next is tried. Each `thread_id` must appear once in `threads`.
pub fn served<'a>(
    threads: &[Candidate<'a>],
    cutoff: Option<&str>,
    bytes: Allowance,
) -> HashSet<&'a str> {
    let mut candidates: Vec<_> = threads
        .iter()
        .filter(|thread| {
            !thread.deleted
                && (thread.pinned || cutoff.is_none_or(|cutoff| thread.last_activity >= cutoff))
        })
        .collect();
    let mut remaining = match bytes {
        Allowance::Unlimited => {
            return candidates.iter().map(|thread| thread.thread_id).collect();
        }
        Allowance::Limit(limit) => i128::from(limit),
    };
    candidates.sort_unstable_by_key(|thread| {
        (
            Reverse(thread.pinned),
            Reverse(thread.last_activity),
            thread.thread_id,
        )
    });
    let mut served = HashSet::new();
    for thread in candidates {
        // A count that drifted below zero must not add to the budget.
        let size = i128::from(thread.transcript_bytes.max(0));
        if size <= remaining {
            remaining -= size;
            served.insert(thread.thread_id);
        }
    }
    served
}

/// 0000-01-01T00:00:00Z in Unix seconds: an earlier year has a sign, which would not compare as
/// text.
const YEAR_ZERO: i64 = -62_167_219_200;

/// The instant `days` before `now_unix_seconds` as `YYYY-MM-DDTHH:MM:SSZ`, the format the Mac
/// writes. Never earlier than year zero.
pub fn cutoff(now_unix_seconds: i64, days: u64) -> String {
    let span = i64::try_from(days)
        .unwrap_or(i64::MAX)
        .saturating_mul(SECONDS_PER_DAY);
    let seconds = now_unix_seconds.saturating_sub(span).max(YEAR_ZERO);
    rfc3339_utc(seconds)
}

#[cfg(test)]
mod tests {
    use super::*;

    const CUTOFF: &str = "2026-10-01T12:00:00Z";
    const BEFORE: &str = "2026-10-01T11:59:59Z";
    const DAY_1: &str = "2026-10-02T12:00:00Z";
    const DAY_2: &str = "2026-10-03T12:00:00Z";
    const DAY_3: &str = "2026-10-04T12:00:00Z";

    fn thread<'a>(
        thread_id: &'a str,
        last_activity: &'a str,
        transcript_bytes: i64,
    ) -> Candidate<'a> {
        Candidate {
            thread_id,
            pinned: false,
            deleted: false,
            last_activity,
            transcript_bytes,
        }
    }

    fn pinned<'a>(
        thread_id: &'a str,
        last_activity: &'a str,
        transcript_bytes: i64,
    ) -> Candidate<'a> {
        Candidate {
            pinned: true,
            ..thread(thread_id, last_activity, transcript_bytes)
        }
    }

    fn deleted(candidate: Candidate<'_>) -> Candidate<'_> {
        Candidate {
            deleted: true,
            ..candidate
        }
    }

    /// The served ids, sorted so they compare with a literal.
    fn served_ids<'a>(
        threads: &[Candidate<'a>],
        cutoff: Option<&str>,
        bytes: Allowance,
    ) -> Vec<&'a str> {
        let mut ids: Vec<_> = served(threads, cutoff, bytes).into_iter().collect();
        ids.sort_unstable();
        ids
    }

    #[test]
    fn neither_limit_serves_everything_not_deleted() {
        let threads = [
            thread("a", BEFORE, i64::MAX),
            thread("b", DAY_1, i64::MAX),
            deleted(thread("c", DAY_2, 1)),
        ];
        assert_eq!(served_ids(&threads, None, Allowance::Unlimited), ["a", "b"]);
    }

    #[test]
    fn days_only() {
        let threads = [thread("at", CUTOFF, 1), thread("before", BEFORE, 1)];
        assert_eq!(
            served_ids(&threads, Some(CUTOFF), Allowance::Unlimited),
            ["at"]
        );
    }

    #[test]
    fn pinned_is_a_candidate_outside_the_days() {
        let threads = [pinned("pin", BEFORE, 1), thread("old", BEFORE, 1)];
        assert_eq!(
            served_ids(&threads, Some(CUTOFF), Allowance::Unlimited),
            ["pin"]
        );
    }

    #[test]
    fn deleted_is_never_served() {
        let threads = [
            deleted(thread("a", DAY_1, 1)),
            deleted(pinned("b", DAY_1, 1)),
        ];
        for cutoff in [None, Some(CUTOFF)] {
            for bytes in [Allowance::Unlimited, Allowance::Limit(100)] {
                assert!(served(&threads, cutoff, bytes).is_empty());
            }
        }
    }

    #[test]
    fn pinned_first_then_newest() {
        let threads = [
            thread("older", DAY_1, 30),
            thread("newest", DAY_2, 50),
            pinned("pin", BEFORE, 60),
        ];
        assert_eq!(
            served_ids(&threads, Some(CUTOFF), Allowance::Limit(100)),
            ["older", "pin"]
        );
    }

    #[test]
    fn a_thread_that_does_not_fit_is_passed_over() {
        let threads = [
            thread("newest", DAY_3, 150),
            thread("middle", DAY_2, 40),
            thread("oldest", DAY_1, 70),
        ];
        assert_eq!(
            served_ids(&threads, Some(CUTOFF), Allowance::Limit(100)),
            ["middle"]
        );
    }

    #[test]
    fn a_thread_larger_than_the_budget_is_never_served() {
        let limit = Allowance::Limit(100);
        assert!(served(&[thread("a", DAY_1, 101)], None, limit).is_empty());
        assert!(served(&[pinned("a", DAY_1, 101)], None, limit).is_empty());
        assert_eq!(served_ids(&[thread("a", DAY_1, 100)], None, limit), ["a"]);
    }

    #[test]
    fn bytes_only() {
        let threads = [
            thread("old", BEFORE, 40),
            thread("middle", DAY_1, 60),
            thread("newest", DAY_2, 40),
        ];
        assert_eq!(
            served_ids(&threads, None, Allowance::Limit(100)),
            ["middle", "newest"]
        );
    }

    #[test]
    fn ties_are_stable() {
        let forward = [
            thread("a", DAY_1, 60),
            thread("b", DAY_1, 60),
            thread("c", DAY_1, 60),
        ];
        let mut reversed = forward;
        reversed.reverse();
        for threads in [forward, reversed] {
            assert_eq!(served_ids(&threads, None, Allowance::Limit(100)), ["a"]);
        }
    }

    /// A thread that grows leaves once and stays out. This holds for the growing thread only: when
    /// it leaves, the room it gives up can bring back an older one it had displaced.
    #[test]
    fn growing_inputs_do_not_alternate() {
        let mut fitted = Vec::new();
        for bytes in 0..=150 {
            let threads = [
                thread("newest", DAY_3, 20),
                thread("growing", DAY_2, bytes),
                thread("oldest", DAY_1, 40),
            ];
            if served(&threads, None, Allowance::Limit(100)).contains("growing") {
                fitted.push(bytes);
            }
        }
        assert_eq!(fitted, (0..=80).collect::<Vec<_>>());
    }

    /// Which older threads fit follows the size of a newer one, so one can leave and come back.
    #[test]
    fn older_threads_fill_the_room_a_growing_one_leaves() {
        let at = |bytes| {
            let threads = [
                thread("growing", DAY_3, bytes),
                thread("middle", DAY_2, 40),
                thread("oldest", DAY_1, 30),
            ];
            served_ids(&threads, None, Allowance::Limit(100))
        };
        assert_eq!(at(60), ["growing", "middle"]);
        assert_eq!(at(70), ["growing", "oldest"]);
        assert_eq!(at(100), ["growing"]);
        assert_eq!(at(101), ["middle", "oldest"]);
    }

    #[test]
    fn a_negative_size_does_not_raise_the_budget() {
        let threads = [
            thread("drifted", DAY_3, -50),
            thread("middle", DAY_2, 100),
            thread("oldest", DAY_1, 50),
        ];
        assert_eq!(
            served_ids(&threads, None, Allowance::Limit(100)),
            ["drifted", "middle"]
        );
    }

    #[test]
    fn cutoff_formats_like_the_mac() {
        assert_eq!(cutoff(1_793_448_000, 30), "2026-10-01T12:00:00Z");
        assert_eq!(cutoff(1_793_448_000, 0), "2026-10-31T12:00:00Z");
    }

    #[test]
    fn cutoff_handles_leap_days_and_any_allowance() {
        // 2028-03-01T00:00:00Z, and the day before it.
        assert_eq!(cutoff(1_835_481_600, 0), "2028-03-01T00:00:00Z");
        assert_eq!(cutoff(1_835_481_600, 1), "2028-02-29T00:00:00Z");
        assert_eq!(cutoff(0, 1), "1969-12-31T00:00:00Z");
        // More days than the calendar has reaches back to year zero, below every timestamp.
        assert_eq!(cutoff(1_793_448_000, u64::MAX), "0000-01-01T00:00:00Z");
    }
}
