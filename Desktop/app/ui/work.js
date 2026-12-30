"use strict";

/* Work: tasks and what they changed, long work, consultations, use and limits. */

async function loadActivity() {
  try {
    ui.activity = await invoke("activity");
    render();
  } catch (error) {
    report(error);
  }
}

let servicesRead = 0;

// Redraws only when something changed, so reading and typing are left in peace.
async function refreshActivity() {
  try {
    const latest = await invoke("activity");
    const changed = JSON.stringify(latest) !== JSON.stringify(ui.activity);
    if (changed || Date.now() - servicesRead > 30000) {
      const services = await invoke("list_services");
      servicesRead = Date.now();
      const moved = JSON.stringify(services) !== JSON.stringify(ui.data.services);
      ui.data.services = services;
      ui.activity = latest;
      if (changed || moved) quietRender();
    }
  } catch {
    // The next look may work, and a page the user is reading should not report it.
  }
}

/* ---------- Long work ---------- */

const longAction = (work, action) => run("long", async () => { await invoke("long_work_control", { id: work.id, action }); await loadActivity(); });

/** The one thing only the user can do, wherever they read that it is needed. */
function longFix(work) {
  if (work.reason === "access" && work.workspace) return button(t(`اسمح بالتعديل في «${isolate(folderName(work.workspace))}»`, `Allow changes in “${folderName(work.workspace)}”`), () => run("long", async () => { await invoke("allow_folder", { path: work.workspace }); await refresh(); await loadActivity(); loadHealth(); }), { title: work.workspace, id: "allow-folder" });
  if (work.reason === "workers") return button(t("افتح الحسابات", "Open accounts"), () => goto("accounts"));
  return null;
}

function longWorkCard() {
  const urgency = (work) => ({ running: work.needsUser ? 0 : 1, paused: 2, finished: 3, stopped: 4 })[work.state];
  const all = [...(ui.activity?.longWork ?? [])].sort((a, b) => urgency(a) - urgency(b) || new Date(b.created) - new Date(a.created));
  if (!all.length) return null;
  const shown = ui.open.allLong ? all : all.slice(0, 3);
  const tone = (work) => (work.state === "running" ? (work.needsUser ? "bad" : work.waiting ? "warn" : "info") : work.state === "finished" ? (work.progress.failed ? "warn" : "good") : "");
  return card(
    t("الشغل الطويل", "Long work"),
    t("بيكمّل حتى لو قفلت المحادثة أو التطبيق.", "It goes on even if you close the chat or the app."),
    h(
      "div",
      { class: "rows lined", "data-testid": "long-work" },
      shown.map((work) =>
        h(
          "div",
          { class: "stack" },
          h("div", { class: "row between" }, h("strong", { dir: "auto", class: "grow" }, work.title), pill(work.label, tone(work))),
          bar(work.progress.total ? (work.progress.done + work.progress.failed + work.progress.skipped) / work.progress.total : 0, tone(work)),
          h("p", { class: "muted small" }, work.summary),
          work.waiting && work.state === "running" && h("p", { class: work.needsUser ? "bad-text" : "muted" }, work.waiting),
          h(
            "div",
            { class: "row" },
            work.state === "running" && [longFix(work), button(t("وقفة مؤقتة", "Pause"), () => longAction(work, "pause"), { small: true }), button(t("إيقاف…", "Stop…"), () => confirmFirst(t("توقف الشغل ده؟", "Stop this work?"), t("اللي خلص محفوظ، واللي شغّال دلوقتي هيقف في نصه. تقدر تكمّله بعدين.", "What is finished stays. Parts under way stop where they are. You can resume it later."), t("أوقفه", "Stop it"), () => longAction(work, "stop")), { small: true, danger: true })],
            ["paused", "stopped"].includes(work.state) && button(t("كمّل", "Resume"), () => longAction(work, "resume"), { small: true }),
            work.state === "finished" && work.progress.failed + work.progress.skipped > 0 && button(t("جرّب اللي ما خلصش تاني", "Try the unfinished parts again"), () => longAction(work, "retry"), { small: true })
          )
        )
      )
    ),
    all.some((work) => work.state === "running") && ui.data.state.team?.workers.includes("kimi") && h("p", { class: "muted small" }, t("Kimi مش بيشارك في الشغل الطويل: اشتراكه للاستخدام التفاعلي بس.", "Kimi takes no part in long work: its plan is for interactive use only.")),
    all.length > 3 && h("button", { class: "link", onclick: () => { ui.open.allLong = !ui.open.allLong; render(); } }, ui.open.allLong ? t("اعرض أقل", "Show less") : t(`اعرض الكل (${all.length})`, `Show all (${all.length})`))
  );
}

