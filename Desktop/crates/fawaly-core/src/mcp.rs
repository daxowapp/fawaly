use crate::client_link::ClientSeen;
use crate::bridge::Bridge;
use crate::log::TeamJobLog;
use crate::long_work::{LongAction, LongRequest};
use crate::model::{Agent, ConsultDecision, ConsultReason, ReviewDecision};
use crate::store::WorkshopStore;
use crate::team_work::{BatchPart, Control, DelegateRequest, BATCH_SIZE};
use crate::{Error, Result};
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc::{sync_channel, RecvTimeoutError};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};
use uuid::Uuid;

const FRAME_LIMIT: usize = 512 * 1024;
const BRIEF_LIMIT: usize = 120 * 1024;
const CONCURRENCY: usize = 8;
/// Time for a stopped native worker to end and its .git scan to be saved. A
/// model request already in flight cannot be interrupted and is not waited for.
const DRAIN_LIMIT: Duration = Duration::from_secs(5);
const PROTOCOLS: [&str; 4] = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const INSTRUCTIONS: &str = "Fawaly manages your team, and the user set it up to be used. Before you change any file, use the team, unless the change is one obvious line the user spelled out or the user said not to. If your edit tools are denied, delegate. Without asking the user to direct each step: (1) Call roster_get. (2) Follow advisor.mode: important means consult the advisor with relevant user-authorized context and a concise proposed plan before committing to it and before your first project delegate, which is refused until you try, then record your decision with consult_decide; on_request means consult only when the user asks; off means do not consult. (3) Delegate bounded pieces to the workers, each with a precise deliverable, allowed files, constraints, acceptance checks and a title in the roster language. A cwd permits edits only in a project the user approved in Fawaly. (4) When the worker returns, inspect the changed files yourself, run checks and repair findings, then call review with the jobId, decision and your own observed evidence. A worker report is a claim, not proof. Use changes_requested or rejected when checks fail. changedFiles is what really changed on disk. You own the plan, integration and final decision; do not delegate the whole goal or your final review. The user's worker order applies per kind (general, code, research, review): leave provider out. If the roster has team.designer, every UI/UX part (screens, layout, colours, usability, visual review) goes to it: delegate with kind design, never do it yourself, and if it is unavailable ask the user first. Follow a result's nextStep. Independent parts (texts, files, subtasks) go in one delegate_batch call, so several workers run at once. More than 20 parts, or over an hour of work, goes to delegate_long: it goes on after this chat, so do not wait. roster_get lists it as longWork; when the user returns, read it with long_work and review it. When a worker reaches a limit or fails, the next one takes over by itself. Keep working until the goal is complete.";

fn rpc_error(id: Value, code: i64, message: &str) -> Value {
    json!({"jsonrpc":"2.0","id":id,"error":{"code":code,"message":message}})
}

type Fields<'a> = &'a [(&'a str, &'a str)];

fn tool(name: &str, description: &str, fields: Fields<'_>, required: &[&str], read_only: bool, open_world: bool) -> Value {
    let mut properties: Map<String, Value> = fields.iter().map(|(key, kind)| ((*key).to_string(), json!({"type": kind}))).collect();
    let mut describe = |key: &str, text: &str| properties[key]["description"] = json!(text);
    match name {
        "delegate" => {
            describe("timeout", "Duration from 1 second to 1 hour, e.g. 90s or 15m. A numeric string is seconds. Omit to use the saved worker timeout.");
            describe("kind", "general, code, research, review or design. Chooses the worker order the user set for that kind of work. Use design for every UI or UX part: it goes to the user's design advisor when the team has one. Anything else counts as general.");
            describe("provider", "A worker's provider name from roster_get. Omit to follow the user's order, which is what they expect. Name one only if the user did.");
            describe("cwd", "Absolute path of a project the user approved. Omit for work that changes no files.");
            properties["timeout"]["examples"] = json!(["90s", "15m", "900"]);
        }
        "delegate_batch" | "delegate_long" => {
            let long = name == "delegate_long";
            describe("cwd", "Absolute path of a project the user approved. Omit when no part changes files.");
            describe("timeout", "Per part, e.g. 15m. Omit to use the saved worker timeout.");
            describe("inOrder", "true when each part needs the one before it. They then run one after the other.");
            if long {
                describe("instructions", "What holds for every task, up to 32 KB: the goal, the rules, the format, the glossary. Each worker gets it before its own brief, so do not repeat it there.");
                describe("workId", "Adds the tasks to this long work instead of starting new work. Pass only tasks with it. Use it when the tasks do not fit in one call.");
            }
            let text = json!({"type": "string"});
            properties["tasks"] = json!({
                "type": "array", "minItems": if long { 1 } else { *BATCH_SIZE.start() }, "maxItems": if long { 500 } else { *BATCH_SIZE.end() },
                "items": {"type": "object", "additionalProperties": false, "required": ["brief"], "properties": {
                    "brief": text, "title": text, "kind": text,
                    "files": {"type": "array", "items": text, "description": "Files or folders in cwd that only this part may create or change. No two parts may share one. Omit for a part that changes nothing."}
                }}
            });
        }
        "long_work" => {
            describe("action", "status is the default. retry gives the failed and skipped parts to the team again.");
            describe("workId", "Omit to list the latest long work.");
            describe("from", "The part number to show results from. Use nextFrom for the next page.");
            properties["action"]["enum"] = json!(LongAction::NAMES);
        }
        "consult" => {
            describe("context", "Up to 64 KB.");
            properties["reason"]["enum"] = json!(ConsultReason::NAMES);
        }
        "review" => properties["decision"]["enum"] = json!(["accepted", "changes_requested", "rejected"]),
        "consult_decide" => properties["decision"]["enum"] = json!(["adopted", "partly", "rejected"]),
        "wait" => describe("callId", "The callId from that answer."),
        _ => {}
    }
    let mut spec = json!({
        "name": name,
        "description": description,
        "inputSchema": {"type":"object","properties":properties,"required":required,"additionalProperties":false},
        "annotations": {"readOnlyHint":read_only,"openWorldHint":open_world}
    });
    // Claude Code hides MCP tools behind a search unless a tool asks to stay visible,
    // and a model does not use a team it cannot see.
    if ["roster_get", "delegate", "delegate_batch", "delegate_long", "consult", "review"].contains(&name) {
        spec["_meta"] = json!({"anthropic/alwaysLoad": true});
    }
    spec
}

