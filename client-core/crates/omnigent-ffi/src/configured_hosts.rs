//! Host alias keys from the local provider's TOML configuration.

/// Reads the names of the `instance` subtables without interpreting their settings.
/// Returns an empty list for an absent table and `None` for malformed configuration.
#[uniffi::export]
pub fn configured_host_aliases(document: String) -> Option<Vec<String>> {
    let root = document.parse::<toml::Table>().ok()?;
    let Some(instances) = root.get("instance") else {
        return Some(Vec::new());
    };
    instances
        .as_table()?
        .iter()
        .map(|(name, settings)| settings.as_table().map(|_| name.clone()))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::configured_host_aliases;

    #[test]
    fn reads_quoted_keys_and_ignores_other_settings() {
        let text = "[global]\ninstance = 'ignored'\n[instance.\"host_team.a\"]\ncode = 'tool'\n[instance.host]\n";
        let mut aliases = configured_host_aliases(text.into()).unwrap();
        aliases.sort();
        assert_eq!(aliases, ["host", "host_team.a"]);
        assert_eq!(configured_host_aliases("[global]".into()), Some(vec![]));
        assert_eq!(configured_host_aliases("[instance".into()), None);
        assert_eq!(configured_host_aliases("instance = 42".into()), None);
        assert_eq!(configured_host_aliases("instance.host = 1".into()), None);
    }
}