/* ---------- Tasks ---------- */

/** One word for the state of a task: [filter, words, tone]. */
function jobState(job) {
  if (job.handedTo && job.status !== "running") return ["handed", t("اتنقلت لواحد تاني", "Handed to another worker"), ""];
  return (
    {
      running: ["running", t("شغّالة", "Running"), "info"],
      completed: ["completed", t("مكتملة", "Completed"), "good"],
      needs_handoff: ["review", t("محتاجة مراجعة الأساسي", "Needs primary review"), "warn"],
      reviewed: ["accepted", t("اتقبلت بعد المراجعة", "Accepted after review"), "good"],
      changes_requested: ["changes", t("محتاجة تعديل", "Changes requested"), "warn"],
      rejected: ["rejected", t("مرفوضة بعد المراجعة", "Rejected after review"), "bad"],
      cancelled: ["cancelled", t("اتلغت", "Cancelled"), ""],
      interrupted: ["failed", t("اتقطعت قبل ما تخلص", "Interrupted"), "bad"],
    }[job.status] || ["failed", t("فاشلة", "Failed"), "bad"]
  );
}

const FILTERS = () => [
  ["all", t("كل المهام", "All tasks")],
  ["running", t("شغّالة", "Running")],
  ["review", t("محتاجة مراجعة", "Needs review")],
  ["accepted", t("مقبولة", "Accepted")],
  ["completed", t("مكتملة", "Completed")],
  ["changes", t("طلب تعديل", "Changes requested")],
  ["handed", t("اتنقلت لغيره", "Handed over")],
  ["rejected", t("مرفوضة", "Rejected")],
  ["failed", t("فاشلة", "Failed")],
  ["cancelled", t("ملغاة", "Cancelled")],
];

function confinementLabel(value) {
  return (
    {
      app_enforced: t("الملفات من أدوات التطبيق بس", "Files through the app's tools only"),
      landlock_git_monitored: t("محصور جوّه المشروع، و\u2068.git\u2069 تحت المراقبة", "Limited to the project; .git monitored"),
      tool_level: t("محدود بإعدادات الأداة، مش النظام", "Limited by the tool's settings, not the OS"),
      unconfined_by_choice: t("من غير حدود (باختيارك)", "No boundary (your choice)"),
      no_project_access: t("نصي بس، من غير وصول للمشروع", "Text only, no project access"),
    }[value] || value
  );
}

/** What changed on disk, because a worker can say it finished without changing anything. */
function changedFiles(job) {
  const total = job.changedFileCount;
  if (total == null || job.status === "running") return null;
  if (!total) return job.confinement === "no_project_access" ? null : h("p", { class: "muted small" }, t("المهمة دي ما غيّرتش أي ملف في المشروع.", "This worker did not change any project file."));
  const files = job.changedFiles ?? [];
  const hidden = total - files.length;
  return h("div", { class: "stack" }, h("strong", { class: "small" }, t(`الملفات المتغيرة: ${total}`, `Changed files: ${total}`)), files.length > 0 && h("div", { class: "pre ltr", dir: "ltr" }, files.join("\n") + (hidden > 0 ? `\n… +${hidden}` : "")), changesButton(job));
}