pub fn tools() -> &'static Vec<Value> {
    static TOOLS: OnceLock<Vec<Value>> = OnceLock::new();
    TOOLS.get_or_init(|| {
        const TEXT: &str = "string";
        vec![
            tool("status", "Read native connection status, team roles, advisor policy, and approved project access.", &[], &[], true, false),
            tool("roster_get", "Read the configured primary, advisor, design advisor, workers, advisor policy, and approvedProjects, the folders whose path a delegate cwd may be. Use this at the start of substantial work, then proactively consult and delegate according to those roles.", &[], &[], true, false),
            tool("delegate", "Send a task brief to a configured Fawaly worker. A cwd allows edits only in a project approved by the user. If the worker reaches a limit, fails or runs out of time, the next one takes the task over by itself; handedOverBy names who had it. Independently inspect changes and verify the result, then record your decision with review and the returned jobId.", &[("brief", TEXT), ("cwd", TEXT), ("provider", TEXT), ("timeout", TEXT), ("kind", TEXT), ("title", TEXT)], &["brief"], false, true),
            tool("delegate_batch", "Split one request into 2 to 20 independent parts and run them on several workers at the same time. Use it whenever work divides well, such as translating many texts or building separate modules. A part whose worker reaches a limit or fails goes to the others by itself. Make parts of similar size, more parts than workers when there is much to do, and have parts with long output write files. Returns every part's result once all are finished.", &[("tasks", "array"), ("cwd", TEXT), ("timeout", TEXT), ("inOrder", "boolean")], &["tasks"], false, true),
            tool("delegate_long", "Hand over work that is too big for one conversation, such as translating hundreds of texts: more than 20 parts, or longer than an hour. Returns at once with a workId. The parts are saved and done one by one by every free worker, and that goes on when this chat is closed, when plans run out (it waits and continues by itself) and after a restart. Give each part its own files so that parts can run at the same time.", &[("title", TEXT), ("instructions", TEXT), ("tasks", "array"), ("cwd", TEXT), ("timeout", TEXT), ("inOrder", "boolean"), ("workId", TEXT)], &["tasks"], false, true),
            tool("long_work", "See how far long work is, read its results page by page, or pause, resume, stop or retry it. Look when the user asks or comes back, not in a loop.", &[("workId", TEXT), ("action", TEXT), ("from", TEXT)], &[], false, false),
            tool("consult", "Ask the configured Fawaly advisor for a text-only second opinion. Send only context approved by the user.", &[("question", TEXT), ("context", TEXT), ("reason", TEXT), ("advisor", TEXT), ("consultId", TEXT)], &["question"], false, true),
            tool("stop", "Request a stop for this primary's running worker job. File edits may be partial and must be reviewed. Other processes are not stopped.", &[("jobId", TEXT)], &["jobId"], false, false),
            tool("review", "Record the primary's independent review of a finished worker job. Inspect actual files and run appropriate checks first. Decisions: accepted, changes_requested, rejected. Evidence must describe your observations, not repeat the worker's claims. Pass a workId instead of a jobId to review all finished parts of long work that have no review yet.", &[("jobId", TEXT), ("workId", TEXT), ("decision", TEXT), ("summary", TEXT), ("verification", TEXT), ("score", TEXT)], &["decision", "summary", "verification"], false, false),
            tool("consult_decide", "Record the primary agent's decision for an open consultation.", &[("consultId", TEXT), ("decision", TEXT), ("summary", TEXT)], &["consultId", "decision"], false, false),
        ]
    })
}

