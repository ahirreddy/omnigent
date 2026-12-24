//! Stream handlers called directly, for orders a running engine's queue does not produce.

use std::sync::Arc;
use std::sync::atomic::Ordering;

use futures::future::AbortHandle;

use super::*;
use crate::connection::UrlPolicy;
use crate::test_support::{FakeHandle, Harness};

#[test]
fn closing_stops_whatever_the_machine_left_behind() {
    let harness = Harness::new(UrlPolicy::Development);
    let (mut engine, _queue) = harness.idle_engine();
    engine.open_session("conv_a");
    let (timer, _registration) = AbortHandle::new_pair();
    let handle = Arc::new(FakeHandle::default());
    let driver = engine.drivers.get_mut("conv_a").unwrap();
    driver.timers.insert(99, timer.clone());
    driver.handles.insert(AttemptId(99), handle.clone());
    engine.close_session("conv_a");
    assert!(timer.is_aborted());
    assert_eq!(handle.cancels.load(Ordering::SeqCst), 1);
    assert!(engine.drivers.is_empty());
}

#[test]
fn a_stream_opened_for_a_session_that_closed_is_cancelled() {
    let harness = Harness::new(UrlPolicy::Development);
    let (mut engine, _queue) = harness.idle_engine();
    let handle = Arc::new(FakeHandle::default());
    engine.keep_stream_handle("gone", AttemptId(1), handle.clone());
    assert_eq!(handle.cancels.load(Ordering::SeqCst), 1);
}
