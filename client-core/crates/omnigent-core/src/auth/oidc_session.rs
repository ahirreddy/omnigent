//! Per-origin sign-out generations preventing stale renewals from reinstalling a session.

use std::collections::HashMap;

use crate::macros::{methods, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SignOutGenerations => "Per-origin sign-out count preventing stale renewals from reinstalling a session." { generations: HashMap<String, u64> }
}

impl SignOutGenerations {
    methods! {
        #[must_use] pub fn current(&self, origin: &str) -> u64 => "Generation to capture when work for `origin` starts." { self.generations.get(origin).copied().unwrap_or(0) }
        pub fn sign_out(&mut self, origin: &str) => "Records a sign-out of `origin`." { let g = self.generations.entry(origin.to_owned()).or_insert(0); *g = g.wrapping_add(1); }
        #[must_use] pub fn is_current(&self, generation: u64, origin: &str) -> bool => "Whether `generation` may still act for `origin`." { self.current(origin) == generation }
    }
}

#[cfg(test)]
mod tests {
    use super::SignOutGenerations;

    #[test]
    fn sign_out_advances_origin_generation() {
        let mut gens = SignOutGenerations::default();
        let before = gens.current("https://a.example.com");
        assert!(gens.is_current(before, "https://a.example.com"));
        gens.sign_out("https://a.example.com");
        assert!(!gens.is_current(before, "https://a.example.com"));
        assert!(gens.is_current(0, "https://b.example.com"));
    }
}
