//! `GET /v1/extensions`: installed extensions catalog.

#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of a private module; `pub` would trip rustc's unreachable_pub"
)]

use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_object, opt_str, req_str};
use crate::macros::{build, fmt, lut, methods, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionPage { pub id: String, pub title: String, pub route: String, pub view: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionNavigation { pub id: String, pub label: String, pub page: String, pub icon: Option<String>, pub order: i64 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionBundle { pub digest: String, pub script_url: String, pub style_url: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct Extension { pub id: String, pub display_name: String, pub version: String, pub permissions: Vec<String>, pub pages: Vec<ExtensionPage>, pub navigation: Vec<ExtensionNavigation>, pub bundle: Option<ExtensionBundle> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionNavigationEntry { pub extension_id: String, pub navigation: ExtensionNavigation, pub page: ExtensionPage }
}

impl Extension {
    methods! {
        #[must_use] pub fn page_at(&self, route: &str) -> Option<&ExtensionPage> => "The page at `route`." { self.pages.iter().find(|p| p.route == route) }
    }
}

#[must_use]
pub(crate) fn asset_path<'a>(url: &'a str, id: &str) -> Option<&'a str> {
    let (digest, name) = url
        .strip_prefix("/v1/extensions/")?
        .strip_prefix(id)?
        .strip_prefix("/assets/")?
        .split_once('/')?;
    (!digest.is_empty()
        && digest.bytes().all(|b| b.is_ascii_alphanumeric())
        && matches!(name, "extension.js" | "extension.css"))
    .then_some(url)
}

/// Extension `extension_id`'s page at `route`.
#[must_use]
pub fn resolve_page<'a>(
    extensions: &'a [Extension],
    extension_id: &str,
    route: &str,
) -> Option<(&'a Extension, &'a ExtensionPage)> {
    let ext = extensions.iter().find(|i| i.id == extension_id)?;
    Some((ext, ext.page_at(route)?))
}

methods! {
    /// The enabled extensions in a `/v1/extensions` body.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn decode_catalog(value: &Value) -> Result<Vec<Extension>, String> {
        let obj = as_object(value, "extension catalog")?;
        if opt_str(obj, "object")?.as_deref() != Some("list") { return Err("extension catalog is not a list".to_owned()); }
        let mut extensions = Vec::new();
        for (i, item) in opt_array(obj, "data")?.ok_or("`data` is missing")?.iter().enumerate() {
            if let Some(ext) = decode_extension(as_object(item, "extension")?).map_err(|d| fmt! { "extension {i}: {d}" })? {
                extensions.push(ext);
            }
        }
        Ok(extensions)
    }
    fn decode_extension(item: &Map<String, Value>) -> Result<Option<Extension>, String> {
        let id = req_str(item, "id")?;
        if !is_extension_id(&id) { return Err(fmt! { "`id` {id:?} is not an extension id" }); }
        if req_str(item, "status")? != "enabled" { return Ok(None); }
        let permissions = strings(item, "permissions")?;
        let mut pages = Vec::new();
        for p in opt_array(item, "pages")?.into_iter().flatten() {
            let p = as_object(p, "page")?;
            let route = req_str(p, "route")?;
            if !is_route(&route) { return Err(fmt! { "page route {route:?} is not one path segment" }); }
            pages.push(build! { ExtensionPage { id: non_empty(p, "id")?, title: req_str(p, "title")?, route, view: non_empty(p, "view")? } });
        }
        let mut navigation = Vec::new();
        for e in opt_array(item, "primary_navigation")?.into_iter().flatten() {
            let e = as_object(e, "navigation entry")?;
            let order = lut! { e.get("order");
                Some(Value::Number(n)) => n.as_i64().ok_or("`order` is not an integer")?;
                None | Some(Value::Null) => 0; Some(_) => return Err("`order` is not a number".to_owned());
            };
            navigation.push(build! { ExtensionNavigation { id: non_empty(e, "id")?, label: req_str(e, "label")?, page: non_empty(e, "page")?, icon: opt_str(e, "icon")?, order } });
        }
        navigation.sort_by(|l, r| l.order.cmp(&r.order).then(l.id.cmp(&r.id)));
        Ok(Some(build! { Extension {
            display_name: req_str(item, "display_name")?, version: opt_str(item, "version")?.unwrap_or_default(),
            bundle: bundle(item, &id)?, id, permissions, pages, navigation,
        } }))
    }
    fn bundle(item: &Map<String, Value>, id: &str) -> Result<Option<ExtensionBundle>, String> {
        let Some(b) = opt_object(item, "browser")? else { return Ok(None); };
        let (Some(digest), Some(script_url)) = (opt_str(b, "digest")?, opt_str(b, "script_url")?) else { return Ok(None); };
        let style_url = opt_str(b, "style_url")?;
        for url in std::iter::once(&script_url).chain(style_url.as_ref()) {
            if asset_path(url, id).is_none() { return Err(fmt! { "asset {url:?} is not one of this extension's assets" }); }
        }
        Ok(Some(build! { ExtensionBundle { digest, script_url, style_url } }))
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "extension_navigation_entries"))] pub fn navigation_entries(extensions: &[Extension]) -> Vec<ExtensionNavigationEntry> => "Sidebar entries sorted by `order` then id." {
        let mut entries: Vec<_> = extensions.iter().flat_map(|ext| ext.navigation.iter().filter_map(|nav| {
            let page = ext.pages.iter().find(|p| p.id == nav.page)?;
            Some(build! { ExtensionNavigationEntry { extension_id: ext.id.clone(), navigation: nav.clone(), page: page.clone() } })
        })).collect();
        entries.sort_by(|l, r| l.navigation.order.cmp(&r.navigation.order).then_with(|| l.navigation.id.cmp(&r.navigation.id)));
        entries
    }
    fn is_extension_id(id: &str) -> bool { id.contains('.') && is_route(id) }
    fn is_route(s: &str) -> bool {
        !s.is_empty() && s != "." && s != ".." && !s.contains(['/', '\\', '?', '#', '%']) && s.chars().all(|c| !c.is_control() && !c.is_whitespace())
    }
    fn non_empty(obj: &Map<String, Value>, key: &str) -> Result<String, String> {
        let v = req_str(obj, key)?;
        if v.is_empty() { return Err(fmt! { "`{key}` is empty" }); }
        Ok(v)
    }
    fn strings(obj: &Map<String, Value>, key: &str) -> Result<Vec<String>, String> {
        opt_array(obj, key)?.into_iter().flatten().map(|v| v.as_str().map(str::to_owned).ok_or_else(|| fmt! { "`{key}` has a value that is not a string" })).collect()
    }
}
