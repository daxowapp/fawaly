"use strict";

/* Home: how the team is doing now, and what needs the user. */

/* ---------- What the team needs ---------- */

function issueText(issue) {
  const name = issue.agent ? label(issue.agent) : "";
  return {
    no_team: t("لسه ما اخترتش فريقك.", "You have not chosen your team yet."),
    no_workers: t("فريقك مفيهوش فواعلي، فمفيش شغل هيتوزّع. ضيف واحد على الأقل.", "Your team has no workers, so no work will be handed over. Add at least one."),
    no_ready_worker: t("مفيش ولا واحد من الفواعلي يقدر ياخد شغل دلوقتي. حل واحدة من الملاحظات اللي تحت، أو ضيف مساعد تاني.", "None of your workers can take work right now. Settle one of the notes below, or add another assistant."),
    primary_missing: t(`ما لقيناش ${name} على الجهاز. ده البرنامج اللي هتكتب فيه شغلك. نزّله وسجّل دخولك، وارجع هنا.`, `${name} was not found on this computer. It is where you write your requests. Install it, sign in, and come back.`),
    primary_signed_out: t(`أمر ${name} في الـTerminal محتاج تسجيل دخول. لو بتستخدم تطبيق سطح المكتب بس، دخوله منفصل.`, `The ${name} command in the terminal needs you to sign in. If you only use the desktop app, it has its own sign-in.`),
    tool_missing: t(`${name} مش متسطّب أو نسخته تالفة. هنسطّبه.`, `${name} is missing or damaged. The app will install it.`),
    launcher_missing: t("ملف تشغيل الفريق ناقص. هنرجّعه.", "The team's launcher is missing. The app will restore it."),
    not_connected: t(`الفريق مش متوصل بـ${name}.`, `The team is not connected to ${name}.`),
    connected_elsewhere: t(`${name} عنده ربط باسم fawaly_team من مكان تاني. راجعه في إعدادات MCP.`, `${name} has a fawaly_team connection that belongs to something else. Review it in its MCP settings.`),
    settings_unreadable: t(`إعدادات ${name} ما اتقرتش. افتح ${name} وراجع ملف إعداداته.`, `${name}'s settings could not be read. Open ${name} and check its settings file.`),
    delegation_not_enforced: t(`${name} متوصل، بس لسه يقدر يتخطّى الفريق.`, `${name} is connected but can still skip the team.`),
    hooks_need_approval: t(`${name} مستني موافقتك على قواعد التوزيع، ولحد ما توافق يقدر يتخطّى الفريق. افتح ${name}، ومن Settings ادخل Hooks ووافق على ${isolate("fawaly-team")}. أو اكتب ${isolate("/hooks")} في الـTerminal.`, `${name} is waiting for you to approve the delegation hooks, and can skip the team until you do. Open ${name}, go to Settings, then Hooks, and approve fawaly-team. In the terminal, type /hooks.`),
    add_to_tool: t("ضيف الفريق في البرنامج اللي بتشتغل فيه، وبعدها افتح منه محادثة جديدة.", "Add the team to the program you work in, then open a new conversation there."),
    sign_in_needed: t(`${name} محتاج تسجيل دخول.`, `${name} needs you to sign in.`),
    key_needed: t(`${name} محتاج مفتاحك.`, `${name} needs your key.`),
    key_unreadable: t(`مفتاح ${name} محفوظ بس النظام مش سامح نقراه. افتح قفل مخزن الأسرار، أو احفظ المفتاح تاني.`, `${name}'s key is saved, but the system will not let the app read it. Unlock the system's key store, or save the key again.`),
    assistant_paused: t(`${name} متوقف.`, `${name} is paused.`),
    no_project: t("لسه ما وافقتش على فولدر مشروع، فالفواعليه مش هيقدروا يعدّلوا ملفات.", "No project folder is approved yet, so workers cannot edit files."),
    paid_use: service(issue.agent)?.planAvailable
      ? t(`${name} بيتحاسب بالاستخدام، فمش بياخد شغل. لو عندك اشتراك حوّله عليه، أو اسمح بالدفع من صفحة القواعد.`, `${name} bills per use, so it gets no work. Switch it to your subscription, or allow paid workers on the Rules page.`)
      : t(`${name} بيتحاسب بالاستخدام، فمش بياخد شغل إلا لو سمحت بالدفع من صفحة القواعد.`, `${name} bills per use, so it gets no work unless you allow paid workers on the Rules page.`),
    plan_available: t(`${name} بيتحاسب عليك بالاستخدام. لو عندك اشتراك فيه، حوّله عليه عشان ما تدفعش مرتين.`, `${name} bills you per use. If you have its subscription, switch to it so you do not pay twice.`),
    limit_reached: t(`${name} وصل حد الطلبات اليومي اللي إنت حاطه. زوّده أو استنى لبكرة.`, `${name} reached the daily request limit you set. Raise it or wait until tomorrow.`),
    plan_limit: t(`${name} وصل حد الخدمة دلوقتي، فهو في راحة مؤقتة. دخوله سليم، والشغل بيروح لباقي الفواعلي، وهيرجع لوحده. تقدر تجرّبه دلوقتي.`, `${name} reached a limit of its service, so it is resting for now. Its sign-in is fine, work goes to your other workers, and it comes back by itself. You can also test it now.`),
    paid_team: t("كل الفواعلي في فريقك بيتحاسبوا بالاستخدام، فمش هنوزّع شغل يتخصم من رصيدك من غير موافقتك. حوّل واحد منهم للاشتراك، أو ضيف مساعد باشتراك، أو اسمح بالدفع من صفحة القواعد.", "Every worker on your team bills per use, so no work is handed out at your expense without your approval. Switch one to its subscription, add a worker that has one, or allow paid workers on the Rules page."),
    task_stuck: t(`مهمة عند ${name} عدّت وقتها ولسه شغّالة. وقّفها وراجع اللي اتعمل.`, `A task given to ${name} has run past its time. Stop it and review what it did.`),
    failing: t(`آخر مهام عند ${name} فشلت ورا بعض. السبب في صفحة المهام. جرّب الاتصال عشان تتأكد إنه بيرد.`, `The latest tasks given to ${name} failed, one after the other. The reason is on the Tasks page. Test the connection to see whether it answers.`),
  }[issue.problem];
}