const changesButton = (job) => (ui.activity?.kept ?? []).includes(job.id) && job.changedFileCount > 0 && h("div", { class: "row" }, h("button", { class: "btn small-btn", "data-testid": `changes-${job.id}`, onclick: () => openChanges(job) }, t("شوف التعديلات أو ارجع فيها…", "See the changes or take them back…")));

function jobCard(job) {
  const [, words, tone] = jobState(job);
  const reviews = job.reviews ?? [];
  const decision = { accepted: [t("مقبول", "Accepted"), "good"], changes_requested: [t("محتاجة تعديل", "Changes requested"), "warn"], rejected: [t("مرفوض", "Rejected"), "bad"] };
  const when = job.status === "running" ? clock(job.started) : moment(job.finished ?? job.started);
  return disclosure(
    `job-${job.id}`,
    { class: "card fold" },
    false,
    h("summary", {}, h("span", { class: "fold-title" }, h("strong", { dir: "auto" }, job.title), h("span", { class: "muted small" }, `${label(job.worker)} · ${when}`)), pill(words, tone)),
    h(
      "div",
      { class: "stack loose" },
      h("p", { class: "muted small" }, [t(`نفّذها: ${label(job.worker)}`, `Worker: ${label(job.worker)}`), t(`الأساسي: ${label(job.primary)}`, `Primary: ${label(job.primary)}`), job.finished && t(`الوقت: ${isolate(elapsed(job.started, job.finished))}`, `Time: ${elapsed(job.started, job.finished)}`), job.confinement && confinementLabel(job.confinement)].filter(Boolean).join(" · ")),
      jobNote(job) && h("p", { class: "small" }, jobNote(job)),
      job.status === "running" && h("div", { class: "row" }, stopButton(job)),
      changedFiles(job),
      job.gitChanges?.length > 0 && h("div", { class: "notice" }, t("اتغيّرت ملفات جوّه \u2068.git\u2069 أثناء المهمة. راجعها.", "Files inside .git changed during this job. Please review them."), h("div", { class: "pre ltr", dir: "ltr" }, job.gitChanges.join("\n"))),
      job.gitScanIncomplete && h("div", { class: "notice" }, t("المشروع كبير قوي ومقدرناش نفحص كل ملفات \u2068.git\u2069. راجع \u2068.git/config\u2069 و\u2068.git/hooks\u2069 بنفسك.", "This project is too large to check every .git file. Please inspect .git/config and .git/hooks yourself.")),
      job.result && h("div", { class: "stack" }, h("strong", { class: "small" }, t("التقرير", "Worker report")), h("div", { class: "pre words", dir: "auto" }, ["completed", "needs_handoff"].includes(job.status) || reviews.length ? job.result : problem(job.result))),
      reviews.map((review, index) =>
        h(
          "div",
          { class: "stack topline" },
          h("div", { class: "row" }, h("strong", { class: "small" }, reviews.length > 1 ? t(`مراجعة ${index + 1} من ${reviews.length}`, `Review ${index + 1} of ${reviews.length}`) : t("مراجعة الأساسي", "Primary review")), decision[review.decision] && pill(...decision[review.decision]), h("span", { class: "muted small" }, `${label(review.primary)}${review.score ? ` · ${t("التقييم", "Score")} ${isolate(`${review.score}/5`)}` : ""}`)),
          h("p", { dir: "auto" }, review.summary),
          review.verification && h("p", { class: "muted small", dir: "auto" }, `${t("أدلة التحقق: ", "Verification evidence: ")}${review.verification}`)
        )
      )
    )
  );
}

