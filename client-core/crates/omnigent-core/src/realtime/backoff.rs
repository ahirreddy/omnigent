//! Reconnect backoff with injected jitter.

use super::link::{Disposition, LinkError};
use crate::macros::{build, methods, pub_enums, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct BackoffConfig { pub base_ms: u64, pub max_ms: u64 }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct RetryConfig { pub backoff: BackoffConfig, pub healthy_after_ms: u64, pub max_not_found_retries: u32 }
    #[derive(Debug, Clone)] pub struct SplitMix64 { state: u64 }
    #[derive(Debug, Clone)] pub(crate) struct Retry { config: RetryConfig, failures: u32, not_found: u32 }
}
pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub(crate) enum RetryDecision { Reconnect { delay_ms: u64, failures: u32 }, GiveUp }
    #[derive(Debug, Clone, PartialEq, Eq)] pub(crate) enum ReconnectStep {
        Reconnect { reason: LinkError, failures: u32, delay_ms: u64 },
        BudgetExhausted { last: LinkError, attempts: u32 },
        Unrecoverable(LinkError),
    }
}

impl Default for BackoffConfig {
    fn default() -> Self {
        build! { Self { base_ms: 250, max_ms: 5_000 } }
    }
}
impl Default for RetryConfig {
    fn default() -> Self {
        build! { Self { backoff: BackoffConfig::default(), healthy_after_ms: 5_000, max_not_found_retries: 10 } }
    }
}

impl BackoffConfig {
    methods! {
        #[must_use] pub fn cap_ms(&self, failures: u32) -> u64 => "The un-jittered cap after `failures` consecutive failures (`failures >= 1`)." {
            if failures == 0 { return 0; }
            self.base_ms.saturating_mul(2_u64.saturating_pow(failures - 1)).min(self.max_ms)
        }
        pub fn delay_ms(&self, failures: u32, jitter: &mut impl JitterSource) -> u64 => "The jittered delay after `failures` consecutive failures: uniform in `[cap/2, cap)`, and exactly `cap/2` when `cap` is 0 or 1." {
            let cap = self.cap_ms(failures);
            let half = cap / 2;
            half + (u64::from(jitter.next_u32()).saturating_mul(cap - half) >> 32)
        }
    }
}

/// A source of uniformly distributed random numbers for jitter.
pub trait JitterSource {
    /// The next uniformly distributed 32-bit value.
    fn next_u32(&mut self) -> u32;
}

impl SplitMix64 {
    methods! {
        #[must_use] pub const fn new(seed: u64) -> Self => "A generator starting from `seed`." { Self { state: seed } }
    }
}
impl JitterSource for SplitMix64 {
    fn next_u32(&mut self) -> u32 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut mixed = self.state;
        mixed = (mixed ^ (mixed >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        mixed = (mixed ^ (mixed >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        mixed ^= mixed >> 31;
        let [b0, b1, b2, b3, ..] = mixed.to_be_bytes();
        u32::from_be_bytes([b0, b1, b2, b3])
    }
}

impl Retry {
    methods! {
        pub(crate) const fn new(config: RetryConfig) -> Self { Self { config, failures: 0, not_found: 0 } }
        pub(crate) const fn reset(&mut self) { self.failures = 0; self.not_found = 0; }
        pub(crate) const fn on_live(&mut self) { self.not_found = 0; }
        pub(crate) fn after_loss(&mut self, error: &LinkError, live_for_ms: Option<u64>, jitter: &mut impl JitterSource) -> RetryDecision {
            match error.disposition() {
                Disposition::GiveUp => return RetryDecision::GiveUp,
                Disposition::RetryNotFound => {
                    self.not_found = self.not_found.saturating_add(1);
                    if self.not_found > self.config.max_not_found_retries { return RetryDecision::GiveUp; }
                }
                Disposition::Retry => self.not_found = 0,
            }
            if live_for_ms.is_some_and(|live| live >= self.config.healthy_after_ms) {
                self.failures = 0;
                return RetryDecision::Reconnect { delay_ms: 0, failures: 0 };
            }
            self.failures = self.failures.saturating_add(1);
            RetryDecision::Reconnect { delay_ms: self.config.backoff.delay_ms(self.failures, jitter), failures: self.failures }
        }
        pub(crate) fn plan_reconnect(&mut self, error: LinkError, live_for_ms: Option<u64>, max_reconnects: u32, jitter: &mut impl JitterSource) -> ReconnectStep {
            match self.after_loss(&error, live_for_ms, jitter) {
                RetryDecision::GiveUp => ReconnectStep::Unrecoverable(error),
                RetryDecision::Reconnect { failures, .. } if failures > max_reconnects => {
                    ReconnectStep::BudgetExhausted { last: error, attempts: failures - 1 }
                }
                RetryDecision::Reconnect { delay_ms, failures } => {
                    ReconnectStep::Reconnect { reason: error, failures, delay_ms }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::realtime::test_support::FixedJitter;
    use crate::testing::{chk, eqs, for_cases};

    #[test]
    fn backoff_jitter_splitmix_and_retry_policy() {
        use RetryDecision as D;
        let cfg = BackoffConfig::default();
        eqs! { (0..=8).map(|n| cfg.cap_ms(n)).collect::<Vec<_>>() => [0, 250, 500, 1_000, 2_000, 4_000, 5_000, 5_000, 5_000]; cfg.cap_ms(u32::MAX) => 5_000; }
        for_cases! { (n, seed, want) in { (1, 0, 125); (1, u32::MAX, 249); (9, 0, 2_500); (9, u32::MAX, 4_999); } {
            assert_eq!(cfg.delay_ms(n, &mut FixedJitter(seed)), want);
        }}
        let (mut a, mut b) = (SplitMix64::new(42), SplitMix64::new(42));
        for n in 1..32 {
            let (d, cap) = (cfg.delay_ms(n, &mut a), cfg.cap_ms(n));
            assert!(d == cfg.delay_ms(n, &mut b) && (cap / 2..cap).contains(&d));
        }
        assert_ne!(SplitMix64::new(1).next_u32(), SplitMix64::new(2).next_u32());
        let mut retry = Retry::new(
            build! { RetryConfig { max_not_found_retries: 2, ..RetryConfig::default() } },
        );
        let (mut j, eof, nf) = (
            FixedJitter(0),
            LinkError::EndOfStream,
            LinkError::HttpStatus { status: 404 },
        );
        for (up, delay_ms, failures) in [(None, 125, 1), (Some(4_999), 250, 2), (Some(5_000), 0, 0)]
        {
            assert_eq!(
                retry.after_loss(&eof, up, &mut j),
                D::Reconnect { delay_ms, failures }
            );
        }
        for _ in 0..2 {
            chk! { retry.after_loss(&nf, None, &mut j) => D::Reconnect { .. }; }
        }
        retry.after_loss(&eof, None, &mut j);
        for _ in 0..2 {
            chk! { retry.after_loss(&nf, None, &mut j) => D::Reconnect { .. }; }
        }
        assert_eq!(retry.after_loss(&nf, None, &mut j), D::GiveUp);
    }
}
