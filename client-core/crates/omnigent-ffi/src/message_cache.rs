//! On-disk message cache and device read-mark store with serialized atomic writes and LRU eviction.

use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::mpsc::{self, Receiver, Sender};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use futures::channel::mpsc::UnboundedSender;
use omnigent_core::message_cache::{
    self as cache, CacheError, CacheScope, CachedFile, SavedConversation, SavedSessionList,
};
use omnigent_core::read_state::{DeviceReadMark, ReadMark};

use crate::cache_driver::SavedMsg;
use crate::engine::{Msg, lock};
use crate::macros::{debug_name, u64_of};
use crate::runtime::post;

const MARKS_ROLE: &str = "session read marks";
type Marks = BTreeMap<String, DeviceReadMark>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum CacheFailureScope {
    Session(String),
    List,
    Connection,
}

pub(crate) enum MarkEdit {
    Set(String, DeviceReadMark),
    Confirm(ReadMark, bool),
    Remove(Vec<String>),
}

impl MarkEdit {
    fn apply(self, marks: &mut Marks) -> bool {
        match self {
            Self::Set(id, mark) => marks.insert(id, mark) != Some(mark),
            Self::Confirm(mark, observed) => marks
                .get_mut(&mark.session_id)
                .is_some_and(|saved| saved.confirm(&mark, observed)),
            Self::Remove(ids) => {
                let before = marks.len();
                for id in ids {
                    marks.remove(&id);
                }
                marks.len() != before
            }
        }
    }
}

enum MarksJob {
    Read(Sender<Result<Marks, CacheError>>),
    Edit(MarkEdit, u64),
}

enum Job {
    Marks(CacheScope, MarksJob),
    Conversation(CacheScope, String, Box<SavedConversation>),
    List(CacheScope, SavedSessionList),
    LastAccount(CacheScope, u64),
    Endpoint(String, String, u64),
    Touch(CacheScope, String, u64),
    Discard(String, CacheFailureScope, &'static str),
    ForgetAccount(CacheScope),
    ForgetServer(String),
    #[cfg(test)]
    Flush(Sender<()>),
}

impl Job {
    fn replaced_file(&self) -> Option<String> {
        match self {
            Self::Conversation(scope, id, _) => Some(scope.conversation_path(id)),
            Self::List(scope, _) => Some(scope.list_path()),
            _ => None,
        }
    }
}

pub(crate) struct MessageCache {
    root: PathBuf,
    report: UnboundedSender<Msg>,
    cap: u64,
    writer: Mutex<Option<Sender<Job>>>,
}

debug_name!(MessageCache);

fn system_time(ms: u64) -> SystemTime {
    UNIX_EPOCH
        .checked_add(Duration::from_millis(ms))
        .unwrap_or(UNIX_EPOCH)
}

fn io_err(write: bool, what: &str, error: &io::Error) -> CacheError {
    let (what, cause) = (what.to_owned(), error.to_string());
    if write {
        CacheError::Write { what, cause }
    } else {
        CacheError::Read { what, cause }
    }
}

fn ignore_missing<T>(result: io::Result<T>, default: T) -> io::Result<T> {
    match result {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(default),
        other => other,
    }
}

impl MessageCache {
    pub(crate) fn new(root: impl Into<PathBuf>, report: UnboundedSender<Msg>) -> Self {
        Self::with_cap(root, report, cache::MAX_CACHE_BYTES)
    }

    pub(crate) fn with_cap(
        root: impl Into<PathBuf>,
        report: UnboundedSender<Msg>,
        cap: u64,
    ) -> Self {
        Self {
            root: root.into(),
            report,
            cap,
            writer: Mutex::new(None),
        }
    }

    fn read_decoded<T>(
        &self,
        path: String,
        role: &'static str,
        failure: impl FnOnce() -> CacheFailureScope,
        decode: impl FnOnce(&[u8]) -> Result<T, CacheError>,
    ) -> Result<Option<T>, CacheError> {
        let Some(bytes) = ignore_missing(fs::read(self.root.join(&path)).map(Some), None)
            .map_err(|e| io_err(false, role, &e))?
        else {
            return Ok(None);
        };
        decode(&bytes)
            .map(Some)
            .inspect_err(|_| self.discard(path, failure(), role))
    }