function tasks() {
  const query = ui.search.trim().toLowerCase();
  const all = ui.activity?.jobs ?? [];
  const matching = all.filter((job) => (ui.filter === "all" || jobState(job)[0] === ui.filter) && (!query || `${job.title} ${job.result ?? ""}`.toLowerCase().includes(query)));
  const shown = matching.slice(0, ui.shownJobs);
  const empty = ui.search
    ? [t("مفيش نتايج بتطابق البحث ده", "No results match this search"), t("غيّر كلمة البحث أو الفلتر.", "Try a different search word or filter.")]
    : ui.filter !== "all"
      ? [t("مفيش عناصر تحت الفلتر ده", "Nothing under this filter yet"), t("جرّب فلتر تاني.", "Try another filter.")]
      : [t("لسه مفيش مهام", "No tasks yet"), t("اكتب شغلك للأساسي كالعادة. كل مهمة يوزّعها هتظهر هنا بنتيجتها.", "Ask your primary for work as usual. Every task it hands out shows here with its result.")];
  return [
    longWorkCard(),
    h(
      "div",
      { class: "row" },
      h("input", { type: "search", class: "grow", value: ui.search, placeholder: t("ابحث في المهام…", "Search tasks…"), "aria-label": t("ابحث في المهام", "Search tasks"), "data-testid": "search-tasks", oninput: (event) => { ui.search = event.target.value; render(); } }),
      choice(FILTERS(), ui.filter, (value) => { ui.filter = value; render(); }, { class: "short", "aria-label": t("نوع المهام", "Which tasks"), "data-testid": "filter-tasks" })
    ),
    !ui.activity && busyRow(t("بنقرا السجل", "Reading the history")),
    ui.activity && !shown.length && card(empty[0], empty[1]),
    shown.map(jobCard),
    matching.length > shown.length && h("div", { class: "row" }, h("button", { class: "btn", "data-testid": "older", onclick: () => { ui.shownJobs += 50; render(); } }, t("اعرض الأقدم كمان", "Show the older ones too")), h("span", { class: "muted small" }, t(`ظاهر أحدث ${shown.length} من ${matching.length}.`, `The newest ${shown.length} of ${matching.length} are shown.`))),
  ];
}

/* ---------- What one task changed ---------- */

const NOTHING_TO_SHOW = () => ({
  binary: t("ده مش ملف نصي، فمش هينفع نوري الفرق.", "This is not a text file, so there is no comparison to show."),
  long: t("الملف كبير على العرض هنا.", "This file is too long to show here."),
  missing: t("مفيش نسخة محفوظة من الملف ده.", "There is no saved copy of this file."),
  unchanged: t("المحتوى زي ما هو، واللي اتغيّر أذونات الملف بس.", "The content is the same. Only the file's permissions changed."),
});

