//! What an account is allowed: the entitlement keys, their values, and which value applies.

pub const HISTORY_SERVED_DAYS: &str = "history.servedDays";
pub const HISTORY_SERVED_BYTES: &str = "history.servedBytes";
pub const STORAGE_RETAINED_BYTES: &str = "storage.retainedBytes";
pub const PROJECTS_COUNT: &str = "projects.count";
pub const PROJECTS_RETAINED_BYTES: &str = "projects.retainedBytes";

/// The value of an entitlement.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Allowance {
    Unlimited,
    Limit(u64),
}

/// Where an effective value came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    User,
    Org,
    Default,
    Fallback,
}

/// An entitlement this build knows, and its value when nothing configures it.
pub struct KeySpec {
    pub key: &'static str,
    pub fallback: Allowance,
}

pub const KEYS: [KeySpec; 5] = [
    KeySpec {
        key: HISTORY_SERVED_DAYS,
        fallback: Allowance::Unlimited,
    },
    KeySpec {
        key: HISTORY_SERVED_BYTES,
        fallback: Allowance::Unlimited,
    },
    KeySpec {
        key: STORAGE_RETAINED_BYTES,
        fallback: Allowance::Unlimited,
    },
    KeySpec {
        key: PROJECTS_COUNT,
        fallback: Allowance::Limit(32),
    },
    KeySpec {
        key: PROJECTS_RETAINED_BYTES,
        fallback: Allowance::Limit(134_217_728),
    },
];

/// The spec of `key`, `None` when this build does not know it.
pub fn spec(key: &str) -> Option<&'static KeySpec> {
    KEYS.iter().find(|spec| spec.key == key)
}

/// First present of user, org, default; else the key's fallback. The most specific wins, not the
/// largest, so an assignment can also lower one account.
pub fn resolve(
    spec: &KeySpec,
    user: Option<Allowance>,
    org: Option<Allowance>,
    default: Option<Allowance>,
) -> (Allowance, Source) {
    if let Some(allowance) = user {
        (allowance, Source::User)
    } else if let Some(allowance) = org {
        (allowance, Source::Org)
    } else if let Some(allowance) = default {
        (allowance, Source::Default)
    } else {
        (spec.fallback, Source::Fallback)
    }
}

impl Allowance {
    /// A stored assignment's `value`: null is unlimited. The column refuses a negative one; it
    /// would read as zero, never as unlimited.
    pub fn from_stored(value: Option<i64>) -> Allowance {
        match value {
            None => Allowance::Unlimited,
            Some(limit) => Allowance::Limit(u64::try_from(limit).unwrap_or(0)),
        }
    }

    /// The limit as a number, or null for unlimited.
    pub fn to_json(self) -> serde_json::Value {
        match self {
            Allowance::Unlimited => serde_json::Value::Null,
            Allowance::Limit(limit) => limit.into(),
        }
    }

    /// Whether an account that has used `used` may use more: strictly below the limit.
    pub fn admits(self, used: i64) -> bool {
        match self {
            Allowance::Unlimited => true,
            Allowance::Limit(limit) => i128::from(used) < i128::from(limit),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_are_listed_in_order_with_their_fallbacks() {
        let keys: Vec<_> = KEYS.iter().map(|spec| (spec.key, spec.fallback)).collect();
        assert_eq!(
            keys,
            [
                ("history.servedDays", Allowance::Unlimited),
                ("history.servedBytes", Allowance::Unlimited),
                ("storage.retainedBytes", Allowance::Unlimited),
                ("projects.count", Allowance::Limit(32)),
                ("projects.retainedBytes", Allowance::Limit(134_217_728)),
            ]
        );
        assert!(spec("nope.x").is_none());
    }

    #[test]
    fn project_keys_fall_back_to_a_limit() {
        assert_eq!(
            spec("projects.count").unwrap().fallback,
            Allowance::Limit(32)
        );
        assert_eq!(
            spec("projects.retainedBytes").unwrap().fallback,
            Allowance::Limit(134_217_728)
        );
    }

    #[test]
    fn most_specific_wins_not_largest() {
        let spec = spec(STORAGE_RETAINED_BYTES).unwrap();
        let (a, s) = resolve(
            spec,
            Some(Allowance::Limit(10)),
            Some(Allowance::Limit(99)),
            Some(Allowance::Unlimited),
        );
        assert_eq!((a, s), (Allowance::Limit(10), Source::User));
        let (a, s) = resolve(
            spec,
            None,
            Some(Allowance::Limit(99)),
            Some(Allowance::Limit(5)),
        );
        assert_eq!((a, s), (Allowance::Limit(99), Source::Org));
        let (a, s) = resolve(spec, None, None, Some(Allowance::Limit(5)));
        assert_eq!((a, s), (Allowance::Limit(5), Source::Default));
        assert_eq!(
            resolve(spec, None, None, None),
            (Allowance::Unlimited, Source::Fallback)
        );
    }

    #[test]
    fn the_fallback_is_the_keys_own() {
        let off = KeySpec {
            key: "feature.x",
            fallback: Allowance::Limit(0),
        };
        assert_eq!(
            resolve(&off, None, None, None),
            (Allowance::Limit(0), Source::Fallback)
        );
    }

    #[test]
    fn admits_is_strictly_below_the_limit() {
        assert!(Allowance::Limit(10).admits(9));
        assert!(!Allowance::Limit(10).admits(10));
        assert!(Allowance::Unlimited.admits(i64::MAX));
        assert!(!Allowance::Limit(0).admits(0));
        // A count that drifted below zero is still below the limit.
        assert!(Allowance::Limit(1).admits(-1));
        assert!(Allowance::Limit(u64::MAX).admits(i64::MAX));
    }

    #[test]
    fn null_is_unlimited_in_storage_and_json() {
        assert_eq!(Allowance::from_stored(None), Allowance::Unlimited);
        assert_eq!(Allowance::from_stored(Some(0)), Allowance::Limit(0));
        assert_eq!(Allowance::from_stored(Some(7)), Allowance::Limit(7));
        assert_eq!(Allowance::Unlimited.to_json(), serde_json::Value::Null);
        assert_eq!(Allowance::Limit(7).to_json(), serde_json::json!(7));
    }
}
