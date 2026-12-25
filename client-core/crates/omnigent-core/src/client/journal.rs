use futures::future::join_all;

use super::requests::{malformed, session_path};
use crate::session_journal::{JournalEntry, JournalPage, current_plan, merge_journal_entries};

const PAGE_SIZE: &str = "100";
const CATCH_UP_MAX_PAGES: usize = 5;

client_methods! {
    pub dispatched session_journal(&self, session_id: &str) -> Vec<JournalEntry> => {
        let newest = self.journal_page(session_id, &[("order", "desc".into()), ("limit", PAGE_SIZE.into())]).await?;
        let mut pages = vec![newest.data];
        if newest.has_more { pages.extend(self.plan_and_statuses(session_id).await?); }
        let lists: Vec<&[JournalEntry]> = pages.iter().map(Vec::as_slice).collect();
        let entries = merge_journal_entries(&lists);
        if current_plan(&entries).is_none() { return Ok(entries); }
        let boundary = self.run_boundary(session_id).await?;
        Ok(merge_journal_entries(&[&entries, &boundary]))
    };
    pub dispatched session_journal_since(&self, session_id: &str, after_id: &str) -> Option<Vec<JournalEntry>> => {
        let (mut entries, mut cursor) = (Vec::new(), after_id.to_owned());
        for _ in 0..CATCH_UP_MAX_PAGES {
            let page = self.journal_page(session_id, &[("order", "asc".into()), ("after", cursor.clone()), ("limit", PAGE_SIZE.into())]).await?;
            entries.extend(page.data);
            match page.last_id.filter(|_| page.has_more) {
                Some(next) => cursor = next,
                None => return Ok(Some(entries)),
            }
        }
        Ok(None)
    };
    async fn journal_page(&self, session_id: &str, query: &[(&str, String)]) -> JournalPage => {
        let path = session_path(session_id, "/journal")?;
        JournalPage::from_value(&self.get_json(&path, query).await?).map_err(malformed(&path))
    };
    async fn plan_and_statuses(&self, session_id: &str) -> Vec<Vec<JournalEntry>> => {
        let plan = self.journal_page(session_id, &[("kind", "plan".into()), ("order", "desc".into()), ("limit", "1".into())]).await?;
        let steps = plan.data.first().map(|p| p.steps.clone()).unwrap_or_default();
        let statuses = join_all(steps.iter().map(|step| async move {
            self.journal_page(session_id, &[("kind", "status".into()), ("step", step.id.clone()), ("order", "desc".into()), ("limit", "1".into())]).await
        })).await;
        let mut pages = vec![plan.data];
        for status in statuses { pages.push(status?.data); }
        Ok(pages)
    };
    async fn run_boundary(&self, session_id: &str) -> Vec<JournalEntry> => {
        let boundary = self.journal_page(session_id, &[("kind", "plan_status".into()), ("order", "desc".into()), ("limit", "1".into())]).await?;
        let Some(start) = boundary.data.first().filter(|s| s.workflow_id.is_some()) else { return Ok(boundary.data); };
        let origin = self.journal_page(session_id, &[("kind", "plan".into()), ("order", "asc".into()), ("after", start.id.clone()), ("limit", "1".into())]).await?;
        Ok(merge_journal_entries(&[&boundary.data, &origin.data]))
    };
}
