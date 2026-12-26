//! Runs module scripts in a web view of the host's, whose process is not the packet tunnel's: the
//! system ends the tunnel at 50 MiB, and a script takes many times the body it reads.
//!
//! `tool/ios_core_manifest.py` makes it a child of upstream's `quickjs/run.rs`. What a script sees is
//! upstream's prelude; `script_worker.js` stands in for the native half, and asks here.

use std::ffi::{CStr, c_char, c_void};
use std::hash::{BuildHasher, RandomState};
use std::sync::atomic::AtomicU64;
use std::sync::{LazyLock, Mutex, OnceLock};

use concord_common::Tasks;
use concord_common::sync::lock;
use tokio::sync::oneshot;

use super::super::bytecode::compile_script;
use super::*;

const PAGE: &str = include_str!("script_page.html");
const FRAME: &str = include_str!("script_frame.html");
const WORKER: &str = include_str!("script_worker.js");
const LOST: &str = "the system ended the process scripts run in";

/// Of a body on its way to the worker, as long as its own of one on its way back.
const PIECE: usize = 512 << 10;

const TEXT: u16 = 200;
const BYTES: u16 = 201;
const DONE: u16 = 200;
const NOTHING: u16 = 202;
const GONE: u16 = 410;

type Start = extern "C" fn(run: u64, program: u64);
type Stop = extern "C" fn(run: u64);
type Answer = extern "C" fn(
    context: *mut c_void,
    status: u16,
    head: *const u8,
    head_len: usize,
    body: *const u8,
    body_len: usize,
);

struct Host {
    start: Start,
    stop: Stop,
}

/// None: the web view was lost.
type Outcome = Option<Result<ScriptResult, ScriptError>>;

struct Run {
    setup: Mutex<Setup>,
    program: Arc<Compiled>,
    outcome: Mutex<Option<oneshot::Sender<Outcome>>>,
    parts: Mutex<Vec<u8>>,
    client: Arc<Client>,
    fetches: Tasks,
}

static HOST: OnceLock<Host> = OnceLock::new();
static RUNS: LazyLock<Mutex<HashMap<u64, Arc<Run>>>> = LazyLock::new(Mutex::default);
static NEXT: AtomicU64 = AtomicU64::new(1);
static NAMES: LazyLock<RandomState> = LazyLock::new(RandomState::new);

pub(super) fn active() -> bool {
    HOST.get().is_some()
}

pub(crate) fn kept(source: &str, bytecode: Vec<u8>) -> Vec<u8> {
    let Some(host) = HOST.get() else {
        return bytecode;
    };
    let program = document(source.as_bytes());
    if program != 0 {
        (host.start)(0, program);
    }
    source.as_bytes().to_vec()
}

fn document(source: &[u8]) -> u64 {
    const PARSER: &[u8] = b"DOMParser";
    if source.windows(PARSER.len()).any(|part| part == PARSER) {
        NAMES.hash_one(source).max(1)
    } else {
        0
    }
}

struct Listed(u64);

impl Drop for Listed {
    fn drop(&mut self) {
        lock(&RUNS).remove(&self.0);
        if let Some(host) = HOST.get() {
            (host.stop)(self.0);
        }
    }
}

/// Gives `setup` back, for the engine in this process, when the web view was lost before the script
/// started.
pub(super) async fn execute(
    setup: Setup,
    invocation: &ScriptInvocation,
    trust: Arc<TrustStore>,
    pool: &Arc<BodyPool>,
) -> Result<Result<ScriptResult, ScriptError>, Setup> {
    let run = invocation.dial.tasks();
    let ended = run.child_token();
    let fetches = run.with_stop(ended.clone());
    let _ended = ended.drop_guard();
    let (outcome, result) = oneshot::channel();
    let run = Arc::new(Run {
        program: setup.program.clone(),
        client: Arc::new(Client {
            dial: invocation.dial.clone(),
            trust,
            max_body: invocation.max_body_size,
            pool: pool.clone(),
            tasks: fetches.clone(),
        }),
        setup: Mutex::new(setup),
        parts: Mutex::default(),
        outcome: Mutex::new(Some(outcome)),
        fetches,
    });
    let id = NAMES.hash_one(NEXT.fetch_add(1, Ordering::Relaxed)).max(1);
    lock(&RUNS).insert(id, run.clone());
    let listed = Listed(id);
    if let Some(host) = HOST.get() {
        (host.start)(id, document(&run.program.bytecode));
    }
    let cancelled = || Some(Err(ScriptError(CANCELLED.to_string())));
    if let Some(result) = result.await.unwrap_or_else(|_| cancelled()) {
        return Ok(result);
    }
    drop(listed);
    match Arc::into_inner(run).and_then(|run| run.setup.into_inner().ok()) {
        Some(setup) if !setup.input.is_empty() => compiled(setup),
        _ => Ok(Err(ScriptError(LOST.to_string()))),
    }
}