function openChanges(job) {
  const view = { changes: null, path: null, diff: null, notes: [], writing: null, plan: null, failed: null };
  const read = async () => {
    try {
      view.changes = await invoke("task_changes", { id: job.id });
      if (view.changes.files.length) await show(view.changes.files[0].path);
    } catch (error) {
      view.failed = problem(error);
    }
    render();
  };
  const show = async (path) => {
    Object.assign(view, { path, diff: null, writing: null });
    render();
    const diff = await invoke("task_diff", { id: job.id, path }).catch((error) => { report(error); return { kind: "missing" }; });
    if (view.path === path) view.diff = diff;
    render();
  };
  const kinds = { added: [t("جديد", "new"), "good"], removed: [t("اتمسح", "deleted"), "bad"], changed: [t("اتعدّل", "changed"), "warn"] };
  const line = (one) => {
    const at = view.notes.findIndex((note) => note.path === view.path && note.old === one.old && note.new === one.new);
    const writing = view.writing && view.writing.old === one.old && view.writing.new === one.new;
    const open = () => { view.writing = { path: view.path, old: one.old, new: one.new, line: one.text, text: view.notes[at]?.text ?? "" }; render(); document.querySelector('[data-testid="note-text"]')?.focus(); };
    const said = { same: t("سطر", "Line"), added: t("سطر اتضاف", "Added line"), removed: t("سطر اتشال", "Removed line") }[one.kind];
    return [
      h("button", { class: `line ${one.kind}`, dir: "ltr", "aria-label": `${said} ${one.new ?? one.old}: ${one.text}`, title: t("دوس عشان تكتب ملاحظة على السطر ده", "Click to write a note on this line"), onclick: open }, h("span", { class: "line-number" }, one.old ?? ""), h("span", { class: "line-number" }, one.new ?? ""), h("span", { class: "line-sign" }, { same: " ", added: "+", removed: "−" }[one.kind]), h("span", { class: "line-text" }, one.text || " ")),
      at >= 0 && !writing && h("div", { class: "line-note", dir: "auto" }, view.notes[at].text),
      writing &&
        h(
          "div",
          { class: "line-note stack", dir: ui.arabic ? "rtl" : "ltr" },
          h("textarea", { rows: 3, value: view.writing.text, maxlength: 2000, "aria-label": t("ملاحظتك على السطر ده", "Your note on this line"), placeholder: t("ملاحظتك على السطر ده", "Your note on this line"), "data-testid": "note-text", oninput: (event) => { view.writing.text = event.target.value; } }),
          h("div", { class: "row" }, h("button", { class: "btn small-btn primary", "data-testid": "keep-note", onclick: () => { if (at >= 0) view.notes.splice(at, 1); if (view.writing.text.trim()) view.notes.push({ ...view.writing, text: view.writing.text.trim() }); view.writing = null; render(); } }, t("احفظ الملاحظة", "Keep note")), h("button", { class: "btn small-btn", onclick: () => { view.writing = null; render(); } }, t("إلغاء", "Cancel")))
        ),
    ];
  };
  const undone = () => view.changes.undone;
  const turn = (partly) => run("undo", async () => {
    const back = undone();
    await invoke("undo_task", { id: job.id, partly });
    view.plan = null;
    view.changes = await invoke("task_changes", { id: job.id });
    await refresh();
    await loadActivity();
    toast(back ? t("التعديلات رجعت.", "The changes are back.") : t("رجّعنا الملفات زي ما كانت.", "The files are as they were before."));
  });
  const list = (words, files) => files.length > 0 && h("div", { class: "stack" }, h("p", {}, words), h("div", { class: "pre ltr", dir: "ltr" }, files.join("\n")));
  const plan = () => {
    const { ready, changedSince, notSaved } = view.plan;
    const files = t(ready.length === 1 ? "ملف واحد" : `${ready.length} ملفات`, ready.length === 1 ? "1 file" : `${ready.length} files`);
    const partly = changedSince.length + notSaved.length > 0;
    return h(
      "div",
      { class: "notice stack" },
      h("strong", {}, !ready.length ? t("مفيش حاجة نرجع فيها", "There is nothing to take back") : undone() ? t(`نرجّع تعديلات المهمة في ${files}؟`, `Bring this task's changes back in ${files}?`) : t(`نرجّع ${files} لشكل ما قبل المهمة؟`, `Put ${files} back as before this task?`)),
      list(t("الملفات دي اتغيّرت بعد المهمة، ومش هنلمسها:", "These changed after the task and stay as they are:"), changedSince),
      list(t("الملفات دي مفيش منها نسخة محفوظة:", "There is no saved copy of these:"), notSaved),
      ready.length > 0 && !undone() && h("p", { class: "small" }, t("تقدر ترجّعها تاني من نفس المكان لمدة 30 يوم.", "You can change your mind here for 30 days.")),
      h("div", { class: "row" }, ready.length > 0 && button(partly ? t(`كمّل في الباقي (${ready.length})`, `Go on with the rest (${ready.length})`) : undone() ? t("رجّع التعديل تاني", "Bring the changes back") : t("ارجع في التعديل ده", "Take this task back"), () => turn(partly), { id: "confirm-undo", primary: true }), h("button", { class: "btn", onclick: () => { view.plan = null; render(); } }, t("إلغاء", "Cancel")))
    );
  };
  const send = () => run("notes", async () => {
    await invoke("send_notes", { id: job.id, notes: view.notes });
    ui.notesSending[job.id] = true;
    view.notes = [];
    toast(t("اتبعتت. هتلاقي المهمة الجديدة في الشغل.", "Sent. The new task is in your work list."));
    loadActivity();
  });
  openModal(() => {
    const changes = view.changes;
    const wide = [
      h("h2", { dir: "auto" }, job.title),
      view.failed && h("p", { class: "notice" }, view.failed),
      !changes && !view.failed && busyRow(t("لحظات…", "Working…")),
      changes && [
        h("p", { class: "muted small" }, t(`${label(job.worker)} · الملفات المتغيرة: ${changes.files.length}`, `${label(job.worker)} · ${changes.files.length} changed file${changes.files.length === 1 ? "" : "s"}`), changes.undone && h("strong", {}, t(" · رجعت فيها", " · Taken back"))),
        changes.uncertain && h("p", { class: "notice" }, t("المهمة دي اتقطعت قبل ما تخلص، فممكن تلاقي هنا تعديلات عملتها إنت بعدها.", "This worker was cut off, so changes you made after it may be in here too.")),
        view.plan
          ? plan()
          : [
              h("div", { class: "files", role: "group", "aria-label": t("الملفات", "Files") }, changes.files.map((file) => h("button", { class: `file ${file.path === view.path ? "active" : ""}`, "aria-pressed": String(file.path === view.path), onclick: () => show(file.path) }, h("span", { class: "ltr", dir: "ltr" }, file.path), pill(...kinds[file.kind])))),
              view.path && !view.diff && busyRow(t("بنقارن الملف", "Comparing the file")),
              view.diff && (view.diff.kind === "text" ? h("div", { class: "diff", dir: "ltr", "data-scroll": `diff-${view.path}` }, view.diff.hunks.map((hunk) => h("div", { class: "hunk" }, hunk.map(line)))) : h("p", { class: "muted" }, NOTHING_TO_SHOW()[view.diff.kind])),
              h("p", { class: "muted small" }, t("دوس على أي سطر عشان تكتب ملاحظة، والفواعلي هيعدّل على أساسها.", "Click a line to write a note, and a worker makes the change.")),
            ],
      ],
      h(
        "div",
        { class: "row between" },
        h("div", { class: "row" }, changes && !view.plan && [view.notes.length > 0 && button(t(`ابعت الملاحظات (${view.notes.length}) لـ${label(job.worker)}`, `Send ${view.notes.length} note${view.notes.length === 1 ? "" : "s"} to ${label(job.worker)}`), send, { id: "send-notes", primary: true }), button(undone() ? t("رجّع التعديل تاني…", "Bring the changes back…") : t("ارجع في التعديل ده…", "Take this task back…"), () => run("plan", async () => { view.plan = await invoke("undo_plan", { id: job.id }); }), { id: "undo" })], ui.busy && h("span", { class: "spin" })),
        h("button", { class: "btn", "data-testid": "close-modal", disabled: Boolean(ui.busy), onclick: closeModal }, t("تم", "Done"))
      ),
    ];
    return wide;
  });
  read();
}