    pub(crate) fn read_conversation(
        &self,
        scope: &CacheScope,
        id: &str,
    ) -> Result<Option<SavedConversation>, CacheError> {
        self.read_decoded(
            scope.conversation_path(id),
            cache::CONVERSATION_ROLE,
            || CacheFailureScope::Session(id.to_owned()),
            |b| cache::decode_conversation(b, id),
        )
    }
    pub(crate) fn read_list(
        &self,
        scope: &CacheScope,
    ) -> Result<Option<SavedSessionList>, CacheError> {
        self.read_decoded(
            scope.list_path(),
            cache::LIST_ROLE,
            || CacheFailureScope::List,
            cache::decode_list,
        )
    }
    pub(crate) fn read_last_account(&self, key: &str) -> Result<Option<String>, CacheError> {
        self.read_decoded(
            cache::last_account_path(key),
            cache::ACCOUNT_ROLE,
            || CacheFailureScope::Connection,
            cache::decode_last_account,
        )
    }
    pub(crate) fn read_endpoint(&self, key: &str) -> Result<Option<String>, CacheError> {
        self.read_decoded(
            cache::endpoint_path(key),
            cache::ENDPOINT_ROLE,
            || CacheFailureScope::Connection,
            cache::decode_endpoint,
        )
    }
    pub(crate) fn read_marks(&self, scope: &CacheScope) -> Result<Marks, CacheError> {
        let (reply, res) = mpsc::channel();
        self.send(Job::Marks(scope.clone(), MarksJob::Read(reply)));
        res.recv().map_err(|_| {
            io_err(
                false,
                MARKS_ROLE,
                &io::Error::other("the cache writer stopped"),
            )
        })?
    }
    pub(crate) fn edit_marks(&self, scope: CacheScope, edit: MarkEdit, at_ms: u64) {
        self.send(Job::Marks(scope, MarksJob::Edit(edit, at_ms)));
    }
    pub(crate) fn save_endpoint(&self, key: &str, base_url: &str, at_ms: u64) {
        self.send(Job::Endpoint(key.to_owned(), base_url.to_owned(), at_ms));
    }
    pub(crate) fn save_conversation(&self, scope: &CacheScope, id: &str, saved: SavedConversation) {
        self.send(Job::Conversation(
            scope.clone(),
            id.to_owned(),
            Box::new(saved),
        ));
    }
    pub(crate) fn save_list(&self, scope: &CacheScope, list: SavedSessionList) {
        self.send(Job::List(scope.clone(), list));
    }
    pub(crate) fn save_last_account(&self, scope: &CacheScope, at_ms: u64) {
        self.send(Job::LastAccount(scope.clone(), at_ms));
    }
    pub(crate) fn touch_conversation(&self, scope: &CacheScope, id: &str, at_ms: u64) {
        self.send(Job::Touch(scope.clone(), id.to_owned(), at_ms));
    }
    pub(crate) fn discard(&self, path: String, failure: CacheFailureScope, what: &'static str) {
        self.send(Job::Discard(path, failure, what));
    }
    pub(crate) fn forget_account(&self, scope: &CacheScope) {
        self.send(Job::ForgetAccount(scope.clone()));
    }
    pub(crate) fn forget_server(&self, server_key: String) {
        self.send(Job::ForgetServer(server_key));
    }

    #[cfg(test)]
    pub(crate) fn flush(&self) {
        let (done, wait) = mpsc::channel();
        self.send(Job::Flush(done));
        wait.recv_timeout(Duration::from_secs(30))
            .expect("the message cache writer finished its jobs");
    }

    fn failed(&self, failure: CacheFailureScope, error: CacheError) {
        post(&self.report, Msg::Saved(SavedMsg::Failed(failure, error)));
    }

    fn send(&self, job: Job) {
        let mut writer = lock(&self.writer);
        let job = match writer.as_ref() {
            Some(sender) => match sender.send(job) {
                Ok(()) => return,
                Err(mpsc::SendError(job)) => job,
            },
            None => job,
        };
        let (sender, jobs) = mpsc::channel();
        let state = Writer::new(self.root.clone(), self.report.clone(), self.cap);
        match std::thread::Builder::new()
            .name("omnigent-message-cache".to_owned())
            .spawn(move || state.run(&jobs))
        {
            Ok(_) => {
                if let Err(mpsc::SendError(unsent)) = sender.send(job) {
                    drop((unsent, writer));
                    self.failed(
                        CacheFailureScope::Connection,
                        CacheError::Write {
                            what: "sessions".to_owned(),
                            cause: "the writer stopped".to_owned(),
                        },
                    );
                    return;
                }
                *writer = Some(sender);
            }
            Err(error) => {
                drop(writer);
                self.failed(
                    CacheFailureScope::Connection,
                    io_err(true, "sessions", &error),
                );
            }
        }
    }
}

static DISK_GENERATION: Mutex<u64> = Mutex::new(0);

struct Writer {
    root: PathBuf,
    report: UnboundedSender<Msg>,
    cap: u64,
    total: Option<u64>,
    last_failure: Option<CacheError>,
    temp_counter: u64,
    disk_generation: u64,
    last_frontier: Option<(String, String)>,
}

impl Writer {
    const fn new(root: PathBuf, report: UnboundedSender<Msg>, cap: u64) -> Self {
        Self {
            root,
            report,
            cap,
            total: None,
            last_failure: None,
            temp_counter: 0,
            disk_generation: 0,
            last_frontier: None,
        }
    }