fn compiled(mut setup: Setup) -> Result<Result<ScriptResult, ScriptError>, Setup> {
    let source = std::str::from_utf8(&setup.program.bytecode).unwrap_or_default();
    match compile_script(source, setup.memory_limit as usize) {
        Ok(bytecode) => {
            setup.program = Arc::new(Compiled {
                bytecode,
                ..*setup.program
            });
            Err(setup)
        }
        Err(err) => Ok(Err(ScriptError(err.into()))),
    }
}

/// The host's answer to one request, given exactly once.
struct Pending {
    context: *mut c_void,
    answer: Option<Answer>,
}

#[allow(
    unsafe_code,
    reason = "the host's context may be answered from any thread"
)]
// SAFETY: the host hands the context over for one answer and takes it on whichever thread that is.
unsafe impl Send for Pending {}

impl Pending {
    fn give(mut self, status: u16, head: &[u8], body: &[u8]) {
        self.call(status, head, body);
    }

    fn call(&mut self, status: u16, head: &[u8], body: &[u8]) {
        if let Some(answer) = self.answer.take() {
            answer(
                self.context,
                status,
                head.as_ptr(),
                head.len(),
                body.as_ptr(),
                body.len(),
            );
        }
    }

    fn body(self, head: &str, body: Option<&Body>) {
        match body {
            Some(body) => {
                let status = if body.binary { BYTES } else { TEXT };
                self.give(status, head.as_bytes(), &body.data);
            }
            None => self.give(NOTHING, head.as_bytes(), &[]),
        }
    }

    fn whether(self, done: bool) {
        self.give(if done { DONE } else { NOTHING }, &[], &[]);
    }
}

impl Drop for Pending {
    fn drop(&mut self) {
        self.call(GONE, &[], &[]);
    }
}

fn split(data: &[u8]) -> Option<(&str, Option<&[u8]>)> {
    let (size, rest) = data.split_first_chunk::<4>()?;
    let (head, rest) = rest.split_at_checked(u32::from_le_bytes(*size) as usize)?;
    let (marked, body) = rest.split_first()?;
    Some((
        std::str::from_utf8(head).ok()?,
        (*marked == 1).then_some(body),
    ))
}

impl Run {
    fn end(&self, result: Outcome) {
        if let Some(outcome) = lock(&self.outcome).take() {
            let _ = outcome.send(result);
        }
    }

    fn source(&self) -> &str {
        std::str::from_utf8(&self.program.bytecode).unwrap_or_default()
    }

    fn serve(&self, op: &str, data: &[u8], pending: Pending) {
        let text = std::str::from_utf8(data).unwrap_or_default();
        match op {
            "input" => {
                let input = std::mem::take(&mut lock(&self.setup).input);
                pending.give(TEXT, &[], input.as_bytes());
            }
            "body" => {
                let from = text.parse().unwrap_or(0);
                self.piece(from, pending);
            }
            "prelude" => {
                let layer = if lock(&self.setup).quantumult {
                    QUANTUMULT
                } else {
                    ""
                };
                pending.give(TEXT, &[], [PRELUDE, layer].join("\n").as_bytes());
            }
            "program" => pending.give(TEXT, &[], self.source().as_bytes()),
            "wrapped" => {
                let source = format!("(function(){{{}\n}})()", self.source());
                pending.give(TEXT, &[], source.as_bytes());
            }
            // One that awaits at its top level, and may return there too.
            "awaited" => {
                let source = format!(
                    "globalThis.__awaited = (async function(){{{}\n}})()",
                    self.source()
                );
                pending.give(TEXT, &[], source.as_bytes());
            }
            "read" => match self.store().read(text) {
                Some(value) => pending.give(TEXT, &[], value.as_bytes()),
                None => pending.whether(false),
            },
            "write" => pending.whether(split(data).is_some_and(|(key, value)| {
                let value = std::str::from_utf8(value.unwrap_or_default());
                value.is_ok_and(|value| self.store().write(key, value))
            })),
            "remove" => pending.whether(self.store().remove(text)),
            "ungzip" => match ungzip(data, self.client.max_body) {
                Some(plain) => pending.give(BYTES, &[], &plain),
                None => pending.whether(false),
            },
            "log" => {
                if let Some((level, line)) = split(data) {
                    self.log(level, line.unwrap_or_default());
                }
                pending.whether(true);
            }
            "notify" => {
                if let Ok([title, subtitle, body, url]) = serde_json::from_str::<[String; 4]>(text)
                {
                    emit_notification(&lock(&self.setup), title, subtitle, body, url);
                }
                pending.whether(true);
            }
            "http" => self.fetch(data, pending),
            "put" => {
                if let Some((size, Some(part))) = split(data) {
                    let mut parts = lock(&self.parts);
                    if parts.is_empty() {
                        parts.reserve_exact(size.parse().unwrap_or(0));
                    }
                    parts.extend_from_slice(part);
                }
                pending.whether(true);
            }
            "done" => {
                self.end(Some(match split(data) {
                    Some((json, body)) => {
                        let body = body.map(|_| std::mem::take(&mut *lock(&self.parts)));
                        parse_result(json, body).map_err(ScriptError)
                    }
                    None => Err(ScriptError("the script's result is unreadable".to_string())),
                }));
                pending.whether(true);
            }
            "fail" => {
                self.end(Some(Err(ScriptError(text.to_string()))));
                pending.whether(true);
            }
            _ => {}
        }
    }

