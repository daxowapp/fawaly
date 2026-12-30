"use strict";

/* The window: sections, drawing, and what happens on its own. */

/** Each section with its pages: [page, title, subtitle, picture, view]. */
const SECTIONS = () => [
  ["home", "home", t("الرئيسية", "Home"), [["home", t("الرئيسية", "Home"), t("حال فريقك دلوقتي، واللي محتاج منك حاجة.", "How your team is doing now, and what needs you."), "crew-home-v2", home]]],
  [
    "team",
    "plug",
    t("الفريق", "Team"),
    [
      ["team", t("الفريق", "Team"), t("مين بيعمل إيه في فريقك.", "Who does what on your team."), "crew-connection-v2", teamPage],
      ["accounts", t("الحسابات", "Accounts"), t("الحسابات اللي فريقك بيشتغل بيها.", "The accounts your team works with."), "crew-contractors", accounts],
      ["rules", t("القواعد", "Rules"), t("إزاي الشغل بيتوزّع. أي تغيير بيتحفظ على طول.", "How work is handed out. Every change is saved at once."), "crew-shift", rules],
    ],
  ],
  [
    "work",
    "board",
    t("الشغل", "Work"),
    [
      ["tasks", t("المهام", "Tasks"), t("كل مهمة راحت للفريق، ونتيجتها.", "Every task the team was given, and its result."), "crew-worklog", tasks],
      ["advisor", t("الاستشارات", "Consultations"), t("الأسئلة اللي الأساسي سألها لمستشاره، والقرار.", "What your primary asked its advisor, and what it decided."), "crew-advisor-v2", advisorPage],
      ["usage", t("الاستخدام والحدود", "Usage & limits"), t("المستخدم والباقي من اشتراكاتك.", "What is used and left of your subscriptions."), "crew-usage", usage],
    ],
  ],
  [
    "tools",
    "toolbox",
    t("الأدوات", "Tools"),
    [
      ["skills", t("المهارات", "Skills"), t("تعليمات جاهزة بتخلّي فريقك أشطر في نوع شغل معيّن.", "Ready-made instructions that make your team better at one kind of work."), "crew-skills-v2", skillsPage],
      ["daily", t("أخبار البرمجة", "Developer Daily"), t("جديد أدوات البرمجة من مصادرها.", "What is new in developer tools, from the source."), "crew-daily-v2", dailyPage],
    ],
  ],
  ["settings", "sliders", t("الإعدادات", "Settings"), [["settings", t("الإعدادات", "Settings"), t("اللغة والمظهر والتحديثات.", "Language, appearance and updates."), "crew-settings", settings]]],
];

const LIVE = ["home", "team", "tasks", "advisor", "usage"];

function goto(page) {
  ui.page = page;
  if (LIVE.includes(page)) loadActivity();
  if (["home", "team", "rules", "accounts"].includes(page)) {
    loadLink();
    loadHealth();
  }
  if (page === "home" || page === "usage") loadLimits();
  if (page === "skills") loadSkills();
  if (page === "daily") loadDaily(false);
  render();
}

function sidebar(sections, current) {
  const waiting = ui.data.state.team && ui.health && !ui.repairing ? needs().length : 0;
  const working = runningJobs().length;
  return h(
    "nav",
    { class: "sidebar", "aria-label": t("الأقسام", "Sections") },
    h("div", { class: "brand" }, h("span", { class: "brand-mark" }, icon("hammer")), h("span", {}, ui.arabic ? "الفواعلي" : "Sudo Interns")),
    sections.map(([id, symbol, title, pages]) =>
      h("button", { class: `nav ${id === current ? "active" : ""}`, "aria-current": id === current ? "page" : undefined, "data-testid": `nav-${id}`, onclick: () => goto(pages[0][0]) }, icon(symbol), h("span", { class: "grow" }, title), id === "home" && waiting > 0 && h("span", { class: "count", "aria-label": t(`محتاجك في ${waiting}`, `${waiting} things need you`) }, waiting))
    ),
    working > 0 && h("p", { class: "sidebar-note" }, h("span", { class: "dot", "aria-hidden": "true" }), t(`شغّال دلوقتي: ${working}`, `Working now: ${working}`))
  );
}

function shell() {
  const sections = SECTIONS();
  const [section, , , pages] = sections.find(([, , , pages]) => pages.some(([page]) => page === ui.page)) ?? sections[0];
  const [, title, subtitle, picture, view] = pages.find(([page]) => page === ui.page) ?? pages[0];
  return h(
    "div",
    { class: "shell" },
    h("div", { class: "stripe", "aria-hidden": "true" }),
    h(
      "div",
      { class: "body" },
      sidebar(sections, section),
      h(
        "main",
        { "data-scroll": ui.page },
        h(
          "header",
          { class: "header" },
          h(
            "div",
            { class: "grow" },
            h("h1", {}, title),
            h("p", { class: "muted" }, subtitle),
            pages.length > 1 && h("div", { class: "tabs", role: "group", "aria-label": title }, pages.map(([page, name]) => h("button", { class: page === ui.page ? "active" : "", "aria-current": page === ui.page ? "page" : undefined, "data-testid": page === section ? `tab-${page}` : `nav-${page}`, onclick: () => goto(page) }, name)))
          ),
          h("img", { src: `assets/${picture}.png`, alt: "" })
        ),
        h("div", { class: "page" }, view())
      )
    )
  );
}

/* ---------- Drawing ---------- */