/// Only for a program that gives up on a call before a worker can finish.
fn wait_tool() -> &'static Value {
    static TOOL: OnceLock<Value> = OnceLock::new();
    TOOL.get_or_init(|| {
        tool("wait", "Get the result of a delegate, delegate_batch or consult call that answered with status running. It waits as long as this program allows, and answers running again when the team needs more time.", &[("callId", "string")], &["callId"], true, false)
    })
}

fn batch_parts(args: &Map<String, Value>) -> Result<Vec<BatchPart>> {
    let tasks = args.get("tasks").and_then(Value::as_array).cloned().unwrap_or_default();
    let read = |(index, task): (usize, Value)| {
        serde_json::from_value::<BatchPart>(task)
            .ok()
            .filter(|part| !part.brief.trim().is_empty() && part.brief.len() <= BRIEF_LIMIT)
            .ok_or_else(|| Error::invalid(format!("Task {} needs a brief of up to 120 KB, and may have a title, a kind and files (a list of paths).", index + 1)))
    };
    tasks.into_iter().enumerate().map(read).collect()
}

pub fn parse_seconds(value: &str) -> Result<u64> {
    let invalid = || Error::invalid("Set a timeout between 1s and 1h, such as 2m.");
    if !value.is_empty() && value.bytes().all(|byte| byte.is_ascii_digit()) {
        return value.parse::<u64>().ok().filter(|seconds| (1..=3600).contains(seconds)).ok_or_else(invalid);
    }
    let unit = value.chars().last().ok_or_else(invalid)?;
    let multiplier = match unit {
        's' => 1,
        'm' => 60,
        'h' => 3600,
        _ => return Err(invalid()),
    };
    let amount: u64 = value[..value.len() - 1].parse().map_err(|_| invalid())?;
    if (1..=3600 / multiplier).contains(&amount) {
        Ok(amount * multiplier)
    } else {
        Err(invalid())
    }
}

fn parse_id(value: Option<&str>) -> Result<Option<Uuid>> {
    value.map(|text| Uuid::parse_str(text).map_err(|_| Error::invalid("Invalid record ID."))).transpose()
}

fn encode<T: serde::Serialize>(value: T) -> Result<Value> {
    Ok(serde_json::to_value(value)?)
}

enum Incoming {
    Line(Vec<u8>),
    Oversized,
    Closed,
}

fn discard_line(input: &mut impl BufRead) -> std::io::Result<()> {
    loop {
        let available = input.fill_buf()?;
        if available.is_empty() {
            return Ok(());
        }
        if let Some(index) = available.iter().position(|byte| *byte == b'\n') {
            input.consume(index + 1);
            return Ok(());
        }
        let length = available.len();
        input.consume(length);
    }
}

/// Reads one line without ever holding more than the frame limit in memory.
fn read_frame(input: &mut impl BufRead) -> Incoming {
    let mut frame = Vec::new();
    match input.by_ref().take(FRAME_LIMIT as u64 + 1).read_until(b'\n', &mut frame) {
        Ok(0) | Err(_) => return Incoming::Closed,
        Ok(_) => {}
    }
    if frame.len() <= FRAME_LIMIT {
        return Incoming::Line(frame);
    }
    if frame.last() != Some(&b'\n') && discard_line(input).is_err() {
        return Incoming::Closed;
    }
    Incoming::Oversized
}

/// Team work that outlives the call that started it, for programs that stop waiting for a
/// tool sooner than a worker finishes. None while it goes on.
struct Background {
    control: Arc<Control>,
    outcome: Option<Result<Value>>,
}

#[derive(Clone)]
pub struct Server {
    bridge: Arc<Bridge>,
    /// The calls of this session, so that a client's cancellation can find their jobs.
    calls: Arc<Mutex<HashMap<String, Arc<Control>>>>,
    background: Arc<Mutex<HashMap<Uuid, Background>>>,
    /// How long a call may take before the program that made it gives up.
    patience: Option<Duration>,
}

impl Server {
    pub fn new(bridge: Bridge) -> Self {
        let patience = bridge.client.and_then(Agent::patience).map(Duration::from_secs);
        Self { bridge: Arc::new(bridge), calls: Arc::default(), background: Arc::default(), patience }
    }

    /// Only calls made in this session are in the map, so a client cannot stop
    /// another session's work this way.
    fn cancel_call(&self, request: &Value) {
        let control = self.calls.lock().unwrap().get(&request.to_string()).cloned();
        if let Some(control) = control {
            control.cancel(&self.bridge.engine);
        }
    }