    /// The message's body from `from` on, let go with its last piece.
    fn piece(&self, from: usize, pending: Pending) {
        let mut setup = lock(&self.setup);
        let Some(body) = &setup.body else {
            return pending.whether(false);
        };
        let to = body.data.len().min(from.saturating_add(PIECE));
        let status = if body.binary { BYTES } else { TEXT };
        let size = body.data.len().to_string();
        pending.give(
            status,
            size.as_bytes(),
            body.data.get(from..to).unwrap_or_default(),
        );
        if to == body.data.len() {
            setup.body = None;
        }
    }

    fn store(&self) -> Arc<Store> {
        lock(&self.setup).store.clone()
    }

    fn log(&self, level: &str, line: &[u8]) {
        let line = console_line(line);
        let setup = lock(&self.setup);
        match level {
            "debug" => tracing::debug!("[MITM] {}: {line}", setup.name),
            "warn" => tracing::warn!("[MITM] {}: {line}", setup.name),
            "error" => tracing::error!("[MITM] {}: {line}", setup.name),
            _ => tracing::info!("[MITM] {}: {line}", setup.name),
        }
        if let Some(console) = &setup.console {
            console(&line);
        }
    }

    fn fetch(&self, data: &[u8], pending: Pending) {
        let Some((json, body)) = split(data) else {
            return;
        };
        let (json, body) = (json.to_string(), body.map(<[u8]>::to_vec));
        let client = self.client.clone();
        self.fetches.spawn(async move {
            let reply = answer(&client, &json, body).await;
            pending.body(&reply.head, reply.body.as_ref());
        });
    }
}

/// Moves every script to the host. `start` and `stop` name a run and may be called on any thread.
#[allow(unsafe_code, reason = "called from Swift")]
#[unsafe(no_mangle)]
pub extern "C" fn flc_script_host(start: Start, stop: Stop) {
    let _ = HOST.set(Host { start, stop });
}

/// Answers one request of the page's, before it returns or later on another thread.
///
/// # Safety
/// `op` is a C string and `data` holds `len` bytes, both for the length of the call.
#[allow(unsafe_code, reason = "called from Swift")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn flc_script_call(
    op: *const c_char,
    run: u64,
    data: *const u8,
    len: usize,
    context: *mut c_void,
    answer: Answer,
) {
    let pending = Pending {
        context,
        answer: Some(answer),
    };
    // SAFETY: the caller's promise; a null `data` comes with no length.
    let (op, data) = unsafe {
        let data = if len == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(data, len)
        };
        (CStr::from_ptr(op).to_str().unwrap_or_default(), data)
    };
    match op {
        "" => pending.give(TEXT, &[], PAGE.as_bytes()),
        "frame" => pending.give(TEXT, &[], FRAME.as_bytes()),
        "worker" => pending.give(TEXT, &[], WORKER.as_bytes()),
        _ => {
            let run = lock(&RUNS).get(&run).cloned();
            if let Some(run) = run {
                run.serve(op, data, pending);
            }
        }
    }
}

/// Ends a run: its web view did not load, was replaced or lost its process.
#[allow(unsafe_code, reason = "called from Swift")]
#[unsafe(no_mangle)]
pub extern "C" fn flc_script_lost(run: u64) {
    let run = lock(&RUNS).get(&run).cloned();
    if let Some(run) = run {
        run.end(None);
    }
}