const issueKey = (issue) => `${issue.problem}:${issue.agent ?? ""}`;

const DAY = 86400000;

/** Everything that waits until the user settles it, once each. */
function needs() {
  const settled = new Set(ui.data.state.settled ?? []);
  const issues = (ui.health ?? []).filter((issue) => issue.needsUser).map((issue) => ({ id: issueKey(issue), issue }));
  const long = (ui.activity?.longWork ?? []).filter((work) => (work.state === "running" ? work.needsUser : work.state === "finished" && work.progress.failed + work.progress.skipped > 0)).map((work) => ({ id: `long:${work.id}:${work.state}`, work }));
  const batches = new Set((ui.activity?.longWork ?? []).map((work) => work.id));
  const half = (ui.activity?.jobs ?? [])
    .filter((job) => ["failed", "interrupted"].includes(job.status) && job.changedFileCount > 0 && !job.handedTo && !job.reviews?.length && !batches.has(job.part?.batch) && Date.now() - new Date(job.finished ?? job.started) < 3 * DAY)
    .map((job) => ({ id: `task:${job.id}`, job }));
  return [...issues, ...[...long, ...half].filter((need) => !settled.has(need.id))];
}

const runningJobs = () => (ui.activity?.jobs ?? []).filter((job) => job.status === "running");

let healthCheck = 0;

/** Checks can overlap, and an earlier one may end last. Only the newest counts. */
async function loadHealth() {
  if (!ui.data.state.team || ui.repairing) return;
  const mine = ++healthCheck;
  const found = await invoke("team_health").catch(() => null);
  if (mine !== healthCheck) return;
  ui.health = found;
  render();
}

