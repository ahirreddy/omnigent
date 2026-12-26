//! `GET /v1/extensions`: installed extensions catalog.

#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of a private module; `pub` would trip rustc's unreachable_pub"
)]

use serde_json::Value;

use crate::json::Obj;
use crate::macros::{build, decode_obj, fmt, methods, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionPage { pub id: String, pub title: String, pub route: String, pub view: String }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionNavigation { pub id: String, pub label: String, pub page: String, pub icon: Option<String>, pub order: i64 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionBundle { pub digest: String, pub script_url: String, pub style_url: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct Extension { pub id: String, pub display_name: String, pub version: String, pub permissions: Vec<String>, pub pages: Vec<ExtensionPage>, pub navigation: Vec<ExtensionNavigation>, pub bundle: Option<ExtensionBundle> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ExtensionNavigationEntry { pub extension_id: String, pub navigation: ExtensionNavigation, pub page: ExtensionPage }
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

methods! {
    /// The enabled extensions in a `/v1/extensions` body.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn decode_catalog(value: &Value) -> Result<Vec<Extension>, String> {
        let obj = Obj::of(value, "extension catalog")?;
        if obj.str("object")?.as_deref() != Some("list") { return Err("extension catalog is not a list".to_owned()); }
        let mut extensions = Vec::new();
        for (i, item) in obj.req_arr("data")?.iter().enumerate() {
            if let Some(ext) = decode_extension(Obj::of(item, "extension")?).map_err(|d| fmt! { "extension {i}: {d}" })? {
                extensions.push(ext);
            }
        }
        Ok(extensions)
    }
    fn decode_extension(item: Obj<'_>) -> Result<Option<Extension>, String> {
        let id = item.req_str("id")?;
        if !is_extension_id(&id) { return Err(fmt! { "`id` {id:?} is not an extension id" }); }
        if item.req_str("status")? != "enabled" { return Ok(None); }
        let pages = item.map_objs("pages", |p| {
            let route = p.req_str("route")?;
            if !is_route(&route) { return Err(fmt! { "page route {route:?} is not one path segment" }); }
            decode_obj! { p => ExtensionPage { id = non_empty(p, "id")?, title: req_str, =route, view = non_empty(p, "view")? } }
        })?;
        let mut navigation = item.map_objs("primary_navigation", |e| {
            decode_obj! { e => ExtensionNavigation { id = non_empty(e, "id")?, label: req_str, page = non_empty(e, "page")?, icon: str, order: i64 } }
        })?;
        navigation.sort_by(|l, r| l.order.cmp(&r.order).then(l.id.cmp(&r.id)));
        decode_obj! { item => Extension {
            display_name: req_str, version: str_or, bundle = bundle(item, &id)?,
            =id, permissions: strs, =pages, =navigation,
        } }.map(Some)
    }
    fn bundle(item: Obj<'_>, id: &str) -> Result<Option<ExtensionBundle>, String> {
        let Some(b) = item.obj("browser")? else { return Ok(None); };
        let (Some(digest), Some(script_url)) = (b.str("digest")?, b.str("script_url")?) else { return Ok(None); };
        let style_url = b.str("style_url")?;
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
    fn non_empty(obj: Obj<'_>, key: &str) -> Result<String, String> {
        let v = obj.req_str(key)?;
        if v.is_empty() { return Err(fmt! { "`{key}` is empty" }); }
        Ok(v)
    }
}
