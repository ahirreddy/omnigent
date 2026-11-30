//! Device read marks are small per-session edits. Merge them under the cache writer's disk lock
//! so two windows saving different sessions cannot replace one another's marks.

use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::sync::mpsc::{self, Sender};

use omnigent_core::message_cache::{CacheError, CacheScope};
use omnigent_core::read_state::{DeviceReadMark, ReadMark};

use super::{CacheFailureScope, Job, MessageCache, Writer, read_error, remove_file, write_error};

const ROLE: &str = "session read marks";

type Marks = BTreeMap<String, DeviceReadMark>;

pub(crate) enum MarkEdit {
    Set(String, DeviceReadMark),
    Confirm { mark: ReadMark, observed: bool },
    Remove(Vec<String>),
}

impl MarkEdit {
    fn apply(self, marks: &mut Marks) -> bool {
        match self {
            Self::Set(id, mark) => marks.insert(id, mark) != Some(mark),
            Self::Confirm { mark, observed } => marks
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

pub(super) enum MarksJob {
    Read(Sender<Result<Marks, CacheError>>),
    Edit(MarkEdit, u64),
}

impl MessageCache {
    pub(crate) fn read_marks(&self, scope: &CacheScope) -> Result<Marks, CacheError> {
        // Queue behind any marks this cache just accepted, including during an immediate reconnect.
        let (reply, result) = mpsc::channel();
        self.send(Job::Marks {
            scope: scope.clone(),
            job: MarksJob::Read(reply),
        });
        result
            .recv()
            .map_err(|_| read_error(ROLE, &io::Error::other("the cache writer stopped")))?
    }

    pub(crate) fn edit_marks(&self, scope: CacheScope, edit: MarkEdit, at_ms: u64) {
        self.send(Job::Marks {
            scope,
            job: MarksJob::Edit(edit, at_ms),
        });
    }
}

impl Writer {
    pub(super) fn handle_marks(&mut self, scope: &CacheScope, job: MarksJob) {
        let path = format!("{}/read-marks-v1.json", scope.account_dir());
        let marks = self.load_marks(&path);
        match job {
            MarksJob::Read(reply) => {
                drop(reply.send(marks));
            }
            MarksJob::Edit(edit, at_ms) => {
                let marks = match marks {
                    Err(error @ CacheError::Corrupt { .. }) => {
                        self.report(CacheFailureScope::List, error);
                        Ok(Marks::new())
                    }
                    other => other,
                };
                let result = marks.and_then(|mut marks| {
                    if !edit.apply(&mut marks) {
                        return Ok(());
                    }
                    let bytes = serde_json::to_vec(&marks).map_err(|error| CacheError::Encode {
                        what: ROLE.to_owned(),
                        cause: error.to_string(),
                    })?;
                    self.write(&path, &bytes, at_ms, ROLE).map(|_| ())
                });
                self.outcome(CacheFailureScope::List, result);
            }
        }
    }

    fn load_marks(&self, path: &str) -> Result<Marks, CacheError> {
        let path = self.root.join(path);
        match fs::read(&path) {
            Ok(bytes) => serde_json::from_slice(&bytes).or_else(|error| {
                remove_file(&path).map_err(|error| write_error(ROLE, &error))?;
                Err(CacheError::Corrupt {
                    what: ROLE.to_owned(),
                    cause: error.to_string(),
                })
            }),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Marks::new()),
            Err(error) => Err(read_error(ROLE, &error)),
        }
    }
}