    fn run(mut self, jobs: &Receiver<Job>) {
        while let Ok(first) = jobs.recv() {
            let mut batch = vec![first];
            batch.extend(jobs.try_iter());
            let replaced: Vec<_> = batch.iter().map(Job::replaced_file).collect();
            for (index, job) in batch.into_iter().enumerate() {
                let superseded = replaced.get(index).cloned().flatten().is_some_and(|file| {
                    replaced
                        .iter()
                        .skip(index + 1)
                        .any(|later| later.as_deref() == Some(file.as_str()))
                });
                if !superseded {
                    self.handle(job);
                }
            }
        }
    }

    fn handle(&mut self, job: Job) {
        let mut generation = lock(&DISK_GENERATION);
        if self.disk_generation != *generation {
            (self.total, self.last_frontier) = (None, None);
        }
        let changes_convs = matches!(
            &job,
            Job::Conversation(..) | Job::Discard(..) | Job::ForgetAccount(_) | Job::ForgetServer(_)
        );
        self.handle_locked(job);
        if changes_convs {
            *generation = generation.wrapping_add(1);
        }
        self.disk_generation = *generation;
    }

    fn write_encoded(
        &mut self,
        path: &str,
        at_ms: u64,
        role: &str,
        scope: CacheFailureScope,
        encoded: Result<Vec<u8>, CacheError>,
    ) {
        let res = encoded.and_then(|bytes| self.write(path, &bytes, at_ms, role).map(|_| ()));
        self.outcome(scope, res);
    }

    fn handle_locked(&mut self, job: Job) {
        match job {
            Job::Marks(scope, job) => self.handle_marks(&scope, job),
            Job::Conversation(scope, id, saved) => self.write_conversation(&scope, &id, *saved),
            Job::List(scope, list) => self.write_encoded(
                &scope.list_path(),
                list.saved_at_ms,
                cache::LIST_ROLE,
                CacheFailureScope::List,
                cache::encode_list(&list),
            ),
            Job::LastAccount(scope, at_ms) => self.write_encoded(
                &cache::last_account_path(scope.server_key()),
                at_ms,
                cache::ACCOUNT_ROLE,
                CacheFailureScope::Connection,
                cache::encode_last_account(scope.account_key(), at_ms),
            ),
            Job::Endpoint(server_key, base_url, at_ms) => self.write_encoded(
                &cache::endpoint_path(&server_key),
                at_ms,
                cache::ENDPOINT_ROLE,
                CacheFailureScope::Connection,
                cache::encode_endpoint(&base_url, at_ms),
            ),
            Job::Touch(scope, id, at_ms) => {
                let res = self.touch(&scope.conversation_path(&id), at_ms);
                self.outcome(CacheFailureScope::Session(id), res);
            }
            Job::Discard(path, failure, what) => {
                let res = remove_file(&self.root.join(path)).map_err(|e| io_err(true, what, &e));
                self.total = None;
                self.outcome(failure, res);
            }
            Job::ForgetAccount(scope) => {
                let res = self.forget_account(&scope);
                self.total = None;
                self.outcome(CacheFailureScope::Connection, res);
            }
            Job::ForgetServer(key) => {
                let res = ignore_missing(fs::remove_dir_all(self.root.join(&key)), ())
                    .map_err(|e| io_err(true, "this server's sessions", &e));
                self.total = None;
                self.outcome(CacheFailureScope::Connection, res);
            }
            #[cfg(test)]
            Job::Flush(done) => done.send(()).unwrap_or(()),
        }
    }