// A button that is replaced between press and release never gets its click, so news that
// arrives in between is drawn right after it.
let pressed = false;
let missedRender = false;
document.addEventListener("mousedown", (event) => { pressed = event.button === 0 && Boolean(event.target.closest("button, label, summary, a")); }, true);
const release = () => {
  if (!pressed) return;
  pressed = false;
  setTimeout(() => { if (missedRender) render(); });
};
for (const name of ["mouseup", "dragend"]) window.addEventListener(name, release, true);
window.addEventListener("blur", release);
// A release outside the window is only seen when the pointer comes back.
window.addEventListener("mousemove", (event) => { if (!(event.buttons & 1)) release(); }, true);

function render() {
  if (!ui.data) return;
  missedRender = pressed;
  if (pressed) return;
  const root = document.getElementById("app");
  const active = document.activeElement;
  const focusId = active?.dataset?.testid;
  const caret = focusId && "selectionStart" in active ? active.selectionStart : null;
  const inModal = Boolean(active?.closest?.(".modal"));
  // The page is built again, and stays where the user had scrolled it.
  const scrolled = Object.fromEntries([...document.querySelectorAll("[data-scroll]")].map((node) => [node.dataset.scroll, node.scrollTop]));
  const modalTop = document.querySelector(".modal")?.scrollTop;
  const setup = ui.data.state.onboardingVersion == null || ui.page === "edit";
  const content = setup ? onboarding() : shell();
  if (ui.modal) content.inert = true;
  root.replaceChildren(content, ...(ui.modal ? [modalView()] : []));
  for (const node of document.querySelectorAll("[data-scroll]")) node.scrollTop = scrolled[node.dataset.scroll] ?? 0;
  const modal = document.querySelector(".modal");
  if (modal && modalTop) modal.scrollTop = modalTop;
  const next = focusId && document.querySelector(`[data-testid="${CSS.escape(focusId)}"]`);
  if (next) {
    next.focus({ preventScroll: true });
    try {
      if (caret != null) next.setSelectionRange(caret, caret);
    } catch {
      // Number fields have no caret to restore.
    }
  } else if (modal && inModal) modal.focus({ preventScroll: true });
}

let waitingRender = false;

/** Draws news that nobody asked for, once the user is not typing or choosing. */
function quietRender() {
  const active = document.activeElement;
  const typing = active && ["INPUT", "SELECT", "TEXTAREA"].includes(active.tagName) && active.type !== "checkbox";
  waitingRender = Boolean(ui.busy || ui.modal || typing || document.querySelector(".menu[open]") || String(getSelection()).length);
  if (!waitingRender) render();
}

// A rendering bug must never leave a silent blank window.
function showFatal(detail) {
  const root = document.getElementById("app");
  if (!root.firstChild) root.textContent = `Sudo Interns could not open this screen: ${detail}`;
}
window.addEventListener("error", (event) => showFatal(event.message));
window.addEventListener("unhandledrejection", (event) => showFatal(event.reason));

/* ---------- Start ---------- */

async function start() {
  try {
    await refresh();
  } catch (error) {
    document.getElementById("app").textContent = String(error);
    return;
  }
  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => theme(ui.data.state.appearance));
  await listen("signin-url", (event) => { ui.browserUrl = event.payload; render(); });
  await listen("team-reconnected", () => { loadLink(); loadHealth(); });
  await listen("repair-step", (event) => {
    if (!ui.repairing) return;
    ui.repairing = issueText(event.payload);
    render();
  });
  await listen("updates", (event) => { ui.data.updates = event.payload; quietRender(); });
  await listen("notes-finished", (event) => {
    delete ui.notesSending[event.payload.id];
    toast(event.payload.error ? problem(event.payload.error) : t("المهمة اللي بملاحظاتك خلصت.", "The task with your notes is finished."));
    loadActivity();
  });
  const settled = () => ui.data.state.onboardingVersion != null && ui.page !== "edit";
  // A sign-in or a connection can break while the user works in another app.
  setInterval(async () => {
    if (ui.busy || ui.modal || ui.repairing || !ui.health || !settled()) return;
    const known = new Set(ui.health.map(issueKey));
    try {
      ui.health = await invoke("team_health");
    } catch {
      return;
    }
    quietRender();
    const fresh = ui.health.find((issue) => issue.needsUser && !known.has(issueKey(issue)));
    if (fresh) toast(issueText(fresh));
  }, 300000);
  // Work runs in another app, so the pages that show it look again on their own.
  setInterval(() => {
    if (!document.hidden && !ui.busy && !ui.modal && LIVE.includes(ui.page) && settled()) refreshActivity();
  }, 5000);
  setInterval(() => {
    for (const node of document.querySelectorAll("[data-since]")) node.textContent = elapsed(isNaN(node.dataset.since) ? node.dataset.since : Number(node.dataset.since));
    if (waitingRender) quietRender();
  }, 1000);
  setInterval(() => { if (!document.hidden && !ui.busy && !ui.modal && ["home", "usage"].includes(ui.page) && settled()) loadLimits(); }, 600000);
  if (ui.data.state.onboardingVersion != null) {
    goto("home");
    if (ui.data.state.team) repairTeam(true);
    const restored = await invoke("restored_settings").catch(() => null);
    if (restored) toast(t(`ملف الإعدادات كان تالف، فرجّعنا آخر نسخة سليمة منه (${moment(restored)}). راجع فريقك وإعداداتك.`, `The settings file was damaged, so its latest good copy was restored (${moment(restored)}). Check your team and settings.`));
  } else render();
  if (ui.data.selftest) {
    const tell = () => invoke("selftest_report", { text: document.body.innerText, dir: document.documentElement.dir });
    await tell();
    await setArabic(!ui.arabic);
    await tell();
  }
}

start();
