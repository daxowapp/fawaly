"use strict";

// A made-up team, for looking at every page without the engine.
const params = new URLSearchParams(location.search);
const has = (name) => params.has(name);
const ago = (minutes) => new Date(Date.now() - minutes * 60000).toISOString();
const later = (minutes) => ago(-minutes);

const svc = (agent, label, native, extra) => ({ agent, label, native, primaryCapable: ["codex", "claude"].includes(agent), billing: native ? "subscription" : "provider_account", subscription: native, planAvailable: false, planModel: null, planEndpoint: null, planModels: [], meteredModel: null, meteredEndpoint: null, installed: native, ready: false, working: false, setAside: false, waitsForPaid: false, configured: false, enabled: true, local: false, endpoint: native ? null : "https://openrouter.ai/api/v1/chat/completions", model: null, savedModel: null, dailyRequestLimit: 100, maxRounds: 16, replyLimit: 8192, usage: null, cooldown: null, readsLimits: false, limits: null, ...extra });
const plan = (model, metered) => ({ billing: "subscription", subscription: true, planAvailable: true, planModel: model, planModels: [model, metered], meteredModel: metered, configured: true, ready: true, model, savedModel: model });

const services = [
  svc("codex", "Codex", true, { ready: true, readsLimits: true, limits: [{ minutes: 300, used: 34, resets: later(120) }, { minutes: 10080, used: 91, resets: later(4000) }] }),
  svc("claude", "Claude Code", true, { ready: true }),
  svc("kimi", "Kimi", true, { ready: !has("needs") }),
  svc("gemini", "Gemini", true, { ready: true }),
  svc("zai", "Z.AI (GLM)", false, plan("glm-5.4[1m]", "glm-5.4")),
  svc("minimax", "MiniMax", false, { ...plan("MiniMax-M4[1m]", "MiniMax-M4"), readsLimits: true, limits: [{ minutes: 300, used: 100, resets: later(95) }], cooldown: { reason: "plan", since: ago(20), until: later(95), stated: true, asked: null } }),
  svc("deepseek", "DeepSeek", false, { meteredModel: "deepseek-v4" }),
  svc("geminiAPI", "Gemini API", false),
  svc("openrouter", "OpenRouter", false, { configured: true, ready: true, setAside: true, waitsForPaid: true, model: "nvidia/nemotron-3.5-lightning", savedModel: "nvidia/nemotron-3.5-lightning", usage: { requests: 23, input: 90000, output: 1200 } }),
  svc("anthropicAPI", "Anthropic-compatible API", false),
  svc("openAIAPI", "OpenAI-compatible API", false),
  svc("ollama", "Ollama", false, { billing: "local_endpoint", local: true, configured: true, ready: true, model: "llama3.2", savedModel: "llama3.2", endpoint: "http://127.0.0.1:11434/v1/chat/completions", usage: { requests: 100, input: 1, output: 1 } }),
  svc("lmstudio", "LM Studio", false, { billing: "local_endpoint", local: true, endpoint: "http://127.0.0.1:1234/v1/chat/completions" }),
];
const windows = !has("linux");
const leader = (agent, label, present, enforced) => ({ agent, label, present, enforced, asksAboutEdits: enforced, leadOnly: !["codex", "claude"].includes(agent) });
const leads = [leader("codex", "Codex", true, true), leader("claude", "Claude Code", true, true), leader("cursor", "Cursor (Grok Build)", true, !windows), leader("copilot", "VS Code (Copilot)", false, true), leader("devin", "Devin Desktop (Windsurf)", false, true), leader("zed", "Zed", false, false), leader("other", "MCP app", true, false)];

const ready = has("home") || has("page");
const folder = windows ? "C:\\Users\\Mona\\code\\shop" : "/home/mona/code/shop";
const state = {
  arabic: has("ar"),
  advisors: { mode: "important", maxRounds: 3, timeoutMinutes: 2, seats: [] },
  onboardingVersion: ready ? 1 : null,
  team: ready && !has("noteam") ? { primary: "claude", advisor: "codex", workers: has("empty") ? [] : ["zai", "minimax", "kimi", "openrouter", "ollama"], designer: "gemini" } : null,
  projectDirectory: folder,
  workerModels: {},
  delegationPolicy: { timeoutSeconds: 900, orders: {}, oneAtATime: false },
  appearance: has("dark") ? "dark" : "light",
  allowPaidWorkers: false,
  allowDirectEdits: false,
  settled: [],
};

