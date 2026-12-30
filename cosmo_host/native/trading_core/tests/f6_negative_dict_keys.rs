//! F-6 regression (PR #248 review round 1): a dictionary-encoded
//! column whose keys are negative must be an explicit error from
//! `events_from_batch`, never a wrap-around index or a panic.
//!
//! This lives in an integration test because constructing a
//! malicious dictionary array requires `DictionaryArray::new_unchecked`
//! (the safe constructors validate keys), and the `trading_core` lib
//! crate is `#![forbid(unsafe_code)]`. Malformed arrays like this can
//! still arrive at runtime: Arrow readers build arrays through
//! unchecked paths, so a crafted Parquet file in the warehouse could
//! present one to the replay scan.

#![cfg(feature = "iceberg-replay")]

use std::sync::Arc;

use arrow_array::{
    ArrayRef, DictionaryArray, Int32Array, RecordBatch, StringArray, TimestampMicrosecondArray,
};
use arrow_schema::TimeUnit;
use arrow_schema::{DataType, Field, Schema as ArrowSchema};
use trading_core::iceberg_archive::{events_from_batch, events_from_batch_capped, MAX_MAX_EVENTS};

fn batch_from_cols(cols: Vec<ArrayRef>) -> RecordBatch {
    let names = [
        "schema_version",
        "event_id",
        "kind",
        "source",
        "instrument",
        "chain",
        "event_ts",
        "ingest_ts",
        "confidence_bps",
        "payload_json",
    ];
    let schema = ArrowSchema::new(
        names
            .iter()
            .zip(&cols)
            .map(|(n, c)| Field::new(*n, c.data_type().clone(), true))
            .collect::<Vec<_>>(),
    );
    RecordBatch::try_new(Arc::new(schema), cols).expect("batch")
}

fn base_cols() -> Vec<ArrayRef> {
    vec![
        Arc::new(Int32Array::from(vec![1])),
        Arc::new(StringArray::from(vec!["e1"])),
        Arc::new(StringArray::from(vec!["price_tick"])),
        Arc::new(StringArray::from(vec!["dia"])),
        Arc::new(StringArray::from(vec!["PLUME"])),
        Arc::new(StringArray::from(vec!["ethereum"])),
        Arc::new(TimestampMicrosecondArray::from(vec![2_000_000])),
        Arc::new(TimestampMicrosecondArray::from(vec![2_000_000])),
        Arc::new(Int32Array::from(vec![10_000])),
        Arc::new(StringArray::from(vec![
            r#"{"price":"0.0088","quote":"USD"}"#,
        ])),
    ]
}

fn neg_dict<T: arrow_array::Array + 'static>(values: Arc<T>) -> ArrayRef {
    // SAFETY: deliberately constructing an out-of-contract dictionary
    // (key -1 with a 1-entry values array) to mimic a crafted-Parquet
    // input. The array is only read by `events_from_batch`, which must
    // reject the negative key before indexing.
    Arc::new(unsafe {
        DictionaryArray::<arrow_array::types::Int32Type>::new_unchecked(
            Int32Array::from(vec![-1]),
            values,
        )
    })
}

#[test]
fn negative_dictionary_key_in_string_column_is_an_error() {
    let mut cols = base_cols();
    cols[1] = neg_dict(Arc::new(StringArray::from(vec!["e1"])));
    let batch = batch_from_cols(cols);
    let e = events_from_batch(&batch).unwrap_err();
    assert!(e.contains("dictionary key -1 is negative"), "{e}");
}

#[test]
fn negative_dictionary_key_in_int_column_is_an_error() {
    let mut cols = base_cols();
    cols[8] = neg_dict(Arc::new(Int32Array::from(vec![10_000])));
    let _ = DataType::Int32;
    let _ = TimeUnit::Microsecond;
    let batch = batch_from_cols(cols);
    let e = events_from_batch(&batch).unwrap_err();
    assert!(e.contains("dictionary key -1 is negative"), "{e}");
}

fn oob_dict<T: arrow_array::Array + 'static>(key: i32, values: Arc<T>) -> ArrayRef {
    // SAFETY: same rationale as `neg_dict` — key 5 with a 1-entry values
    // array mimics a crafted-Parquet out-of-bounds dictionary key.
    Arc::new(unsafe {
        DictionaryArray::<arrow_array::types::Int32Type>::new_unchecked(
            Int32Array::from(vec![key]),
            values,
        )
    })
}

#[test]
fn out_of_bounds_dictionary_key_in_string_column_is_corruption_not_null() {
    let mut cols = base_cols();
    cols[1] = oob_dict(5, Arc::new(StringArray::from(vec!["e1"])));
    let batch = batch_from_cols(cols);
    let e = events_from_batch(&batch).unwrap_err();
    assert!(e.contains("dictionary key 5 out of bounds"), "{e}");
    assert!(!e.contains("is null"), "{e}");
}

#[test]
fn out_of_bounds_dictionary_key_in_int_column_is_corruption_not_null() {
    let mut cols = base_cols();
    cols[8] = oob_dict(5, Arc::new(Int32Array::from(vec![10_000])));
    let batch = batch_from_cols(cols);
    let e = events_from_batch(&batch).unwrap_err();
    assert!(e.contains("dictionary key 5 out of bounds"), "{e}");
    assert!(!e.contains("is null"), "{e}");
}

#[test]
fn uncapped_batch_conversion_is_rejected() {
    let batch = batch_from_cols(base_cols());
    let e = events_from_batch_capped(&batch, usize::MAX).unwrap_err();
    assert!(
        e.contains(&format!("max_rows must be <= {MAX_MAX_EVENTS}")),
        "{e}"
    );
    assert!(events_from_batch_capped(&batch, MAX_MAX_EVENTS + 1).is_err());
    assert!(events_from_batch_capped(&batch, 0).is_err());
    assert!(events_from_batch_capped(&batch, 1).is_ok());
}
