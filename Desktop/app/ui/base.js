"use strict";

/* What every page uses: the engine's commands, the state, text, and small pieces of a page. */

const invoke = (name, args) => window.__TAURI__.core.invoke(name, args);
const listen = (name, handler) => window.__TAURI__.event.listen(name, handler);

const ui = {
  data: null,
  arabic: false,
  page: "home",
  step: 0,
  busy: null,
  phases: {},
  reasons: {},
  browserUrl: null,
  issue: null,
  draft: null,
  mode: "important",
  region: "global",
  activity: null,
  link: null,
  health: null,
  failures: [],
  repairing: null,
  notesSending: {},
  first: null,
  skillsScope: "project",
  skillsDir: null,
  skills: null,
  daily: null,
  dailyFilter: "all",
  search: "",
  filter: "all",
  shownJobs: 50,
  rulesKind: "general",
  modal: null,
  apiForm: {},
  models: {},
  open: {},
};

/* ---------- Words ---------- */

function t(arabic, english) {
  return ui.arabic ? arabic : english;
}

// A name in Latin letters keeps its own direction inside an Arabic sentence.
const isolate = (value) => (ui.arabic ? `\u2068${value}\u2069` : String(value));

function service(agent) {
  return ui.data.services.find((item) => item.agent === agent);
}

function lead(agent) {
  return ui.data.leads.find((item) => item.agent === agent);
}

function label(agent) {
  if (agent === "other") return t("أداة تانية", "Another tool");
  return isolate(service(agent)?.label ?? lead(agent)?.label ?? agent);
}

function names(agents) {
  const all = agents.map(label);
  if (all.length < 2) return all.join("");
  return ui.arabic ? all.join("، ") : `${all.slice(0, -1).join(", ")} and ${all[all.length - 1]}`;
}

// Arabic with the digits the rest of the app uses.
const locale = () => (ui.arabic ? "ar-EG-u-nu-latn" : "en-US");
const clock = (value) => new Date(value).toLocaleTimeString(locale(), { hour: "numeric", minute: "2-digit" });
const day = (value) => new Date(value).toLocaleDateString(locale(), { weekday: "long", day: "numeric", month: "long" });

/** A time, with its day unless that is today. */
function moment(value) {
  return new Date(value).toDateString() === new Date().toDateString() ? clock(value) : `${day(value)}${ui.arabic ? "، " : ", "}${clock(value)}`;
}

const number = (value) => Number(value).toLocaleString("en-US");

function elapsed(since, until = Date.now()) {
  const seconds = Math.max(0, Math.floor((new Date(until) - new Date(since)) / 1000));
  const pad = (value) => String(value).padStart(2, "0");
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor((seconds % 3600) / 60);
  return hours ? `${hours}:${pad(minutes)}:${pad(seconds % 60)}` : `${minutes}:${pad(seconds % 60)}`;
}

const folderName = (path) => String(path).split(/[\\/]/).filter(Boolean).pop() ?? path;

/* ---------- DOM helper: text is always set as text, never parsed as HTML. ---------- */

function h(tag, props, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props || {})) {
    if (value === undefined || value === null || value === false) continue;
    if (key === "class") node.className = value;
    else if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
    else if (key === "value") node.value = value;
    else if (key === "checked" || key === "disabled" || key === "selected") node[key] = Boolean(value);
    else node.setAttribute(key, value === true ? "" : value);
  }
  for (const child of children.flat(Infinity)) {
    if (child === undefined || child === null || child === false) continue;
    node.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return node;
}

// render() rebuilds the page, so which sections are expanded has to be kept here.
function disclosure(key, props, openByDefault, ...children) {
  return h("details", { ...props, open: ui.open[key] ?? openByDefault, ontoggle: (event) => { ui.open[key] = event.target.open; } }, ...children);
}

/** A card that starts closed, for what is seldom needed. */
function fold(key, title, note, ...children) {
  return disclosure(key, { class: "card fold" }, false, h("summary", { "data-testid": key }, h("span", { class: "fold-title" }, h("strong", {}, title), note && h("span", { class: "muted small" }, note))), h("div", { class: "stack loose" }, children));
}