const job = (id, worker, title, status, extra) => ({ id, primary: "claude", worker, title, status, started: ago(90), finished: status === "running" ? null : ago(70), result: null, reviews: [], confinement: "tool_level", gitChanges: [], changedFiles: null, changedFileCount: null, kind: "code", ...extra });
const jobs = [
  job("1", "zai", has("ar") ? "صفحة الدفع: كتابة الكود" : "Checkout page: write the code", "running", { started: ago(1.5) }),
  job("2", "kimi", "Update the greeting", "reviewed", { result: "Changed **greeting.txt** and ran the tests.", changedFiles: ["greeting.txt", "src/pages/home.html"], changedFileCount: 2, reviews: [{ primary: "claude", decision: "accepted", summary: "Greeting updated in both files.", verification: "Read the files and ran 14 tests", score: 5 }] }),
  job("3", "minimax", has("ar") ? "ترجمة القائمة" : "Translate the menu", "failed", { handedTo: "kimi", result: "The worker exceeded its time limit. Review the workspace for partial edits." }),
  job("4", "kimi", has("ar") ? "ترجمة القائمة" : "Translate the menu", "completed", { takenFrom: "minimax", result: "Done", changedFiles: ["menu.json"], changedFileCount: 1, part: { batch: "b", number: 2, of: 4 } }),
  job("5", "ollama", "Fix the footer", "needs_handoff", { result: "Done!", changedFiles: [], changedFileCount: 0 }),
  ...(has("needs") ? [job("6", "zai", "Move the header", "interrupted", { result: "The engine stopped before this job finished. Review the workspace for partial edits.", changedFiles: ["header.html"], changedFileCount: 1 })] : []),
];
const progress = (extra) => ({ total: 40, done: 22, running: 2, waiting: 16, failed: 0, skipped: 0, secondsLeft: 2400, ...extra });
const activity = {
  jobs: has("idle") || has("empty") ? [] : jobs,
  consults: [{ id: "c1", caller: "claude", reason: "plan", provider: "Codex", model: "gpt", question: has("ar") ? "نخزّن السلة في المتصفح ولا على السيرفر؟" : "Keep the cart in the browser or on the server?", rounds: [{ index: 1, prompt: "Keep the cart in the browser or on the server?", advice: "On the server, with a short-lived copy in the browser.\nReason: people change devices.", truncated: false, status: "completed" }], status: "closed", decision: "adopted", summary: "Server cart, cached for a day.", created: ago(300), confinement: "tool_level" }],
  pulse: { lastSeen: ago(30), delegated: 12, directEdits: 2 },
  longWork: has("idle") || has("empty") ? [] : [{ id: "l1", title: has("ar") ? "ترجمة 400 نص لخمس لغات" : "Translate 400 texts into five languages", state: "running", label: has("ar") ? "شغّال" : "Running", summary: has("ar") ? "22 من 40 جزء · فاضل حوالي 40 دقيقة" : "22 of 40 parts · about 40 minutes left", waiting: has("needs") ? (has("ar") ? "الفولدر ده ما بقاش مسموح بالتعديل فيه." : "Workers may no longer change this folder.") : null, needsUser: has("needs"), reason: has("needs") ? "access" : null, workspace: folder, progress: progress(), created: ago(500) }, { id: "l2", title: "Write tests for 30 modules", state: "finished", label: has("ar") ? "خلص" : "Finished", summary: has("ar") ? "28 من 30 جزء · 2 ما كملوش" : "28 of 30 parts · 2 did not finish", waiting: null, needsUser: false, reason: null, workspace: folder, progress: progress({ total: 30, done: 28, running: 0, waiting: 0, failed: has("needs") ? 2 : 0 }), created: ago(2000) }],
  week: has("empty") ? { finished: 0, unfinished: 0, takenOver: 0, sentBack: 0, reviewed: 0, shares: [] } : { finished: 31, unfinished: 2, takenOver: 4, sentBack: 3, reviewed: 20, shares: [{ worker: "zai", tasks: 14 }, { worker: "kimi", tasks: 11 }, { worker: "gemini", tasks: 6 }] },
  kept: ["2", "4", "6"],
};

const issue = (problem, agent, extra) => ({ problem, agent, automatic: false, advisory: false, needsUser: true, ...extra });
const health = has("needs")
  ? [issue("tool_missing", "gemini", { automatic: true }), issue("sign_in_needed", "kimi"), issue("limit_reached", "ollama", { advisory: true }), issue("hooks_need_approval", "codex"), issue("no_project", null), issue("plan_limit", "minimax", { advisory: true, needsUser: false }), issue("failing", "zai", { advisory: true, needsUser: false })]
  : has("empty")
    ? [issue("no_workers", null)]
    : [issue("plan_limit", "minimax", { advisory: true, needsUser: false })];