/* ---------- Consultations ---------- */

function advisorPage() {
  const consults = ui.activity?.consults ?? [];
  const team = ui.data.state.team;
  const reasons = { user_request: t("بطلبك", "You asked"), plan: t("قبل خطة", "Before a plan"), risky_change: t("تغيير خطير", "Risky change"), disputed_review: t("مراجعة عليها خلاف", "Disputed review") };
  const outcome = (record) =>
    ({ adopted: [t("أخد بالنصيحة", "Advice adopted"), "good"], partly: [t("أخد بجزء منها", "Partly adopted"), "good"], rejected: [t("ما أخدش بيها", "Advice rejected"), ""] })[record.decision] ?? { open: [t("مستني قرار", "Waiting for decision"), "info"], closed: [t("اتقفلت", "Closed"), ""], no_decision: [t("ما اتسجّلش قرار", "No decision recorded"), "warn"] }[record.status] ?? [record.status, ""];
  const answer = { stopped: t("اتوقف", "Stopped"), timeout: t("خلص الوقت", "Timed out") };
  return [
    team &&
      h(
        "section",
        { class: "card" },
        h(
          "div",
          { class: "member" },
          h("span", { class: "circle soft" }, icon("chat")),
          h("div", { class: "grow stack" }, h("h2", {}, team.advisor ? t(`المستشار: ${label(team.advisor)}`, `Advisor: ${label(team.advisor)}`) : t("لسه مفيش مستشار", "No advisor yet")), h("p", { class: "muted" }, team.advisor ? t(`بيستشيره ${label(team.primary)}: `, `${label(team.primary)} asks it: `) + { important: t("في القرارات المهمة.", "before important decisions."), on_request: t("لما تطلب بس.", "only when you ask."), off: t("الاستشارات مقفولة دلوقتي.", "consultations are off now.") }[ui.data.state.advisors.mode] : t(`اختار مستشار من صفحة الفريق، و${label(team.primary)} هياخد رأيه.`, `Choose an advisor on the Team page, and ${label(team.primary)} will ask for its opinion.`))),
          h("div", { class: "row tools" }, h("button", { class: "btn", onclick: () => goto(team.advisor ? "rules" : "team") }, team.advisor ? t("غيّر الوقت", "Change when") : t("اختار مستشار", "Choose an advisor")))
        )
      ),
    !ui.activity && busyRow(t("بنقرا السجل", "Reading the history")),
    ui.activity && !consults.length && h("p", { class: "muted" }, t("لسه مفيش استشارات. أول ما الأساسي يسأل مستشاره، السؤال والقرار هيظهروا هنا.", "No consultations yet. When your primary asks its advisor, the question and the decision show here.")),
    consults.map((record) =>
      disclosure(
        `consult-${record.id}`,
        { class: "card fold" },
        false,
        h("summary", {}, h("span", { class: "fold-title" }, h("strong", { dir: "auto" }, record.question), h("span", { class: "muted small" }, [label(record.caller), reasons[record.reason], moment(record.created)].filter(Boolean).join(" · "))), pill(...outcome(record))),
        h(
          "div",
          { class: "stack loose" },
          record.rounds.map((round, index) =>
            h(
              "div",
              { class: "stack" },
              (index > 0 || round.prompt !== record.question) && h("div", { class: "stack" }, h("strong", { class: "small" }, label(record.caller)), h("p", { class: "words", dir: "auto" }, round.prompt)),
              h("strong", { class: "small" }, `${t("المستشار", "Advisor")}: ${isolate(record.provider)}${answer[round.status] ? ` (${answer[round.status]})` : ""}`),
              h("div", { class: "pre words", dir: "auto" }, round.advice)
            )
          ),
          record.confinement && h("p", { class: "muted small" }, confinementLabel(record.confinement)),
          record.summary && h("p", { dir: "auto" }, h("strong", {}, t("القرار: ", "Decision: ")), record.summary)
        )
      )
    ),
  ];
}