// Each icon is a list of outlines. A leading "*" fills one with yellow.
const ICONS = {
  hammer: ["*M13 3.5l7.5 5-2 3-3-1.5-9.8 10.4a1.7 1.7 0 01-2.5-2.3L13 7.8l-2.4-1.6z"],
  home: ["M3 11.5L12 4l9 7.5M5.5 10v10h13V10", "*M10 20v-6h4v6z"],
  plug: ["M17 6.5h4v11h-4z", "*M6 7.5h7v9H6zM6 12H2.5M13 10h4M13 14h4"],
  board: ["M5 5h14v16H5z", "*M9 3h6v4H9z", "M8.5 14l2.5 2.5 4.5-5"],
  toolbox: ["*M3 10h18v9H3z", "M8 10V7h8v3M12 12.5v4M10 14.5h4M12 2v2M6 3l1.2 1.6M18 3l-1.2 1.6"],
  sliders: ["M3 6h18M3 12h18M3 18h18", "*M8 3.8a2.2 2.2 0 100 4.4 2.2 2.2 0 000-4.4z", "*M16 9.8a2.2 2.2 0 100 4.4 2.2 2.2 0 000-4.4z", "*M9 15.8a2.2 2.2 0 100 4.4 2.2 2.2 0 000-4.4z"],
  hand: ["M7 12V6.5a1.5 1.5 0 013 0V11V4.5a1.5 1.5 0 013 0V11V5.5a1.5 1.5 0 013 0V12V8.5a1.5 1.5 0 013 0V15a6.5 6.5 0 01-6.5 6.5c-3 0-4.5-1.5-6-4L4 13.8a1.5 1.5 0 012.5-1.6z"],
  check: ["M5 12.5l4.5 4.5L19 7.5"],
  crown: ["M4 8l4 4 4-6.5L16 12l4-4-1.5 9.5h-13z"],
  brush: ["M20 4l-8.5 9M9 13.5c-2.5 0-4 1.5-4 3.5 0 1.5-.8 2.5-2 3 5 1 9-.5 9-3.7 0-1.6-1.3-2.8-3-2.8z"],
  chat: ["M4 4h16v11H9l-5 4zM8 9h8M8 12h5"],
  folder: ["M3 6h7l2 2.5h9V19H3z"],
  up: ["M6 15l6-6 6 6"],
  down: ["M6 9l6 6 6-6"],
  more: ["M5.5 12h.01M12 12h.01M18.5 12h.01"],
  info: ["M12 3a9 9 0 100 18 9 9 0 000-18zM12 11v5M12 8h.01"],
  alert: ["M12 3a9 9 0 100 18 9 9 0 000-18zM12 7.5v5.5M12 16.3h.01"],
};

const SVG = "http://www.w3.org/2000/svg";