async function repairTeam(toolsOnly) {
  if (ui.repairing) return;
  ui.repairing = t("بنجهّز اللي ناقص…", "Repairing what is missing…");
  render();
  try {
    const reply = await invoke("repair_team", { toolsOnly });
    ui.health = reply.issues;
    ui.failures = reply.failures;
    if (!toolsOnly && !reply.failures.length) toast(t("اتصلّح. افتح محادثة جديدة في أجنتك.", "Fixed. Start a new chat in your agent."));
  } catch (error) {
    if (!toolsOnly) report(error);
  } finally {
    ui.repairing = null;
    await refresh();
    loadLink();
    render();
  }
}

const settle = (id) => change("settle", "settle", { id });

const testAccount = (agent) => run(`test-${agent}`, async () => { const reply = await invoke("test_assistant", { agent }); await refresh(); loadHealth(); toast(t(`الرد: ${isolate(reply)}`, `Reply: ${reply}`)); });

/** The one step that settles an issue, next to the words that name it. */
function issueFix(issue) {
  const agent = issue.agent;
  const settings = () => button(t("افتح إعداداته", "Open its settings"), () => openAccount(agent), { id: `fix-${issue.problem}` });
  const rulesButton = () => button(t("صفحة القواعد", "Rules page"), () => goto("rules"), { id: `fix-${issue.problem}` });
  switch (issue.problem) {
    case "no_team":
      return button(t("اختار فريقك", "Choose your team"), startEdit, { id: "fix-no_team", primary: true });
    case "no_workers":
    case "no_ready_worker":
      return button(t("ضيف فواعلي", "Add a worker"), () => goto("team"), { id: `fix-${issue.problem}` });
    case "primary_missing":
      return [DOWNLOADS[agent] && button(t("نزّله", "Get it"), () => openLink(DOWNLOADS[agent]), { id: "fix-primary_missing" }), button(t("اختار برنامج تاني", "Choose another program"), openPrimaryChoice)];
    case "primary_signed_out":
      return [button(t("سجّل دخول", "Sign in"), () => run("primary-in", async () => { await invoke("sign_in_primary"); loadHealth(); }), { id: "fix-primary_signed_out" }), ui.busy === "primary-in" && [ui.browserUrl && h("button", { class: "btn", onclick: () => openLink(ui.browserUrl) }, t("افتح صفحة تسجيل الدخول", "Open sign-in page")), h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel"))]];
    case "add_to_tool":
      return button(t("خطوات الربط", "Show the steps"), openToolGuide, { id: "fix-add_to_tool", primary: true });
    case "sign_in_needed":
      return h("div", { class: "stack wide", "data-testid": "fix-sign_in_needed" }, linkRow(agent), signInControls(agent, needs().filter((need) => need.issue?.problem === "sign_in_needed")[0]?.issue.agent === agent && !ui.health.some((other) => other.automatic)));
    case "key_needed":
      return button(t("ضيف المفتاح…", "Add the key…"), () => openAccount(agent), { id: "fix-key_needed" });
    case "key_unreadable":
    case "limit_reached":
    case "plan_available":
      return settings();
    case "assistant_paused":
      return button(t("شغّله", "Turn it on"), () => change("enable", "set_assistant_enabled", { agent, enabled: true }), { id: "fix-assistant_paused" });
    case "paid_use":
      return [service(agent)?.planAvailable && settings(), rulesButton()];
    case "paid_team":
      return rulesButton();
    case "no_project":
      return button(t("اختار الفولدر…", "Choose folder…"), chooseProject, { id: "fix-no_project" });
    case "plan_limit":
    case "failing":
      return [button(t("جرّب الاتصال", "Test the connection"), () => testAccount(agent), { id: `fix-${issue.problem}` }), issue.problem === "failing" && button(t("كل المهام", "All tasks"), () => goto("tasks"))];
    case "task_stuck":
      return runningJobs().filter((job) => job.worker === agent).slice(0, 1).map(stopButton);
    default:
      return null;
  }
}

function issueRow(issue) {
  const failed = ui.failures.filter((failure) => failure.problem === issue.problem && failure.agent === issue.agent);
  return h(
    "div",
    { class: "need" },
    h("span", { class: `need-icon ${issue.advisory ? "calm" : ""}` }, icon(issue.advisory ? "info" : "alert")),
    h("div", { class: "grow stack" }, h("p", {}, issueText(issue)), failed.map((failure) => h("p", { class: "muted small", dir: "auto" }, problem(failure.message)))),
    h("div", { class: `row ${issue.problem === "sign_in_needed" ? "wide need-inset" : ""}` }, issueFix(issue))
  );
}

function stopButton(job) {
  return button(t("وقّف المهمة", "Stop this task"), () => run("stop", async () => { await invoke("stop_job", { id: job.id }); toast(t("طلبنا منه يقف. راجع أي تعديل ما كملش.", "Asked it to stop. Check for partial edits.")); await loadActivity(); }), { id: `stop-${job.id}`, danger: true, small: true });
}

function statusCard() {
  const waiting = needs();
  const working = runningJobs().length + (ui.activity?.longWork ?? []).filter((work) => work.state === "running" && !runningJobs().some((job) => job.part?.batch === work.id)).length;
  const checking = ui.repairing || !ui.health;
  const primary = ui.data.state.team.primary;
  const [symbol, tone, title, detail] = checking
    ? [null, "", ui.repairing ? t("بنصلّح…", "Fixing…") : t("بنفحص الفريق…", "Checking the team…"), ui.repairing]
    : waiting.length
      ? ["hand", "warn", waiting.length === 1 ? t("فيه حاجة محتاجاك", "One thing needs you") : t(`محتاجك في ${waiting.length}`, `${waiting.length} things need you`)]
      : working
        ? ["hammer", "info", t("الفريق شغّال", "Your team is working"), working === 1 ? t("مهمة واحدة ماشية، ومش محتاجين منك حاجة.", "One task is under way, and nothing needs you.") : t(`${working === 2 ? "مهمتين ماشيين" : `${working} مهام ماشية`}، ومش محتاجين منك حاجة.`, `${working} tasks are under way, and nothing needs you.`)]
        : ["check", "good", t("الفريق جاهز", "Your team is ready"), t(`اكتب شغلك في ${label(primary)} كالعادة، وهو يوزّعه على الفريق.`, `Write your request in ${label(primary)} as usual. It hands the work to the team.`)];
  const automatic = ui.health?.some((issue) => issue.automatic);
  return h(
    "section",
    { class: "card", "data-testid": checking ? "team-checking" : waiting.length ? "team-health" : "team-healthy" },
    h("div", { class: "status-head" }, symbol ? h("span", { class: `circle ${tone}` }, icon(symbol)) : h("span", { class: "circle" }, h("span", { class: "spin", "aria-hidden": "true" })), h("div", { role: "status" }, h("h2", { class: "headline" }, title), detail && h("p", { class: "muted" }, detail))),
    !checking && waiting.length > 0 && h("div", { class: "rows lined" }, waiting.map((need) => (need.issue ? issueRow(need.issue) : need.work ? longNeed(need) : halfDone(need)))),
    h(
      "div",
      { class: "row" },
      ui.repairing
        ? h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel"))
        : [automatic && button(t("صلّح كل حاجة", "Fix everything"), () => repairTeam(false), { id: "fix-everything", primary: true }), button(t("فحص جاهزية النظام", "Check the system"), () => run("health", async () => { ui.failures = []; await loadHealth(); await loadLink(); }), { id: "check-system" }), ui.busy === "health" && h("span", { class: "spin" })]
    )
  );
}

function longNeed({ id, work }) {
  return h(
    "div",
    { class: "need" },
    h("span", { class: "need-icon" }, icon("alert")),
    h("div", { class: "grow stack" }, h("strong", { dir: "auto" }, work.title), h("p", { class: "muted" }, work.state === "running" ? work.waiting : t("خلص، وفيه أجزاء ما كملتش: ", "It ended without some of its parts: ") + work.summary)),
    h("div", { class: "row" }, work.state === "running" ? longFix(work) : [button(t("جرّب اللي ما خلصش تاني", "Try the unfinished parts again"), () => longAction(work, "retry")), button(t("سيبها زي ما هي", "Leave it as it is"), () => settle(id), { id: "leave" })])
  );
}

function halfDone({ id, job }) {
  return h(
    "div",
    { class: "need" },
    h("span", { class: "need-icon" }, icon("alert")),
    h("div", { class: "grow stack" }, h("strong", { dir: "auto" }, job.title), h("p", { class: "muted" }, t(`المهمة دي ما كملتش عند ${label(job.worker)}، وسابت ملفات متغيّرة: ${job.changedFileCount}.`, `${label(job.worker)} did not finish this task, and it left changed files: ${job.changedFileCount}.`))),
    h("div", { class: "row" }, changesButton(job), button(t("سيبها زي ما هي", "Leave it as it is"), () => settle(id), { id: "leave" }))
  );
}

/** Worth knowing, while the work goes on without the user. */
function notesCard() {
  const notes = (ui.health ?? []).filter((issue) => !issue.needsUser);
  if (!notes.length || ui.repairing) return null;
  return fold("notes", t(`ملاحظات، والشغل ماشي (${notes.length})`, `Notes, while work goes on (${notes.length})`), null, h("div", { class: "rows" }, notes.map(issueRow)));
}

/* ---------- The first task ---------- */

function firstTaskCard() {
  const team = ui.data.state.team;
  const first = ui.first;
  const untouched = ui.activity && !ui.activity.jobs.length && !(ui.data.state.settled ?? []).includes("first-task");
  if (!first && (!untouched || !ui.health || needs().some((need) => need.issue && !need.issue.advisory) || !team.workers.length)) return null;
  const start = () => {
    ui.first = { state: "running", since: Date.now() };
    render();
    invoke("first_task").then((made) => { ui.first = { state: "done", ...made }; }, (error) => { ui.first = { state: "failed", error: problem(error) }; }).then(async () => { await loadActivity(); render(); });
  };
  const later = () => { ui.first = null; settle("first-task"); };
  if (first?.state === "running") {
    const job = runningJobs()[0];
    return h("section", { class: "card" }, h("div", { class: "row" }, h("span", { class: "spin", "aria-hidden": "true" }), h("strong", { role: "status" }, job ? t(`${label(job.worker)} شغّال على أول مهمة`, `${label(job.worker)} is working on your first task`) : t("بنسلّم أول مهمة…", "Handing over your first task…")), h("span", { class: "muted", dir: "ltr", "data-since": first.since }, elapsed(first.since))));
  }
  if (first?.state === "done") {
    return card(
      t(`${label(first.job.worker)} خلّص أول مهمة`, `${label(first.job.worker)} finished your first task`),
      null,
      h("p", {}, t(`الفريق شغّال. ابدأ محادثة جديدة في ${label(team.primary)} واطلب شغلك عادي، وهو هيوزّعه عليهم.`, `Your team works. Start a new chat in ${label(team.primary)} and ask for your work as usual. It hands the parts to them.`)),
      h("div", { class: "row" }, h("button", { class: "btn primary", "data-testid": "open-first-page", onclick: () => invoke("open_first_page").catch(report) }, t("افتح الصفحة", "Open the page")), button(t("تمام", "Done"), later))
    );
  }
  if (first?.state === "failed") return card(t("أول مهمة ما كملتش", "The first task did not finish"), null, h("p", { dir: "auto" }, first.error), h("div", { class: "row" }, button(t("جرّب تاني", "Try again"), start), button(t("بعدين", "Later"), later)));
  return card(
    t("جرّب أول مهمة", "Try your first task"),
    null,
    h("p", { class: "muted" }, t("واحد من فواعليتك هيعمل صفحة ترحيب صغيرة في فولدر تدريب، وتفتحها بنفسك. بتاخد دقيقة أو اتنين، وبتتحسب من اشتراكه زي أي مهمة.", "One of your workers makes a small welcome page in a practice folder, and you open it. It takes a minute or two and counts toward that worker's plan like any task.")),
    h("div", { class: "row" }, button(t("ابعت أول مهمة", "Send the first task"), start, { id: "first-task", primary: true }), button(t("بعدين", "Later"), later))
  );
}

/* ---------- The workers now ---------- */

const STOPS = ["tool_missing", "sign_in_needed", "key_needed", "key_unreadable", "assistant_paused", "paid_use", "limit_reached"];

/** What one member of the team is doing, in the order that explains it best. */
function member(agent, place) {
  const item = service(agent);
  const job = runningJobs().find((running) => running.worker === agent);
  if (job) return { agent, place, job, tone: "info", state: t("شغّال", "Working"), text: job.title };
  const issue = (ui.health ?? []).find((known) => known.agent === agent && STOPS.includes(known.problem));
  if (issue) return { agent, place, issue, tone: "bad", state: t("محتاجك", "Needs you"), text: needs().some((need) => need.id === issueKey(issue)) ? null : issueText(issue) };
  if (item.setAside) return { agent, place, tone: "", state: t("متوقف باختيارك", "Off by your choice"), text: t("بيتحاسب بالاستخدام، وإنت مختار الاشتراكات بس، فمش بياخد شغل.", "It bills per use and you chose subscriptions only, so it gets no work.") };
  const rest = item.cooldown;
  if (rest && new Date(rest.until) > new Date()) {
    const heir = (ui.activity?.jobs ?? []).find((job) => job.worker === agent && job.handedTo && new Date(job.finished ?? job.started) >= new Date(rest.since) - 60000)?.handedTo;
    const after = heir ? t(` شغله راح لـ${label(heir)}.`, ` ${label(heir)} took its work over.`) : "";
    const time = moment(rest.until);
    if (rest.reason === "failure") return { agent, place, tone: "warn", state: t("بعد الباقيين", "After the others"), text: t(`آخر مهمة ما كملتش معاه، فهيتسأل بعد الباقيين لحد ${time}.`, `Its last task did not finish, so it is asked after the others until ${time}.`) + after };
    const words = rest.stated
      ? t(`حد الاشتراك خلص. هيبدأ من جديد ${time}.`, `Its plan is used up. It starts over ${time}.`)
      : rest.reason === "plan"
        ? t(`حد الاشتراك خلص دلوقتي. هنجرّبه تاني ${time}.`, `Its plan has no use left for now. It is tried again at ${time}.`)
        : t(`وصله طلبات كتير في وقت قليل. هيرجع ${time}.`, `It had too many requests in a short time. It is back at ${time}.`);
    return { agent, place, tone: "warn", state: t("في راحة", "Resting"), text: words + after };
  }
  if (!item.ready || !ui.health) return { agent, place, tone: "", state: t("بنتأكد منه…", "Checking…") };
  return { agent, place, ready: true, tone: "good", state: t("جاهز", "Ready") };
}

function crew() {
  const team = ui.data.state.team;
  if (!team) return [];
  const workers = team.workers.map((agent, index) => member(agent, index + 1));
  return team.designer && !team.workers.includes(team.designer) ? [...workers, member(team.designer, null)] : workers;
}

function limitName(minutes) {
  if (minutes === 10080) return t("حد الأسبوع", "Weekly limit");
  if (minutes === 1440) return t("حد اليوم", "Daily limit");
  if (minutes > 0 && minutes % 1440 === 0) return t(`حد ${minutes / 1440} يوم`, `${minutes / 1440}-day limit`);
  if (minutes > 0 && minutes % 60 === 0) return t(`حد ${minutes / 60} ساعات`, `${minutes / 60}-hour limit`);
  return t("حد الاشتراك", "Plan limit");
}

const limitLine = (agent) => (service(agent).limits ?? []).map((window) => `${limitName(window.minutes)}: ${t(`مستخدم ${window.used}%`, `${window.used}% used`)}`).join(" · ");

function jobNote(job) {
  const parts = [
    job.part && t(`جزء ${job.part.number} من ${job.part.of}`, `Part ${job.part.number} of ${job.part.of}`),
    job.takenFrom && t(`استلمها مكان ${label(job.takenFrom)}`, `Took over from ${label(job.takenFrom)}`),
    job.handedTo && t(`اتنقلت لـ${label(job.handedTo)}`, `Handed to ${label(job.handedTo)}`),
  ].filter(Boolean);
  return parts.length ? parts.join(" · ") : null;
}

function crewCard() {
  const all = crew();
  if (!all.length) return null;
  const working = all.filter((one) => one.job).length;
  return h(
    "section",
    { class: "card" },
    h("div", { class: "row between" }, h("h2", {}, t("الفواعليه دلوقتي", "Your workers now")), h("span", { class: "muted small" }, !working ? t("بالترتيب اللي اخترته", "In the order you chose") : working === 1 ? t("واحد شغّال", "1 working") : t(`${working} شغالين مع بعض`, `${working} working at the same time`))),
    rows(
      all.map((one) =>
        h(
          "div",
          { class: "crew" },
          h("span", { class: "crew-place muted small" }, one.place ?? "✦"),
          h(
            "div",
            { class: "grow stack" },
            h("div", { class: "row between" }, h("span", {}, h("strong", {}, label(one.agent)), !one.place && h("span", { class: "muted small" }, ` ${t("مستشار التصميم", "Design advisor")}`)), pill(one.state, one.tone)),
            one.text && h("p", { class: one.job ? "" : "muted small", dir: one.job ? "auto" : undefined }, one.text),
            limitLine(one.agent) && h("p", { class: "muted small" }, limitLine(one.agent)),
            one.job && jobNote(one.job) && h("p", { class: "muted small" }, jobNote(one.job)),
            one.job && h("div", { class: "row between" }, h("span", { class: "row muted" }, h("span", { class: "spin", "aria-hidden": "true" }), h("span", { dir: "ltr", class: "small", "data-since": one.job.started }, elapsed(one.job.started))), stopButton(one.job))
          )
        )
      )
    ),
    h("div", { class: "row" }, h("button", { class: "btn", "data-testid": "relay", onclick: openRelay }, t("مين هيستلم لو حد وقف؟", "Who takes over if one stops?")))
  );
}

const KINDS = () => ({ general: t("عام", "General"), code: t("برمجة", "Code"), research: t("بحث", "Research"), review: t("مراجعة", "Review"), design: t("تصميم", "Design") });

/** Who would get a task now. Nothing is sent. */
function openRelay() {
  let kind = "general";
  let found = null;
  invoke("relay").then((reply) => { found = reply; render(); }, report);
  openModal(() => {
    const workers = found?.[kind].workers ?? [];
    const designer = kind === "design" ? ui.data.state.team.designer : null;
    const out = crew().filter((one) => !workers.includes(one.agent) && (designer ? one.agent === designer : one.place));
    return [
      h("h2", {}, t("مين هيستلم لو حد وقف؟", "Who takes over if one stops?")),
      h("p", { class: "muted small" }, t("ده اللي هيحصل لو بعتّ مهمة دلوقتي. مفيش حاجة بتتبعت ومفيش حاجة بتتصرف.", "This is what happens to a task sent now. Nothing is sent and nothing is spent.")),
      segmented(Object.entries(KINDS()), kind, (value) => { kind = value; render(); }),
      !found && busyRow(t("بنشوف مين يقدر يستلم", "Finding who can take it")),
      workers.map((agent, index) => h("div", { class: "row" }, h("span", { class: `place ${index ? "" : "first"}` }, index + 1), h("span", {}, index ? t(`لو ${label(workers[index - 1])} وقف، ${label(agent)} يكمّل`, `If ${label(workers[index - 1])} stops, ${label(agent)} goes on`) : t(`${label(agent)} يستلم`, `${label(agent)} gets it`)))),
      found && !workers.length && h("p", { class: "notice" }, designer ? t(`${label(designer)} مش هيقدر يستلم شغل التصميم دلوقتي، ومحدش بيعمله مكانه.`, `${label(designer)} cannot take design work now, and nobody does it in its place.`) : t("محدش يقدر يستلم الشغل ده دلوقتي.", "Nobody can take this work now.")),
      workers.length > 0 && h("p", { class: "muted small" }, designer ? t("شغل التصميم بيستنى مستشار التصميم. محدش بيعمله مكانه.", "Design work waits for your design advisor. Nobody does it in its place.") : t("بعد كده المهمة بترجع للأساسي ويقولك.", "After that the task goes back to your primary, which tells you.")),
      found && out.length > 0 && rows(out.map((one) => h("div", { class: "row between" }, h("strong", {}, label(one.agent)), pill(one.state, one.tone), one.text && h("p", { class: "muted small wide" }, one.text)))),
      h("div", { class: "row end" }, h("button", { class: "btn", "data-testid": "close-modal", onclick: closeModal }, t("تمام", "Done"))),
    ];
  });
}

/* ---------- The past week ---------- */

function weekCard() {
  const week = ui.activity?.week;
  if (!week) return null;
  const any = week.finished + week.unfinished > 0;
  const most = Math.max(1, ...week.shares.map((share) => share.tasks));
  const tile = (value, words) => h("div", { class: "tile" }, h("strong", {}, number(value)), h("span", { class: "muted small" }, words));
  return h(
    "section",
    { class: "card" },
    h("div", { class: "row between" }, h("h2", {}, t("آخر 7 أيام", "The past 7 days")), h("button", { class: "btn", onclick: () => goto("tasks") }, t("كل المهام", "All tasks"))),
    any
      ? [
          h("div", { class: "tiles" }, tile(week.finished, t("مهمة خلصت", "tasks finished")), tile(week.takenOver, t("كمّلها واحد تاني", "taken over by another worker")), tile(week.sentBack, t("رجعت من المراجعة", "sent back in review")), tile(week.unfinished, t("ما كملتش", "not finished"))),
          h("div", { class: "stack" }, week.shares.map((share) => h("div", { class: "share" }, h("span", {}, label(share.worker)), bar(share.tasks / most, "yellow"), h("span", { class: "muted" }, number(share.tasks))))),
        ]
      : h("p", { class: "muted" }, t("لسه مفيش مهام راحت للفريق الأسبوع ده.", "No tasks went to the team this week.")),
    pulse()
  );
}

// Answers the question a user cannot see from a chat: is work being handed over?
function pulse() {
  const seen = ui.activity?.pulse;
  const primary = ui.data.state.team.primary;
  if (!seen || !lead(primary)?.enforced || ui.link?.state !== "connected") return null;
  const [tone, badge] = !seen.lastSeen
    ? ["warn", t("لسه ما استلمش الأوامر", "Not picked up yet")]
    : seen.delegated
      ? ["good", t("أيوه", "Yes")]
      : seen.directEdits
        ? ["bad", t("لأ، بيشتغل لوحده", "No, it works alone")]
        : ["", t("متوصل ومستني أول شغل", "Connected, waiting for its first work")];
  return h(
    "div",
    { class: "stack topline", "data-testid": "team-pulse" },
    h("div", { class: "row between" }, h("strong", {}, t(`${label(primary)} بيوزّع الشغل؟`, `Is ${label(primary)} handing work over?`)), pill(badge, tone)),
    h("p", { class: "muted small" }, seen.lastSeen ? t(`سلّم ${seen.delegated} مهمة، وعمل ${seen.directEdits} تعديل بنفسه.`, `It handed over ${seen.delegated} tasks and made ${seen.directEdits} edits itself.`) : t(`اقفل المحادثة المفتوحة وافتح محادثة جديدة في ${label(primary)}. لازم تشوف أول سطر فيها: «الفواعلي شغّال».`, `Close the open chat and start a new one in ${label(primary)}. It should begin with “Sudo Interns is on”.`))
  );
}

function home() {
  if (!ui.data.state.team) return [noTeam()];
  return [updateNotice(), statusCard(), firstTaskCard(), notesCard(), longWorkCard(), crewCard(), weekCard()];
}

const noTeam = () => card(t("لسه ما اخترتش فريقك", "You have not chosen your team yet"), null, h("div", { class: "row" }, button(t("اختار فريقك", "Choose your team"), startEdit, { id: "choose-team", primary: true })));

function updateNotice() {
  const version = ui.data.updates?.available;
  if (!version || ui.updateHidden === version) return null;
  return h("div", { class: "notice row between", "data-testid": "update-notice" }, h("span", {}, t(`فيه نسخة أحدث من التطبيق: ${isolate(version)}`, `A newer version of the app is available: ${version}`)), h("div", { class: "row" }, h("button", { class: "btn", onclick: () => openLink("https://daxow.com/fawaly") }, t("نزّلها", "Get it")), h("button", { class: "btn", onclick: () => { ui.updateHidden = version; render(); } }, t("إخفاء", "Dismiss"))));
}