const same = (old, now, text) => ({ kind: "same", old, new: now, text });
const replies = {
  bootstrap: { services, leads, paidWorkersAllowed: false, platform: { os: windows ? "windows" : "linux", arch: "x86_64" }, capabilities: [{ id: "native_workers", level: "limited", en: "Windows does not let this app enforce a folder boundary on Codex, Claude Code or Gemini.", ar: "ويندوز مش بيسمح للتطبيق يفرض حدود فولدر على Codex أو Claude Code أو Gemini." }, { id: "keep_awake", level: "supported", en: "The computer stays awake while long work runs.", ar: "الجهاز بيفضل صاحي طول ما الشغل الطويل ماشي." }, { id: "mac_only", level: "unavailable", en: "Comparisons, the menu bar and notifications are on the Mac only.", ar: "المقارنات وشريط القوائم والتنبيهات على الماك بس." }], workspaces: has("needs") ? [] : [folder], firstTaskFolder: "/tmp/first", updates: { available: has("update") ? "1.3.0" : null, checked: ago(200), unreachable: false }, version: "1.2.1", selftest: false, state },
  activity,
  list_services: services,
  team_health: health,
  repair_team: { issues: health, failures: [] },
  connection_status: { state: has("needs") ? "missing" : "connected", primary: "claude", enforces: true, seen: { name: "Mona's editor", at: ago(5) } },
  relay: Object.fromEntries(["general", "code", "research", "review", "design"].map((kind) => [kind, { workers: kind === "design" ? ["gemini"] : ["zai", "ollama"], reason: null }])),
  tool_guide: { settings: '{\n  "mcpServers": {\n    "fawaly_team": { "command": "C:\\\\Users\\\\Mona\\\\AppData\\\\Local\\\\Fawaly\\\\engine.exe", "args": ["mcp", "--client", "other"] }\n  }\n}', command: "engine.exe mcp --client other", instructions: "## Fawaly team\nHand work to the team before you edit files yourself." },
  list_models: ["gpt-5.6", "gpt-5.6-mini"],
  task_changes: { project: folder, finished: ago(70), undone: null, uncertain: false, files: [{ path: "greeting.txt", kind: "changed" }, { path: "src/pages/home.html", kind: "added" }] },
  task_diff: { kind: "text", hunks: [[same(1, 1, "# Greeting"), { kind: "removed", old: 2, new: null, text: "Hello" }, { kind: "added", old: null, new: 2, text: "Hello and welcome to the shop" }, same(3, 3, "")], [same(20, 20, "bye"), { kind: "added", old: null, new: 21, text: "    See you soon" }]] },
  undo_plan: { ready: ["greeting.txt"], changedSince: ["src/pages/home.html"], notSaved: [], undone: null },
  problem_report: "Sudo Interns 1.2.1 (windows x86_64)\nTeam: claude + 5 workers\nIssues: none",
  skills_list: ([{ id: "planning", name: "Planning with Files", nameAR: "التخطيط بالملفات", description: "Persistent planning on disk.", descriptionAR: "تخطيط محفوظ على القرص.", author: "OthmanAdi", license: "MIT", stars: 12300, checked: "2026-11-01", hasScripts: true, hasHooks: true, status: "installed", sourceUrl: "https://github.com/x/y" }, { id: "debug", name: "Systematic Debugging", nameAR: "تتبّع الأخطاء", description: "Find the root cause before fixing.", descriptionAR: "دوّر على السبب قبل الإصلاح.", author: "obra", license: "MIT", stars: 5100, checked: "2026-11-01", hasScripts: false, hasHooks: false, status: "absent", sourceUrl: "https://github.com/x/z" }]),
  daily_load: { snapshot: { articles: [{ sourceId: "github", title: "Copilot agents get a new review mode", url: "https://github.blog/a", published: ago(900), topic: "agents" }], failures: [] }, reading: { saved: [], read: [], bookmarks: [] }, sources: { github: "GitHub Changelog" }, issues: {} },
  check_updates: { state: { available: null, checked: ago(0), unreachable: false } },
  restored_settings: null,
};
const effects = { set_preferences: (args) => { for (const [key, value] of Object.entries(args)) if (value != null) state[key] = value; } };
window.calls = [];
window.__TAURI__ = { core: { invoke: async (name, args) => { window.calls.push([name, args]); effects[name]?.(args); return structuredClone(replies[name] ?? null); } }, event: { listen: async () => {} } };
