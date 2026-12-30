//! The `cosmo_state` actor. Limits are checked here as well as in the port, so
//! another client of the same engine cannot store past them.

use std::sync::Arc;

use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
use rivetkit::prelude::*;
use rivetkit::{BindParam, ColumnValue};
use serde::{Deserialize, Serialize};

/// The name the actor is registered and addressed under.
pub const NAME: &str = "cosmo_state";
/// Longest scope (the actor's key).
pub const MAX_SCOPE: usize = 128;
/// Longest entry key.
pub const MAX_KEY: usize = 256;
/// Largest stored value, in bytes.
pub const MAX_VALUE: usize = 65_536;
/// Most keys one list call returns.
pub const MAX_LIST: i64 = 200;

/// A scope names one actor: letters, digits, `.`, `_`, `-` and `:`.
pub fn check_scope(scope: &str) -> Result<()> {
    let ok = !scope.is_empty()
        && scope.len() <= MAX_SCOPE
        && scope
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"._-:".contains(&byte));
    if !ok {
        bail!("scope must be 1 to {MAX_SCOPE} of letters, digits, '.', '_', '-' or ':'");
    }
    Ok(())
}

pub fn check_key(key: &str) -> Result<()> {
    if key.is_empty() || key.len() > MAX_KEY || key.chars().any(char::is_control) {
        bail!("key must be 1 to {MAX_KEY} bytes with no control characters");
    }
    Ok(())
}

pub fn check_value(value: &str) -> Result<()> {
    if value.len() > MAX_VALUE {
        bail!("value is longer than {MAX_VALUE} bytes");
    }
    Ok(())
}

pub struct CosmoState;

#[derive(Serialize, Deserialize)]
pub struct Get {
    pub key: String,
}

impl Action for Get {
    type Output = Option<String>;
    const NAME: &'static str = "get";
}

#[derive(Serialize, Deserialize)]
pub struct Put {
    pub key: String,
    pub value: String,
}

impl Action for Put {
    type Output = ();
    const NAME: &'static str = "put";
}

#[derive(Serialize, Deserialize)]
pub struct Delete {
    pub key: String,
}

impl Action for Delete {
    /// Whether the key was there.
    type Output = bool;
    const NAME: &'static str = "delete";
}

#[derive(Serialize, Deserialize)]
pub struct List {
    pub prefix: String,
    pub limit: i64,
}

impl Action for List {
    type Output = Vec<String>;
    const NAME: &'static str = "list";
}

#[async_trait]
impl Actor for CosmoState {
    type Input = ();
    type Actions = (Get, Put, Delete, List);
    type Events = ();
    type ConnParams = ();
    type Action = action::Raw;

    async fn create(ctx: &Ctx<Self>) -> Result<Self> {
        ctx.sql()
            .exec(
                "CREATE TABLE IF NOT EXISTS kv (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
                )",
            )
            .await?;
        Ok(Self)
    }
}

fn text(value: &str) -> BindParam {
    BindParam::Text(value.to_owned())
}

impl Handler<Get> for CosmoState {
    async fn handle(self: Arc<Self>, ctx: Ctx<Self>, action: Get) -> Result<Option<String>> {
        check_key(&action.key)?;
        let result = ctx
            .sql()
            .execute(
                "SELECT value FROM kv WHERE key = ?",
                Some(vec![text(&action.key)]),
            )
            .await?;
        match result.rows.first().and_then(|row| row.first()) {
            None => Ok(None),
            Some(ColumnValue::Text(value)) => Ok(Some(value.clone())),
            Some(other) => Err(anyhow!("expected text, got {other:?}")),
        }
    }
}

impl Handler<Put> for CosmoState {
    async fn handle(self: Arc<Self>, ctx: Ctx<Self>, action: Put) -> Result<()> {
        check_key(&action.key)?;
        check_value(&action.value)?;
        ctx.sql()
            .execute(
                "INSERT INTO kv (key, value) VALUES (?, ?)
                 ON CONFLICT (key) DO UPDATE
                 SET value = excluded.value, updated_at = CURRENT_TIMESTAMP",
                Some(vec![text(&action.key), text(&action.value)]),
            )
            .await?;
        Ok(())
    }
}

impl Handler<Delete> for CosmoState {
    async fn handle(self: Arc<Self>, ctx: Ctx<Self>, action: Delete) -> Result<bool> {
        check_key(&action.key)?;
        let result = ctx
            .sql()
            .execute(
                "DELETE FROM kv WHERE key = ? RETURNING key",
                Some(vec![text(&action.key)]),
            )
            .await?;
        Ok(!result.rows.is_empty())
    }
}

impl Handler<List> for CosmoState {
    async fn handle(self: Arc<Self>, ctx: Ctx<Self>, action: List) -> Result<Vec<String>> {
        // substr, not LIKE: a prefix holding % or _ stays literal.
        let result = ctx
            .sql()
            .execute(
                "SELECT key FROM kv WHERE substr(key, 1, length(?1)) = ?1 ORDER BY key LIMIT ?2",
                Some(vec![
                    text(&action.prefix),
                    BindParam::Integer(action.limit.clamp(1, MAX_LIST)),
                ]),
            )
            .await?;
        result
            .rows
            .into_iter()
            .map(|row| match row.into_iter().next() {
                Some(ColumnValue::Text(key)) => Ok(key),
                other => Err(anyhow!("expected a key, got {other:?}")),
            })
            .collect()
    }
}

/// The registry `serve` hosts.
pub fn registry() -> Registry {
    let mut registry = Registry::new();
    registry.register_actor::<CosmoState>(NAME);
    registry
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scopes_are_narrow() {
        assert!(check_scope("cosmo:planner-1").is_ok());
        for scope in ["", "a/b", "a b", &"a".repeat(MAX_SCOPE + 1)] {
            assert!(check_scope(scope).is_err(), "{scope:?}");
        }
    }

    #[test]
    fn keys_and_values_are_bounded() {
        assert!(check_key("plan/current step").is_ok());
        assert!(check_key("").is_err());
        assert!(check_key("a\nb").is_err());
        assert!(check_key(&"k".repeat(MAX_KEY + 1)).is_err());
        assert!(check_value(&"v".repeat(MAX_VALUE)).is_ok());
        assert!(check_value(&"v".repeat(MAX_VALUE + 1)).is_err());
    }
}