/* ---------- Use and limits ---------- */

let limitsAsked = false;

async function loadLimits() {
  limitsAsked = false;
  try {
    await invoke("plan_limits", { agent: null });
    ui.data.services = await invoke("list_services");
  } catch {
    // Without numbers the page says so.
  }
  limitsAsked = true;
  quietRender();
}

const LIMIT_PAGES = { claude: "https://claude.ai/settings/usage", kimi: "https://www.kimi.com/", gemini: "https://one.google.com/ai", zai: "https://z.ai/manage-apikey/apikey-list" };

function usage() {
  const connected = ui.data.services.filter((item) => (item.native ? item.ready : item.configured));
  if (!connected.length) return [h("section", { class: "card" }, h("p", {}, t("لسه مفيش حسابات متوصلة. أول ما توصّل واحد، استخدامه هيظهر هنا.", "No account is connected yet. Its use shows here once you connect one.")), h("div", { class: "row" }, button(t("وصّل حساب", "Connect an account"), () => goto("accounts"), { primary: true })))];
  const readable = connected.filter((item) => item.readsLimits && item.subscription);
  const silent = connected.filter((item) => !item.readsLimits && item.subscription);
  const metered = connected.filter((item) => !item.native && !item.subscription);
  const renewal = (value) => {
    const same = new Date(value).toDateString() === new Date().toDateString();
    return same ? t(`بيبدأ من جديد ${clock(value)}`, `starts over at ${clock(value)}`) : t(`بيبدأ من جديد ${day(value)}، ${clock(value)}`, `starts over ${day(value)}, ${clock(value)}`);
  };
  return [
    readable.length + silent.length > 0 &&
      card(
        t("حدود اشتراكاتك", "Your plan limits"),
        null,
        h(
          "div",
          { class: "rows" },
          readable.map((item) =>
            h(
              "div",
              { class: "stack" },
              h("strong", {}, label(item.agent)),
              item.limits?.length
                ? item.limits.map((window) => h("div", { class: "stack" }, h("div", { class: "row between" }, h("span", {}, limitName(window.minutes)), h("span", {}, t(`مستخدم ${window.used}%`, `${window.used}% used`))), bar(window.used / 100, window.used >= 90 ? "warn" : "info"), window.resets && h("p", { class: "muted small" }, renewal(window.resets))))
                : h("p", { class: "muted" }, limitsAsked ? t("المزوّد ما ردّش بالأرقام دلوقتي. هنسأله تاني بعد شوية.", "The provider did not give the numbers now. It is asked again in a while.") : t("بنسأل المزوّد…", "Asking the provider…"))
            )
          )
        ),
        readable.length > 0 && h("p", { class: "muted small" }, t("الأرقام دي من المزوّد نفسه، وبتشمل استخدامك بره التطبيق كمان. القراءة مش بتستهلك من الاشتراك.", "These numbers come from the provider and include what you use outside this app. Reading them uses nothing from your plan.")),
        silent.length > 0 && h("div", { class: `stack ${readable.length ? "topline" : ""}` }, h("p", { class: "muted" }, t("دول مش بيدّوا الأرقام للتطبيقات بطريقة رسمية. هتلاقيها في حسابك عندهم:", "These have no official way to give apps the numbers. You find them in your account there:")), h("div", { class: "row" }, silent.map((item) => (LIMIT_PAGES[item.agent] ? link(label(item.agent), LIMIT_PAGES[item.agent]) : h("span", {}, label(item.agent))))))
      ),
    metered.length > 0 &&
      card(
        t("طلبات الخدمات بالمفتاح", "Requests to services with a key"),
        t("عدد طلبات النهارده لكل خدمة، من سجل التطبيق.", "How many requests each service got today, from the app's own record."),
        h("div", { class: "rows" }, metered.map((item) => h("div", { class: "stack" }, h("div", { class: "row between" }, h("strong", {}, label(item.agent)), h("span", { dir: "ltr" }, `${number(item.usage?.requests ?? 0)} / ${number(item.dailyRequestLimit)}`)), bar((item.usage?.requests ?? 0) / item.dailyRequestLimit, "info")))),
        h("p", { class: "muted small" }, t("الحد ده من التطبيق. رصيدك نفسه تلاقيه في حسابك عند الخدمة.", "This cap is set in the app. Your balance is in your account at the service."))
      ),
    fold("record", t("سجل الشغل على الجهاز ده", "The record of work on this computer"), null, h("p", {}, t(`المهام المحفوظة: ${ui.activity?.jobs.length ?? 0} · استشارات محفوظة: ${ui.activity?.consults.length ?? 0}`, `Saved tasks: ${ui.activity?.jobs.length ?? 0} · Saved consultations: ${ui.activity?.consults.length ?? 0}`)), h("p", { class: "muted small" }, t("دي أحدث 500 مهمة و200 استشارة. أعداد شغل، مش قياس للتوكنز أو التكلفة.", "These cover the newest 500 tasks and 200 consultations. They count work, not tokens or cost."))),
  ];
}
