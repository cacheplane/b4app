//! Deleting an account: its Apple refresh tokens are revoked at Apple first, and only then do its
//! rows go. `DELETE /v1/me` and the operator's `accounts delete` share this.

use std::sync::Arc;

use b4hub_db::accounts::{self, Deletion, Principal, SealedAppleTokens};
use b4hub_db::Db;

use crate::apple::{self, open_refresh_token, ErasedAppleRevoker, RevokeError, SealError};
use crate::cli::{ConfigError, Settings};
use crate::config;

/// How many times deleting an account (or unlinking an Apple ID) revokes newly found Apple tokens
/// and tries again before giving up (each round only happens when an Apple ID was linked, or its
/// refresh token replaced by a sign-in, during the one before).
pub(crate) const DELETE_ROUNDS: usize = 3;

/// Why an account was not deleted. Its text carries no token.
#[derive(Debug, thiserror::Error)]
pub enum DeleteError {
    /// A stored token does not open. None of those found with it was revoked.
    #[error("{0}")]
    Unseal(SealError),
    #[error("{0}")]
    Apple(RevokeError),
    #[error("{0}")]
    Db(b4hub_db::Error),
    /// New tokens were found in every round.
    #[error("Apple IDs kept being linked while it was deleted")]
    Unfinished,
}

/// What revoking an account's Apple refresh tokens takes: the key they are sealed with, and who
/// revokes them.
pub struct AppleAccess {
    pub secret_key: [u8; 32],
    pub revoker: Arc<dyn ErasedAppleRevoker>,
}

impl AppleAccess {
    /// By the rules `serve` has for the same settings: `B4HUB_SECRET_KEY` is required, and without
    /// Sign in with Apple the revoker refuses, so only an account that holds no token can go.
    pub fn from_settings(settings: &Settings) -> Result<AppleAccess, ConfigError> {
        let secret_key = config::secret_key(settings)?;
        let client = apple::client(config::apple(settings)?.as_ref())?;
        Ok(AppleAccess {
            secret_key,
            revoker: apple::revoker(client.as_ref()),
        })
    }
}

/// Deletes `principal`'s account: revokes every Apple refresh token it holds, then removes its
/// rows. On an error nothing was deleted, though some tokens may have been revoked. An account in a
/// shared org is [`b4hub_db::Error::SharedOrg`], before anything is revoked.
pub async fn delete_account(
    db: &Db,
    secret_key: &[u8; 32],
    revoker: &dyn ErasedAppleRevoker,
    principal: Principal,
) -> Result<(), DeleteError> {
    let held = accounts::apple_tokens_to_revoke(db, principal)
        .await
        .map_err(DeleteError::Db)?;
    revoke_and_delete(db, secret_key, revoker, principal, held).await
}

/// [`delete_account`] from the tokens `accounts::apple_tokens_to_revoke` found, for a caller with
/// something to check in between. Every token is opened before the first is revoked.
pub async fn revoke_and_delete(
    db: &Db,
    secret_key: &[u8; 32],
    revoker: &dyn ErasedAppleRevoker,
    principal: Principal,
    mut to_revoke: SealedAppleTokens,
) -> Result<(), DeleteError> {
    let mut revoked = SealedAppleTokens::default();
    for _ in 0..DELETE_ROUNDS {
        let grants = to_revoke
            .0
            .iter()
            .map(|token| open_refresh_token(secret_key, token.identity_id, &token.sealed))
            .collect::<Result<Vec<_>, _>>()
            .map_err(DeleteError::Unseal)?;
        for grant in &grants {
            revoker.revoke(grant).await.map_err(DeleteError::Apple)?;
        }
        revoked.0.extend(to_revoke.0);
        match accounts::delete_user(db, principal, &revoked)
            .await
            .map_err(DeleteError::Db)?
        {
            Deletion::Deleted => return Ok(()),
            Deletion::Unrevoked(more) => to_revoke = more,
        }
    }
    Err(DeleteError::Unfinished)
}