    fn handle_marks(&mut self, scope: &CacheScope, job: MarksJob) {
        let path = format!("{}/read-marks-v1.json", scope.account_dir());
        let marks = self.load_marks(&path);
        match job {
            MarksJob::Read(reply) => drop(reply.send(marks)),
            MarksJob::Edit(edit, at_ms) => {
                let marks = match marks {
                    Err(error @ CacheError::Corrupt { .. }) => {
                        self.report(CacheFailureScope::List, error);
                        Ok(Marks::new())
                    }
                    other => other,
                };
                let res = marks.and_then(|mut marks| {
                    if !edit.apply(&mut marks) {
                        return Ok(());
                    }
                    let bytes = serde_json::to_vec(&marks).map_err(|e| CacheError::Encode {
                        what: MARKS_ROLE.to_owned(),
                        cause: e.to_string(),
                    })?;
                    self.write(&path, &bytes, at_ms, MARKS_ROLE).map(|_| ())
                });
                self.outcome(CacheFailureScope::List, res);
            }
        }
    }

    fn load_marks(&self, path: &str) -> Result<Marks, CacheError> {
        let path = self.root.join(path);
        let Some(bytes) = ignore_missing(fs::read(&path).map(Some), None)
            .map_err(|e| io_err(false, MARKS_ROLE, &e))?
        else {
            return Ok(Marks::new());
        };
        serde_json::from_slice(&bytes).or_else(|e| {
            remove_file(&path).map_err(|err| io_err(true, MARKS_ROLE, &err))?;
            Err(CacheError::Corrupt {
                what: MARKS_ROLE.to_owned(),
                cause: e.to_string(),
            })
        })
    }

    fn write_conversation(
        &mut self,
        scope: &CacheScope,
        session_id: &str,
        mut saved: SavedConversation,
    ) {
        let path = scope.conversation_path(session_id);
        let covers_prior = self.last_frontier.as_ref().is_some_and(|(file, first)| {
            file == &path && saved.items().any(|item| &item.id == first)
        });
        if saved.older_cursor.is_some()
            && !covers_prior
            && saved.items().count() < cache::MAX_SAVED_ITEMS
        {
            match ignore_missing(fs::read(self.root.join(&path)).map(Some), None) {
                Ok(Some(bytes)) => match cache::decode_conversation(&bytes, session_id) {
                    Ok(prior) => saved.retain_older_from(&prior),
                    Err(e) => self.report(CacheFailureScope::Session(session_id.to_owned()), e),
                },
                Ok(None) => {}
                Err(e) => {
                    self.report(
                        CacheFailureScope::Session(session_id.to_owned()),
                        io_err(false, cache::CONVERSATION_ROLE, &e),
                    );
                    return;
                }
            }
        }
        let res = cache::encode_conversation(&saved).and_then(|bytes| {
            self.write(&path, &bytes, saved.saved_at_ms, cache::CONVERSATION_ROLE)
        });
        match res {
            Ok((prev, written)) => {
                self.last_failure = None;
                self.account_for(&path, prev, written);
                self.last_frontier = saved.items().next().map(|i| (path, i.id.clone()));
            }
            Err(e) => self.report(CacheFailureScope::Session(session_id.to_owned()), e),
        }
    }

    fn write(
        &mut self,
        relative: &str,
        bytes: &[u8],
        at_ms: u64,
        what: &str,
    ) -> Result<(u64, u64), CacheError> {
        let path = self.root.join(relative);
        let failed = |e: io::Error| io_err(true, what, &e);
        let parent = path
            .parent()
            .ok_or_else(|| failed(io::Error::other("the file has no folder")))?;
        fs::create_dir_all(parent).map_err(failed)?;
        let prev = ignore_missing(fs::metadata(&path).map(|m| m.len()), 0).map_err(failed)?;
        self.temp_counter = self.temp_counter.wrapping_add(1);
        let name = path
            .file_name()
            .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
        let temp = parent.join(format!(
            ".{name}.{}.{}.tmp",
            std::process::id(),
            self.temp_counter
        ));
        let written = File::create(&temp)
            .and_then(|mut f| {
                f.write_all(bytes)?;
                f.set_modified(system_time(at_ms))
            })
            .and_then(|()| fs::rename(&temp, &path));
        if let Err(error) = written {
            return Err(match remove_file(&temp) {
                Ok(()) => failed(error),
                Err(cleanup) => failed(io::Error::other(format!(
                    "{error}; its temporary file stayed: {cleanup}"
                ))),
            });
        }
        Ok((prev, u64_of(bytes.len())))
    }