    /// Answers in time for a program that stops waiting early. The work goes on, and the
    /// model asks for its result with wait.
    fn answer(&self, name: &str, args: &Map<String, Value>, control: &Control) -> Result<Value> {
        let Some(patience) = self.patience.filter(|_| ["wait", "delegate", "delegate_batch", "consult"].contains(&name)) else {
            return self.call_tool(name, args, control);
        };
        let id = if name == "wait" {
            parse_id(args.get("callId").and_then(Value::as_str))?.ok_or_else(|| Error::invalid("Missing callId."))?
        } else {
            let id = Uuid::new_v4();
            let mut calls = self.background.lock().unwrap();
            if calls.values().filter(|call| call.outcome.is_none()).count() >= CONCURRENCY {
                return Err(Error::invalid(format!("The team already has {CONCURRENCY} calls under way. Wait for one of them first.")));
            }
            let own = Arc::new(Control::default());
            calls.insert(id, Background { control: own.clone(), outcome: None });
            let (server, name, args) = (self.clone(), name.to_string(), args.clone());
            std::thread::spawn(move || {
                let outcome = server.call_tool(&name, &args, &own);
                if let Some(call) = server.background.lock().unwrap().get_mut(&id) {
                    call.outcome = Some(outcome);
                }
            });
            id
        };
        let deadline = Instant::now() + patience;
        loop {
            {
                let mut calls = self.background.lock().unwrap();
                let call = calls.get(&id).ok_or_else(|| Error::invalid("No call with this callId is under way. Its answer may have been read already."))?;
                if call.outcome.is_some() {
                    return calls.remove(&id).and_then(|call| call.outcome).unwrap_or_else(|| Err(Error::Cancelled));
                }
            }
            if Instant::now() >= deadline {
                return Ok(json!({"status": "running", "callId": id,
                    "nextStep": "The team is still working on it. Call wait with this callId now, and again each time it answers running. Do not do this work yourself or hand it out a second time."}));
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    fn call_tool(&self, name: &str, args: &Map<String, Value>, control: &Control) -> Result<Value> {
        let spec = tools().iter().find(|spec| spec["name"] == name).ok_or_else(|| Error::invalid("Unknown Fawaly tool."))?;
        let fields = spec["inputSchema"]["properties"].as_object().cloned().unwrap_or_default();
        // Earlier versions offered these two. They never had an effect.
        for (key, value) in args.iter().filter(|(key, _)| name != "delegate" || !["lane", "allowMetered"].contains(&key.as_str())) {
            let kind = fields.get(key).and_then(|field| field["type"].as_str());
            let matches_kind = match kind {
                Some("string") => value.is_string(),
                Some("boolean") => value.is_boolean(),
                Some("array") => value.is_array(),
                _ => false,
            };
            if !matches_kind {
                return Err(Error::invalid(format!("Unsupported argument or argument type for {key}.")));
            }
            if let (Some(allowed), Some(text)) = (fields.get(key).and_then(|field| field["enum"].as_array()), value.as_str()) {
                if !allowed.iter().any(|item| item.as_str() == Some(text)) {
                    let names: Vec<&str> = allowed.iter().filter_map(Value::as_str).collect();
                    return Err(Error::invalid(format!("Use one of these values for {key}: {}", names.join(", "))));
                }
            }
        }
        for key in spec["inputSchema"]["required"].as_array().into_iter().flatten().filter_map(Value::as_str) {
            if !args.contains_key(key) {
                return Err(Error::invalid(format!("Missing {key}.")));
            }
        }
        let text = |key: &str| args.get(key).and_then(Value::as_str);
        let owned = |key: &str| text(key).map(str::to_string);
        let timeout = text("timeout").map(parse_seconds).transpose()?;
        let in_order = args.get("inOrder").and_then(Value::as_bool).unwrap_or(false);
        match name {
            "status" | "roster_get" => encode(self.bridge.status()?),
            "delegate" => {
                let brief = text("brief").filter(|brief| !brief.trim().is_empty() && brief.len() <= BRIEF_LIMIT).ok_or_else(|| Error::invalid("Enter a brief of up to 120 KB."))?;
                let request = DelegateRequest { brief, cwd: text("cwd"), provider: text("provider"), timeout, kind: text("kind"), title: text("title"), by_user: false };
                encode(self.bridge.delegate_controlled(request, control)?)
            }
            "delegate_batch" => encode(self.bridge.delegate_batch(&batch_parts(args)?, text("cwd"), timeout, in_order, control)?),
            "delegate_long" => encode(self.bridge.start_long_work(LongRequest {
                title: owned("title"),
                instructions: owned("instructions"),
                tasks: batch_parts(args)?,
                cwd: owned("cwd"),
                timeout,
                in_order,
                work_id: parse_id(text("workId"))?,
            })?),
            "long_work" => {
                let from = text("from").unwrap_or("1").parse::<usize>().ok().filter(|from| *from > 0).ok_or_else(|| Error::invalid("Use a part number for from, such as 21."))?;
                let action = text("action").and_then(LongAction::from_name).unwrap_or(LongAction::Status);
                Ok(json!({"work": self.bridge.long_work(parse_id(text("workId"))?, action, from)?}))
            }
            "consult" => {
                let reason = ConsultReason::parse(text("reason").unwrap_or("user_request")).ok_or_else(|| Error::invalid("Use a question and a valid consultation reason."))?;
                let question = text("question").ok_or_else(|| Error::invalid("Use a question and a valid consultation reason."))?;
                encode(self.bridge.consult(question, text("context").unwrap_or(""), reason, text("advisor"), parse_id(text("consultId"))?)?)
            }
            "stop" => {
                let (Some(id), Some(client)) = (parse_id(text("jobId"))?, self.bridge.client) else {
                    return Err(Error::invalid("Choose a running job from this primary."));
                };
                self.bridge.engine.request_stop(id, client)?;
                Ok(json!({"jobId":id,"status":"stop_requested"}))
            }
            "review" => {
                let invalid = || Error::invalid("Use a jobId or a workId, a decision, a summary, and independent verification evidence.");
                let (job, work) = (parse_id(text("jobId"))?, parse_id(text("workId"))?);
                let decision = ReviewDecision::parse(text("decision").unwrap_or("")).ok_or_else(invalid)?;
                let (Some(summary), Some(verification)) = (text("summary"), text("verification")) else {
                    return Err(invalid());
                };
                let score = text("score")
                    .map(|value| value.parse::<u8>().ok().filter(|score| (1..=5).contains(score)).ok_or_else(|| Error::invalid("Review scores range from 1 to 5.")))
                    .transpose()?;
                match (job, work) {
                    (Some(job), None) => encode(self.bridge.review(job, decision, summary, verification, score)?),
                    (None, Some(work)) => Ok(json!({"reviewedParts": self.bridge.review_long_work(work, decision, summary, verification, score)?})),
                    _ => Err(invalid()),
                }
            }
            "consult_decide" => {
                let invalid = || Error::invalid("Use a consultation ID and adopted, partly, or rejected.");
                let id = parse_id(text("consultId"))?.ok_or_else(invalid)?;
                let decision = match text("decision") {
                    Some("adopted") => ConsultDecision::Adopted,
                    Some("partly") => ConsultDecision::Partly,
                    Some("rejected") => ConsultDecision::Rejected,
                    _ => return Err(invalid()),
                };
                encode(self.bridge.decide(id, decision, text("summary").unwrap_or(""))?)
            }
            _ => Err(Error::invalid("Unknown Fawaly tool.")),
        }
    }

    pub fn handle(&self, frame: &[u8], initialized: &mut bool) -> Option<Value> {
        if frame.len() >= FRAME_LIMIT {
            return Some(rpc_error(Value::Null, -32700, "Invalid JSON"));
        }
        let Ok(Value::Object(request)) = serde_json::from_slice::<Value>(frame) else {
            return Some(rpc_error(Value::Null, -32700, "Invalid JSON"));
        };
        let method = request.get("method").and_then(Value::as_str);
        let (true, Some(method)) = (request.get("jsonrpc").and_then(Value::as_str) == Some("2.0"), method) else {
            return Some(rpc_error(Value::Null, -32600, "Invalid request"));
        };
        if method == "notifications/cancelled" && !request.contains_key("id") {
            if let Some(target) = request.get("params").and_then(|params| params.get("requestId")) {
                self.cancel_call(target);
            }
            return None;
        }
        let id = request.get("id")?.clone();
        if !(id.is_string() || id.is_number()) {
            return Some(rpc_error(Value::Null, -32600, "Invalid request ID"));
        }
        let empty = Map::new();
        let params = request.get("params").and_then(Value::as_object).unwrap_or(&empty);
        let result = match method {
            "initialize" => {
                let requested = params.get("protocolVersion").and_then(Value::as_str).unwrap_or("");
                let version = if PROTOCOLS.contains(&requested) { requested } else { PROTOCOLS[0] };
                let arabic = WorkshopStore::new(&self.bridge.engine.root).load().is_ok_and(|state| state.arabic);
                let name = if arabic { "الفواعلي (Fawaly)" } else { "Sudo Interns (Fawaly)" };
                *initialized = true;
                if let Some(client) = self.bridge.client {
                    ClientSeen::note(&self.bridge.engine, client, params.get("clientInfo"));
                }
                json!({"protocolVersion":version,"capabilities":{"tools":{"listChanged":false}},"serverInfo":{"name":name,"title":name,"version":crate::VERSION},"instructions":INSTRUCTIONS})
            }
            "ping" => json!({}),
            "tools/list" | "tools/call" if !*initialized => return Some(rpc_error(id, -32002, "Initialize the Fawaly session first")),
            "tools/list" => json!({"tools": tools().iter().chain(self.patience.map(|_| wait_tool())).collect::<Vec<_>>()}),
            "tools/call" => {
                let Some(name) = params.get("name").and_then(Value::as_str) else {
                    return Some(rpc_error(id, -32602, "Expected a tool name"));
                };
                let arguments = match params.get("arguments") {
                    None => &empty,
                    Some(Value::Object(arguments)) => arguments,
                    Some(_) => return Some(rpc_error(id, -32602, "Tool arguments must be an object")),
                };
                let control = self.calls.lock().unwrap().get(&id.to_string()).cloned().unwrap_or_default();
                match self.answer(name, arguments, &control) {
                    Ok(value) => json!({"isError":false,"content":[{"type":"text","text":value.to_string()}],"structuredContent":value}),
                    Err(error) => json!({"isError":true,"content":[{"type":"text","text":error.to_string()}]}),
                }
            }
            _ => return Some(rpc_error(id, -32601, "Method not found")),
        };
        Some(json!({"jsonrpc":"2.0","id":id,"result":result}))
    }

    /// Tool calls run on their own threads, so status and stop stay usable
    /// during a long delegation. When input closes or a shutdown is requested,
    /// running workers are stopped.
    pub fn serve(&self, input: impl BufRead + Send + 'static, output: impl Write + Send + 'static) {
        fn write<W: Write>(output: &Mutex<W>, value: &Value) {
            let mut sink = output.lock().unwrap();
            let _ = writeln!(sink, "{value}");
            let _ = sink.flush();
        }
        let output = Arc::new(Mutex::new(output));
        let slots = Arc::new(AtomicUsize::new(0));
        let mut initialized = false;
        let mut handles = Vec::new();
        // A blocked read cannot notice a shutdown request, so it gets its own thread.
        let (frames, incoming) = sync_channel(CONCURRENCY);
        std::thread::spawn(move || {
            let mut input = input;
            loop {
                let frame = read_frame(&mut input);
                let closed = matches!(frame, Incoming::Closed);
                if frames.send(frame).is_err() || closed {
                    return;
                }
            }
        });
        while !crate::process::CANCELLED.load(Ordering::SeqCst) {
            let mut frame = match incoming.recv_timeout(Duration::from_millis(50)) {
                Ok(Incoming::Line(frame)) => frame,
                Ok(Incoming::Oversized) => {
                    write(&output, &rpc_error(Value::Null, -32700, "Message too large. Send at most 512 KB, with up to 64 KB of consult context."));
                    continue;
                }
                Ok(Incoming::Closed) | Err(RecvTimeoutError::Disconnected) => break,
                Err(RecvTimeoutError::Timeout) => continue,
            };
            while frame.last().is_some_and(|byte| *byte == b'\n' || *byte == b'\r') {
                frame.pop();
            }
            if frame.is_empty() {
                continue;
            }
            let parsed = serde_json::from_slice::<Value>(&frame).ok();
            let is_call = parsed.as_ref().and_then(|value| value["method"].as_str()) == Some("tools/call");
            let id = parsed.as_ref().and_then(|value| value.get("id")).cloned();
            if initialized && is_call && id.is_some() {
                if slots.fetch_add(1, Ordering::SeqCst) >= CONCURRENCY {
                    slots.fetch_sub(1, Ordering::SeqCst);
                    write(&output, &rpc_error(id.unwrap_or(Value::Null), -32000, "Too many concurrent team requests. Please retry."));
                    continue;
                }
                // Registered before the thread starts, so an immediate cancellation is seen.
                let key = id.unwrap_or(Value::Null).to_string();
                self.calls.lock().unwrap().insert(key.clone(), Arc::default());
                let (server, output, slots) = (self.clone(), output.clone(), slots.clone());
                handles.push(std::thread::spawn(move || {
                    let mut ready = true;
                    let response = server.handle(&frame, &mut ready);
                    server.calls.lock().unwrap().remove(&key);
                    if let Some(response) = response {
                        write(&output, &response);
                    }
                    slots.fetch_sub(1, Ordering::SeqCst);
                }));
            } else if let Some(response) = self.handle(&frame, &mut initialized) {
                write(&output, &response);
            }
        }
        crate::process::CANCELLED.store(true, Ordering::SeqCst);
        self.drain(&handles);
    }

    /// Gives running calls a bounded time to finish. A call still blocked after
    /// that is abandoned with the process, so its job is closed here.
    fn drain(&self, handles: &[JoinHandle<()>]) {
        let finished = || handles.iter().all(JoinHandle::is_finished) && self.background.lock().unwrap().values().all(|call| call.outcome.is_some());
        let deadline = Instant::now() + DRAIN_LIMIT;
        while !finished() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        if finished() {
            return;
        }
        let log = TeamJobLog::new(&self.bridge.engine.root);
        for job in self.controls().iter().flat_map(|control| control.jobs()) {
            if log.mark_interrupted(job).unwrap_or(false) {
                let _ = self.bridge.note_what_it_left(job);
            }
        }
    }

    fn controls(&self) -> Vec<Arc<Control>> {
        let calls = self.calls.lock().unwrap();
        let background = self.background.lock().unwrap();
        calls.values().cloned().chain(background.values().filter(|call| call.outcome.is_none()).map(|call| call.control.clone())).collect()
    }
}

use std::io::Read as _;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::secrets::MemorySecrets;
    use crate::Engine;

    fn server() -> (tempfile::TempDir, Server) {
        let root = tempfile::tempdir().unwrap();
        let engine = Engine::with(root.path().join("d"), root.path().join("h"), Arc::new(MemorySecrets::default()));
        (root, Server::new(Bridge::new(engine, Some(crate::model::Agent::Claude))))
    }

    fn call(server: &Server, frame: Value, initialized: &mut bool) -> Value {
        server.handle(frame.to_string().as_bytes(), initialized).unwrap()
    }

    #[test]
    fn the_tools_a_primary_needs_first_are_never_hidden() {
        let visible: Vec<&str> = tools().iter().filter(|tool| tool["_meta"]["anthropic/alwaysLoad"] == true).filter_map(|tool| tool["name"].as_str()).collect();
        assert_eq!(visible, ["roster_get", "delegate", "delegate_batch", "delegate_long", "consult", "review"]);
    }

    #[test]
    fn tools_require_initialization() {
        let (_root, server) = server();
        let mut initialized = false;
        assert_eq!(call(&server, json!({"jsonrpc":"2.0","id":1,"method":"tools/list"}), &mut initialized)["error"]["code"], -32002);
        let reply = call(&server, json!({"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}), &mut initialized);
        assert_eq!(reply["result"]["protocolVersion"], "2025-06-18");
        assert_eq!(reply["result"]["serverInfo"]["name"], "Sudo Interns (Fawaly)");
        let reply = call(&server, json!({"jsonrpc":"2.0","id":3,"method":"tools/list"}), &mut initialized);
        let names: Vec<_> = reply["result"]["tools"].as_array().unwrap().iter().map(|tool| tool["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["status", "roster_get", "delegate", "delegate_batch", "delegate_long", "long_work", "consult", "stop", "review", "consult_decide"]);
    }

    #[test]
    fn notifications_get_no_reply() {
        let (_root, server) = server();
        let mut initialized = false;
        assert!(server.handle(br#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, &mut initialized).is_none());
    }

    #[test]
    fn rejects_unknown_arguments_and_bad_enums() {
        let (_root, server) = server();
        let mut initialized = true;
        let reply = call(&server, json!({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"status","arguments":{"surprise":"x"}}}), &mut initialized);
        assert_eq!(reply["result"]["isError"], true);
        let reply = call(&server, json!({"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"consult","arguments":{"question":"q","reason":"whim"}}}), &mut initialized);
        assert!(reply["result"]["content"][0]["text"].as_str().unwrap().contains("Use one of these values"));
    }

    #[test]
    fn a_batch_names_the_task_that_is_wrong() {
        let (_root, server) = server();
        let tasks = json!([{"brief": "one"}, {"brief": "two", "path": "x"}]);
        let reply = call(&server, json!({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"delegate_batch","arguments":{"tasks":tasks}}}), &mut true);
        assert!(reply["result"]["content"][0]["text"].as_str().unwrap().starts_with("Task 2 needs a brief"), "{reply}");
    }

    #[test]
    fn an_oversized_line_is_dropped_and_the_next_one_is_read() {
        let mut data = vec![b'x'; FRAME_LIMIT + 4096];
        data.extend_from_slice(b"\n{\"next\":1}\n");
        let mut input = std::io::BufReader::with_capacity(1024, std::io::Cursor::new(data));
        assert!(matches!(read_frame(&mut input), Incoming::Oversized));
        assert!(matches!(read_frame(&mut input), Incoming::Line(line) if line == b"{\"next\":1}\n"));
        assert!(matches!(read_frame(&mut input), Incoming::Closed));
    }

    #[test]
    fn the_frame_limit_counts_the_newline() {
        let mut data = vec![b'x'; FRAME_LIMIT];
        data.push(b'\n');
        data.extend_from_slice(b"y\n");
        let mut input = std::io::Cursor::new(data);
        assert!(matches!(read_frame(&mut input), Incoming::Oversized), "the newline is the byte over the limit");
        assert!(matches!(read_frame(&mut input), Incoming::Line(line) if line == b"y\n"), "and nothing after it is lost");
        let mut data = vec![b'x'; FRAME_LIMIT - 1];
        data.push(b'\n');
        assert!(matches!(read_frame(&mut std::io::Cursor::new(data)), Incoming::Line(line) if line.len() == FRAME_LIMIT));
    }

    /// A worker that runs until its job's stop file appears, as native workers do.
    fn waiting_server() -> (tempfile::TempDir, Server) {
        use crate::confine::Confinement;
        use crate::model::{AdvisorSettings, TeamSettings, WorkshopState};
        use crate::native::WorkerOutcome;
        let root = tempfile::tempdir().unwrap();
        let engine = Engine::with(root.path().join("d"), root.path().join("h"), Arc::new(MemorySecrets::default()));
        let team = TeamSettings { primary: Agent::Claude, advisor: None, workers: vec![Agent::Kimi], designer: None };
        WorkshopStore::new(&engine.root).save(&WorkshopState { team: Some(team), advisors: AdvisorSettings::default(), ..Default::default() }).unwrap();
        let worker: crate::bridge::WorkerFn = Arc::new(move |_, task| {
            let stop = task.stop_file.clone().unwrap();
            let deadline = std::time::Instant::now() + Duration::from_secs(20);
            while !stop.exists() {
                assert!(std::time::Instant::now() < deadline, "the stop was never requested");
                std::thread::sleep(Duration::from_millis(10));
            }
            Ok(WorkerOutcome { answer: Err(Error::Stopped), confinement: Confinement::ToolLevel, git_changes: vec![], git_scan_incomplete: false })
        });
        let bridge = Bridge::with_doubles(engine, Some(Agent::Claude), worker, Arc::new(|_| true));
        (root, Server::new(bridge))
    }

    fn cancellation_of(id: u64) -> Vec<u8> {
        json!({"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":id,"reason":"user interrupted"}}).to_string().into_bytes()
    }

    fn delegation_of(id: u64) -> Vec<u8> {
        json!({"jsonrpc":"2.0","id":id,"method":"tools/call","params":{"name":"delegate","arguments":{"brief":"long job"}}}).to_string().into_bytes()
    }

    #[test]
    fn a_cancelled_delegate_stops_its_job() {
        let (_root, server) = waiting_server();
        server.calls.lock().unwrap().insert("7".to_string(), Arc::default());
        let running = server.clone();
        let call = std::thread::spawn(move || running.handle(&delegation_of(7), &mut true).unwrap());
        let deadline = std::time::Instant::now() + Duration::from_secs(10);
        while server.calls.lock().unwrap()["7"].jobs().is_empty() {
            assert!(std::time::Instant::now() < deadline, "the job never started");
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(server.handle(&cancellation_of(99), &mut true).is_none(), "an unknown call is ignored");
        assert!(server.handle(&cancellation_of(7), &mut true).is_none(), "a notification has no reply");
        let reply = call.join().unwrap();
        assert_eq!(reply["result"]["structuredContent"]["status"], "cancelled", "{reply}");
        assert_eq!(reply["result"]["structuredContent"]["confinement"], "tool_level");
    }

    #[test]
    fn a_cancellation_that_arrives_first_still_stops_the_job() {
        let (_root, server) = waiting_server();
        server.calls.lock().unwrap().insert("8".to_string(), Arc::default());
        assert!(server.handle(&cancellation_of(8), &mut true).is_none());
        let reply = server.handle(&delegation_of(8), &mut true).unwrap();
        assert_eq!(reply["result"]["structuredContent"]["status"], "cancelled", "{reply}");
    }

    #[test]
    fn a_program_that_gives_up_early_asks_for_the_answer_later() {
        let (_root, mut server) = waiting_server();
        server.patience = Some(Duration::from_millis(200));
        let names = call(&server, json!({"jsonrpc":"2.0","id":1,"method":"tools/list"}), &mut true);
        assert!(names["result"]["tools"].as_array().unwrap().iter().any(|tool| tool["name"] == "wait"));
        let reply = server.handle(&delegation_of(2), &mut true).unwrap();
        let content = &reply["result"]["structuredContent"];
        assert_eq!(content["status"], "running", "{reply}");
        let wait = json!({"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"wait","arguments":{"callId":content["callId"]}}});
        assert_eq!(call(&server, wait.clone(), &mut true)["result"]["structuredContent"]["status"], "running");
        server.controls()[0].cancel(&server.bridge.engine);
        // Ending the worker can take longer than this program's patience.
        let deadline = std::time::Instant::now() + Duration::from_secs(20);
        let ended = loop {
            let status = call(&server, wait.clone(), &mut true)["result"]["structuredContent"]["status"].clone();
            if status != "running" || std::time::Instant::now() > deadline {
                break status;
            }
        };
        assert_eq!(ended, "cancelled");
        assert_eq!(call(&server, wait, &mut true)["result"]["isError"], true, "an answer is given out once");
    }

    #[test]
    fn malformed_frames_are_answered_not_fatal() {
        let (_root, server) = server();
        let mut initialized = false;
        assert_eq!(server.handle(b"not json", &mut initialized).unwrap()["error"]["code"], -32700);
        assert_eq!(call(&server, json!({"jsonrpc":"1.0","id":1,"method":"ping"}), &mut initialized)["error"]["code"], -32600);
    }

    #[test]
    fn team_instructions_fit_and_lead_with_using_the_team() {
        assert!(INSTRUCTIONS.len() < 2048, "clients may cut longer instructions: {}", INSTRUCTIONS.len());
        assert!(INSTRUCTIONS[..200].contains("Before you change any file, use the team"));
    }

    #[test]
    fn parses_durations() {
        assert_eq!(parse_seconds("90s").unwrap(), 90);
        assert_eq!(parse_seconds("15m").unwrap(), 900);
        assert_eq!(parse_seconds("1h").unwrap(), 3600);
        assert_eq!(parse_seconds("900").unwrap(), 900);
        for bad in ["0", "3601", "2h", "61m", "abc", ""] {
            assert!(parse_seconds(bad).is_err(), "{bad}");
        }
    }
}
