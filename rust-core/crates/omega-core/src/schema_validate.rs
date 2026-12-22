//! A JSON Schema subset validator for tool-call arguments (O-4).
//!
//! oh-my-pi validates tool arguments with TypeBox/AJV on the TypeScript
//! side (`tool-arguments.ts` over `validateToolArguments`); the Rust
//! core cannot take that dependency, so this module implements the
//! subset of JSON Schema the tool roster's parameter schemas actually
//! use, with a **fixed error vocabulary**: the pure-Python fallback in
//! `omega_prime/native/fallback.py` implements the identical subset
//! with byte-identical messages, and the conformance suite diffs them.
//!
//! Supported: `type` (single or list), `enum`, `const`, numeric bounds
//! (`minimum`/`maximum`/`exclusiveMinimum`/`exclusiveMaximum`),
//! string lengths, array `items` (single schema) + `minItems`/
//! `maxItems`, object `properties`/`required`/`additionalProperties`
//! (boolean or schema), and the combinators `allOf`/`anyOf`/`oneOf`/
//! `not`. Anything else (`pattern`, `format`, `$ref`, …) is ignored —
//! standard JSON Schema behaviour for unknown keywords. Validation
//! stops at the first error; iteration order is sorted-key order on
//! both sides so the first error is the same error.

use serde_json::Value;

/// The JSON type name of a value, in the shared error vocabulary.
/// Integral numbers report as `integer` (JSON Schema semantics).
pub fn json_type(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "boolean",
        Value::Number(n) => {
            if n.is_i64() || n.is_u64() || n.as_f64().is_some_and(|f| f.fract() == 0.0) {
                "integer"
            } else {
                "number"
            }
        }
        Value::String(_) => "string",
        Value::Array(_) => "array",
        Value::Object(_) => "object",
    }
}

fn type_matches(expected: &str, value: &Value) -> bool {
    match expected {
        "integer" => json_type(value) == "integer",
        "number" => matches!(value, Value::Number(_)),
        other => json_type(value) == other,
    }
}

fn fmt_num(n: &serde_json::Number) -> String {
    n.to_string()
}

/// Validate `value` against `schema`. `keep_unknown_root_keys` relaxes
/// the root object's `additionalProperties: false` (oh-my-pi's lenient
/// mode keeps unknown root keys a closed schema would heal away); it
/// applies at the root only.
pub fn validate(schema: &Value, value: &Value, keep_unknown_root_keys: bool) -> Result<(), String> {
    validate_at(schema, value, "$", keep_unknown_root_keys)
}