function icon(name) {
  const svg = document.createElementNS(SVG, "svg");
  for (const [key, value] of Object.entries({ viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", "stroke-width": name === "more" ? "3" : "1.7", "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true" })) svg.setAttribute(key, value);
  for (const outline of ICONS[name]) {
    const path = document.createElementNS(SVG, "path");
    const filled = outline.startsWith("*");
    path.setAttribute("d", filled ? outline.slice(1) : outline);
    if (filled) path.setAttribute("class", "filled");
    svg.append(path);
  }
  return svg;
}

const code = (value) => h("code", { class: "ltr", dir: "ltr" }, value);

let toastTimer;
function toast(message) {
  const node = document.getElementById("toast");
  node.textContent = message;
  node.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => node.classList.remove("show"), Math.min(12000, 4000 + message.length * 40));
}

function report(error) {
  toast(problem(error));
}

/* ---------- Data ---------- */

function theme(appearance) {
  const dark = appearance === "dark" || (appearance !== "light" && matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
}

function applyLanguage() {
  document.documentElement.lang = ui.arabic ? "ar" : "en";
  document.documentElement.dir = ui.arabic ? "rtl" : "ltr";
  const title = ui.arabic ? "الفواعلي" : "Sudo Interns";
  document.title = title;
  window.__TAURI__?.window?.getCurrentWindow?.().setTitle(title).catch(() => {});
}

async function refresh() {
  ui.data = await invoke("bootstrap");
  ui.arabic = ui.data.state.arabic;
  applyLanguage();
  theme(ui.data.state.appearance);
}

async function setArabic(arabic) {
  await invoke("set_preferences", { arabic });
  await refresh();
  // Long work words its state itself, so it is read again in the new language.
  if (ui.activity) ui.activity = await invoke("activity");
  render();
}

/** Runs one thing at a time, shows that it runs, and says why it failed. */
async function run(name, action) {
  if (ui.busy) return;
  ui.busy = name;
  render();
  try {
    await action();
  } catch (error) {
    report(error);
  } finally {
    ui.busy = null;
    ui.browserUrl = null;
    render();
  }
}

/** A change to the team or its rules: saved at once, then everything that shows it. */
function change(name, command, args) {
  return run(name, async () => {
    await invoke(command, args);
    await refresh();
    loadHealth();
  });
}

function openLink(url) {
  invoke("open_link", { url }).catch(report);
}

async function copy(text) {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    const area = h("textarea", { value: text });
    document.body.append(area);
    area.select();
    const done = document.execCommand("copy");
    area.remove();
    return done;
  }
}

/* ---------- Shared pieces ---------- */

function languageButton() {
  return h("button", { class: "btn", onclick: () => setArabic(!ui.arabic).catch(report), "data-testid": "language" }, ui.arabic ? "English" : "العربية");
}

function button(text, action, { id, primary, danger, disabled, title, small } = {}) {
  return h("button", { class: `btn ${primary ? "primary" : ""} ${danger ? "danger" : ""} ${small ? "small-btn" : ""}`, disabled: Boolean(ui.busy) || disabled, title, "data-testid": id, onclick: action }, text);
}

const link = (text, url) => h("button", { class: "link", onclick: () => openLink(url) }, text);

function segmented(options, current, onChange, disabled) {
  return h("div", { class: "segmented", role: "group" }, options.map(([value, text]) => h("button", { class: value === current ? "active" : "", disabled, "aria-pressed": String(value === current), onclick: () => onChange(value), "data-testid": `choice-${value}` }, text)));
}

function choice(options, current, onChange, props = {}) {
  return h("select", { ...props, disabled: Boolean(ui.busy) || props.disabled, onchange: (event) => onChange(event.target.value) }, options.map(([value, text]) => h("option", { value, selected: value === current }, text)));
}

function toggle(text, note, checked, onChange, id) {
  return h("label", { class: "check" }, h("input", { type: "checkbox", checked, disabled: Boolean(ui.busy), "data-testid": id, onchange: (event) => onChange(event.target.checked) }), h("span", { class: "check-words" }, h("span", {}, text), note && h("span", { class: "muted small" }, note)));
}

function busyRow(text) {
  return h("div", { class: "row", role: "status" }, h("span", { class: "spin", "aria-hidden": "true" }), h("span", {}, text));
}

const pill = (text, tone) => h("span", { class: `pill ${tone ?? ""}` }, text);

function card(title, note, ...children) {
  return h("section", { class: "card" }, title && h("div", {}, h("h2", {}, title), note && h("p", { class: "muted small" }, note)), children);
}

/** Rows with a thin line between them. */
const rows = (...children) => h("div", { class: "rows" }, children);

function bar(fraction, tone) {
  const width = Math.round(Math.min(1, Math.max(0, fraction)) * 100);
  return h("div", { class: `bar ${tone ?? ""}`, "aria-hidden": "true" }, h("span", { style: `width:${width}%` }));
}

/** The seldom-used choices of one row. */
function menu(name, id, items) {
  return h("details", { class: "menu" }, h("summary", { class: "btn icon-btn", "aria-label": name, title: name, "data-testid": id }, icon("more")), menuList(items));
}

function menuList(items) {
  return h("div", { class: "menu-list" }, items.filter(Boolean).map((item) => (item.heading ? h("p", { class: "muted small" }, item.heading) : h("button", { class: item.danger ? "danger" : "", disabled: Boolean(ui.busy), "data-testid": item.id, onclick: item.action }, item.text))));
}

// One menu at a time, closed by a click anywhere else or by Escape.
document.addEventListener("click", (event) => {
  for (const open of document.querySelectorAll(".menu[open]")) if (!open.contains(event.target) || event.target.closest(".menu-list")) open.open = false;
});

/* ---------- Windows over the page ---------- */

/** `content` draws the window again at each render, so it can follow the state. */
function openModal(content, onClose) {
  ui.modal = { content, onClose, back: document.activeElement?.dataset?.testid };
  render();
  document.querySelector(".modal")?.focus();
}

function closeModal() {
  const { onClose, back } = ui.modal ?? {};
  ui.modal = null;
  onClose?.();
  render();
  if (back) document.querySelector(`[data-testid="${back}"]`)?.focus();
}

function modalView() {
  return h(
    "div",
    { class: "modal-back", onmousedown: (event) => { if (event.target === event.currentTarget && !ui.busy) closeModal(); } },
    h("div", { class: "modal", role: "dialog", "aria-modal": "true", tabindex: "-1" }, ui.modal.content())
  );
}

document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape") return;
  const open = document.querySelector(".menu[open]");
  if (open) open.open = false;
  else if (ui.modal && !ui.busy) closeModal();
});

/** Asks before something that cannot be taken back. */
function confirmFirst(question, detail, yes, action) {
  openModal(() => [
    h("h2", {}, question),
    detail && h("p", { class: "muted" }, detail),
    h("div", { class: "row" }, h("button", { class: "btn danger", "data-testid": "confirm-yes", onclick: () => { closeModal(); action(); } }, yes), h("button", { class: "btn", onclick: closeModal }, t("إلغاء", "Cancel"))),
  ]);
}