    fn touch(&self, relative: &str, at_ms: u64) -> Result<(), CacheError> {
        let opened = ignore_missing(
            fs::OpenOptions::new()
                .write(true)
                .open(self.root.join(relative))
                .map(Some),
            None,
        )
        .map_err(|e| io_err(true, cache::CONVERSATION_ROLE, &e))?;
        if let Some(file) = opened {
            file.set_modified(system_time(at_ms))
                .map_err(|e| io_err(true, cache::CONVERSATION_ROLE, &e))?;
        }
        Ok(())
    }

    fn forget_account(&self, scope: &CacheScope) -> Result<(), CacheError> {
        ignore_missing(fs::remove_dir_all(self.root.join(scope.account_dir())), ())
            .map_err(|e| io_err(true, "this account's sessions", &e))?;
        let record = self.root.join(cache::last_account_path(scope.server_key()));
        let names_it = ignore_missing(fs::read(&record).map(Some), None)
            .map_err(|e| io_err(false, cache::ACCOUNT_ROLE, &e))?
            .is_some_and(|b| {
                cache::decode_last_account(&b).map_or(true, |a| a == scope.account_key())
            });
        if names_it {
            remove_file(&record).map_err(|e| io_err(true, cache::ACCOUNT_ROLE, &e))?;
        }
        Ok(())
    }

    fn account_for(&mut self, written_path: &str, previous: u64, written: u64) {
        let total = self.total.map_or(u64::MAX, |t| {
            t.saturating_sub(previous).saturating_add(written)
        });
        if total <= self.cap {
            self.total = Some(total);
        } else {
            self.evict(&self.root.join(written_path));
        }
    }

    fn evict(&mut self, keep: &Path) {
        let files = match self.conversation_files() {
            Ok(files) => files,
            Err(e) => {
                self.total = None;
                self.report(
                    CacheFailureScope::Connection,
                    io_err(false, "the saved sessions", &e),
                );
                return;
            }
        };
        let cached: Vec<_> = files
            .iter()
            .map(|(path, bytes, last_used_ms)| CachedFile {
                bytes: *bytes,
                last_used_ms: *last_used_ms,
                keep: path == keep,
            })
            .collect();
        let mut total = cached
            .iter()
            .fold(0_u64, |acc, f| acc.saturating_add(f.bytes));
        for index in cache::evictions(&cached, self.cap) {
            let Some((path, bytes, _)) = files.get(index) else {
                continue;
            };
            match remove_file(path) {
                Ok(()) => total = total.saturating_sub(*bytes),
                Err(e) => self.report(
                    CacheFailureScope::Connection,
                    io_err(true, cache::CONVERSATION_ROLE, &e),
                ),
            }
        }
        self.total = Some(total);
    }

    fn conversation_files(&self) -> io::Result<Vec<(PathBuf, u64, u64)>> {
        let mut files = Vec::new();
        for server in folders(&self.root)? {
            for account in folders(&server)? {
                let Some(entries) = ignore_missing(
                    fs::read_dir(account.join(cache::CONVERSATIONS_DIR)).map(Some),
                    None,
                )?
                else {
                    continue;
                };
                for entry in entries {
                    let entry = entry?;
                    let path = entry.path();
                    if path.extension().is_none_or(|ext| ext != "json") {
                        continue;
                    }
                    let meta = entry.metadata()?;
                    let used = meta
                        .modified()?
                        .duration_since(UNIX_EPOCH)
                        .map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX));
                    files.push((path, meta.len(), used));
                }
            }
        }
        Ok(files)
    }

    fn outcome(&mut self, failure: CacheFailureScope, result: Result<(), CacheError>) {
        match result {
            Ok(()) => self.last_failure = None,
            Err(error) => self.report(failure, error),
        }
    }

    fn report(&mut self, failure: CacheFailureScope, error: CacheError) {
        if self.last_failure.as_ref() != Some(&error) {
            self.last_failure = Some(error.clone());
            post(&self.report, Msg::Saved(SavedMsg::Failed(failure, error)));
        }
    }
}

fn folders(path: &Path) -> io::Result<Vec<PathBuf>> {
    let Some(entries) = ignore_missing(fs::read_dir(path).map(Some), None)? else {
        return Ok(Vec::new());
    };
    let mut out = Vec::new();
    for entry in entries {
        let entry = entry?;
        if entry.file_type()?.is_dir() {
            out.push(entry.path());
        }
    }
    Ok(out)
}

fn remove_file(path: &Path) -> io::Result<()> {
    ignore_missing(fs::remove_file(path), ())
}