fn validate_at(
    schema: &Value,
    value: &Value,
    path: &str,
    keep_unknown_root_keys: bool,
) -> Result<(), String> {
    let Some(schema) = schema.as_object() else {
        // Boolean schemas: `true` accepts everything, `false` nothing.
        return match schema.as_bool() {
            Some(false) => Err(format!("{path}: value is not allowed")),
            _ => Ok(()),
        };
    };

    if let Some(expected) = schema.get("type") {
        let names: Vec<&str> = match expected {
            Value::String(s) => vec![s.as_str()],
            Value::Array(items) => items.iter().filter_map(Value::as_str).collect(),
            _ => vec![],
        };
        if !names.is_empty() && !names.iter().any(|name| type_matches(name, value)) {
            return Err(format!(
                "{path}: expected {}, got {}",
                names.join(" or "),
                json_type(value)
            ));
        }
    }

    if let Some(constant) = schema.get("const") {
        if constant != value {
            return Err(format!("{path}: value does not equal the const value"));
        }
    }

    if let Some(options) = schema.get("enum").and_then(Value::as_array) {
        if !options.iter().any(|option| option == value) {
            return Err(format!("{path}: value is not one of the allowed values"));
        }
    }

    if let Some(subs) = schema.get("allOf").and_then(Value::as_array) {
        for sub in subs {
            validate_at(sub, value, path, false)?;
        }
    }
    if let Some(subs) = schema.get("anyOf").and_then(Value::as_array) {
        if !subs
            .iter()
            .any(|sub| validate_at(sub, value, path, false).is_ok())
        {
            return Err(format!("{path}: value does not match any of the anyOf schemas"));
        }
    }
    if let Some(subs) = schema.get("oneOf").and_then(Value::as_array) {
        let matches = subs
            .iter()
            .filter(|sub| validate_at(sub, value, path, false).is_ok())
            .count();
        if matches != 1 {
            return Err(format!(
                "{path}: value does not match exactly one of the oneOf schemas"
            ));
        }
    }
    if let Some(sub) = schema.get("not") {
        if validate_at(sub, value, path, false).is_ok() {
            return Err(format!("{path}: value matches the forbidden schema"));
        }
    }

    if let Value::Number(n) = value {
        let x = n.as_f64().unwrap_or(0.0);
        if let Some(min) = schema.get("minimum").and_then(Value::as_f64) {
            if x < min {
                return Err(format!(
                    "{path}: value is less than minimum {}",
                    fmt_num(schema["minimum"].as_number().expect("checked"))
                ));
            }
        }
        if let Some(max) = schema.get("maximum").and_then(Value::as_f64) {
            if x > max {
                return Err(format!(
                    "{path}: value is greater than maximum {}",
                    fmt_num(schema["maximum"].as_number().expect("checked"))
                ));
            }
        }
        if let Some(min) = schema.get("exclusiveMinimum").and_then(Value::as_f64) {
            if x <= min {
                return Err(format!(
                    "{path}: value is not greater than exclusiveMinimum {}",
                    fmt_num(schema["exclusiveMinimum"].as_number().expect("checked"))
                ));
            }
        }
        if let Some(max) = schema.get("exclusiveMaximum").and_then(Value::as_f64) {
            if x >= max {
                return Err(format!(
                    "{path}: value is not less than exclusiveMaximum {}",
                    fmt_num(schema["exclusiveMaximum"].as_number().expect("checked"))
                ));
            }
        }
    }

    if let Value::String(s) = value {
        let len = s.chars().count() as u64;
        if let Some(min) = schema.get("minLength").and_then(Value::as_u64) {
            if len < min {
                return Err(format!("{path}: string shorter than minLength {min}"));
            }
        }
        if let Some(max) = schema.get("maxLength").and_then(Value::as_u64) {
            if len > max {
                return Err(format!("{path}: string longer than maxLength {max}"));
            }
        }
    }

    if let Value::Array(items) = value {
        if let Some(min) = schema.get("minItems").and_then(Value::as_u64) {
            if (items.len() as u64) < min {
                return Err(format!("{path}: fewer than minItems {min} items"));
            }
        }
        if let Some(max) = schema.get("maxItems").and_then(Value::as_u64) {
            if (items.len() as u64) > max {
                return Err(format!("{path}: more than maxItems {max} items"));
            }
        }
        if let Some(item_schema) = schema.get("items") {
            if item_schema.is_object() || item_schema.is_boolean() {
                for (index, item) in items.iter().enumerate() {
                    validate_at(item_schema, item, &format!("{path}[{index}]"), false)?;
                }
            }
        }
    }

    if let Value::Object(map) = value {
        if let Some(required) = schema.get("required").and_then(Value::as_array) {
            for key in required.iter().filter_map(Value::as_str) {
                if !map.contains_key(key) {
                    return Err(format!("{path}: missing required property '{key}'"));
                }
            }
        }
        let properties = schema.get("properties").and_then(Value::as_object);
        if let Some(properties) = properties {
            let mut keys: Vec<&String> = properties.keys().collect();
            keys.sort();
            for key in keys {
                if let Some(item) = map.get(key) {
                    validate_at(&properties[key], item, &format!("{path}.{key}"), false)?;
                }
            }
        }
        if let Some(additional) = schema.get("additionalProperties") {
            let known: Vec<&str> = properties
                .map(|p| p.keys().map(String::as_str).collect())
                .unwrap_or_default();
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort();
            for key in keys {
                if known.contains(&key.as_str()) {
                    continue;
                }
                match additional {
                    Value::Bool(false) => {
                        if !(keep_unknown_root_keys && path == "$") {
                            return Err(format!("{path}: unknown property '{key}'"));
                        }
                    }
                    Value::Bool(true) => {}
                    sub => {
                        validate_at(sub, &map[key], &format!("{path}.{key}"), false)?;
                    }
                }
            }
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn type_and_required() {
        let schema = json!({"type": "object", "required": ["path"],
                            "properties": {"path": {"type": "string"}}});
        assert_eq!(
            validate(&schema, &json!({}), false),
            Err("$: missing required property 'path'".to_string())
        );
        assert_eq!(
            validate(&schema, &json!({"path": 3}), false),
            Err("$.path: expected string, got integer".to_string())
        );
        assert!(validate(&schema, &json!({"path": "x"}), false).is_ok());
    }

    #[test]
    fn unknown_property_and_lenient_root() {
        let schema = json!({"type": "object", "additionalProperties": false,
                            "properties": {"a": {"type": "integer"}}});
        let value = json!({"a": 1, "b": 2});
        assert_eq!(
            validate(&schema, &value, false),
            Err("$: unknown property 'b'".to_string())
        );
        assert!(validate(&schema, &value, true).is_ok());
    }

    #[test]
    fn bounds_and_combinators() {
        let schema = json!({"type": "integer", "minimum": 2, "maximum": 4});
        assert_eq!(
            validate(&schema, &json!(1), false),
            Err("$: value is less than minimum 2".to_string())
        );
        assert!(validate(&schema, &json!(3), false).is_ok());
        let any = json!({"anyOf": [{"type": "string"}, {"type": "boolean"}]});
        assert!(validate(&any, &json!(true), false).is_ok());
        assert!(validate(&any, &json!(3), false).is_err());
    }
}
