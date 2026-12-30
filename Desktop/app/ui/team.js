"use strict";

/* Team: who does what, the accounts they work with, and the rules. */

async function loadLink() {
  try {
    ui.link = await invoke("connection_status");
  } catch {
    ui.link = { state: "unreadable" };
  }
  render();
}

const chooseProject = () => run("project", async () => { if (await invoke("choose_project")) { await refresh(); loadHealth(); } });

/* ---------- The program that leads ---------- */

function openPrimaryChoice() {
  const team = ui.data.state.team;
  let chosen = team.primary;
  ui.issue = null;
  openModal(() => [
    h("h2", {}, t("بتشتغل من أنهي برنامج؟", "Which program do you work in?")),
    h("p", { class: "muted" }, t("ده الأساسي: بتكلمه إنت، وهو بيوزّع الشغل على الفريق.", "This is your primary. You talk to it, and it hands work to the team.")),
    primaryChoice(chosen, (value) => { chosen = value; render(); }),
    team.workers.includes(chosen) && h("p", { class: "muted small" }, t(`${label(chosen)} هيخرج من الفواعلي، لأنه هيبقى الأساسي.`, `${label(chosen)} leaves the workers, because it becomes the primary.`)),
    !lead(chosen)?.present && DOWNLOADS[chosen] && h("div", { class: "row" }, link(t(`نزّل ${label(chosen)}`, `Get ${label(chosen)}`), DOWNLOADS[chosen])),
    ui.issue && h("div", { class: "notice", role: "alert", dir: "auto" }, ui.issue),
    h(
      "div",
      { class: "row" },
      button(chosen === "other" ? t("جهّز خطوات الربط", "Prepare the steps") : t(`وصّل الفريق بـ${label(chosen)}`, `Connect team to ${label(chosen)}`), () => run("connect", async () => {
        ui.issue = null;
        ui.mode = ui.data.state.advisors.mode;
        if (!(await commitTeam(withPrimary(team, chosen)))) return;
        ui.modal = null;
        await refresh();
        loadLink();
        loadHealth();
      }), { id: "commit-primary", primary: true, disabled: chosen !== "other" && !lead(chosen)?.present && !service(chosen)?.installed }),
      h("button", { class: "btn", "data-testid": "close-modal", disabled: Boolean(ui.busy), onclick: closeModal }, t("إلغاء", "Cancel")),
      ui.busy && h("span", { class: "spin" })
    ),
  ]);
}

/** Steps for a program this app cannot set up by itself. */
function openToolGuide() {
  let guide = null;
  let copied = null;
  invoke("tool_guide").then((reply) => { guide = reply; render(); }, report);
  const looking = setInterval(loadLink, 3000);
  const step = (index, words, content) =>
    h("div", { class: "stack" }, h("div", { class: "row between top" }, h("p", { class: "grow" }, h("strong", {}, `${index}. `), words), content && h("button", { class: "btn small-btn", "aria-label": t(`انسخ الخطوة ${index}`, `Copy step ${index}`), "data-testid": `copy-${index}`, onclick: async () => { if (await copy(content)) copied = index; render(); } }, copied === index ? t("اتنسخ", "Copied") : t("انسخ", "Copy"))), content && h("div", { class: "pre ltr", dir: "ltr" }, content));
  openModal(
    () => [
      h("h2", {}, t("ضيف الفريق في أي برنامج", "Add the team to any program")),
      !guide
        ? busyRow(t("لحظات…", "Working…"))
        : [
            step(1, t("افتح إعدادات MCP في برنامجك، وضيف السطور دي. لو عندك أدوات تانية هناك، ضيف fawaly_team بس جنبهم.", "Open the MCP settings of your program and add these lines. If other tools are already there, add only fawaly_team next to them."), guide.settings),
            step(2, t("لو البرنامج بيطلب أمر واحد بدل الإعدادات، استخدم ده.", "If the program asks for one command instead, use this."), guide.command),
            step(3, t("حط التعليمات دي في ملف القواعد بتاع البرنامج (زي AGENTS.md أو Rules)، عشان يوزّع الشغل من نفسه.", "Put these instructions in the program's rules file, such as AGENTS.md or Rules, so that it hands work out by itself."), guide.instructions),
            step(4, t("ابدأ محادثة جديدة هناك واطلب أي شغل. أول ما البرنامج يفتح الربط هنقولك هنا.", "Start a new conversation there and ask for something. As soon as the program opens the connection, you see it here.")),
            ui.link?.seen ? h("p", { class: "good-text" }, t(`آخر برنامج فتح الربط: ${isolate(ui.link.seen.name)}، ${moment(ui.link.seen.at)}`, `Last opened by ${ui.link.seen.name}, ${moment(ui.link.seen.at)}`)) : h("p", { class: "muted" }, t("لسه مفيش برنامج فتح الربط.", "No program has opened the connection yet.")),
            h("p", { class: "muted small" }, honesty("other")),
          ],
      h("div", { class: "row end" }, h("button", { class: "btn primary", "data-testid": "close-modal", onclick: closeModal }, t("تمام", "Done"))),
    ],
    () => { clearInterval(looking); loadHealth(); }
  );
}

/* ---------- One member's row ---------- */

/** Reads each member's models once, for the picker next to its name. */
function loadModels() {
  const team = ui.data.state.team;
  if (!team) return;
  for (const agent of new Set([...team.workers, team.advisor, team.designer].filter(Boolean))) {
    if (ui.models[agent] || !service(agent)?.ready || (!service(agent).native && !service(agent).subscription && !service(agent).local)) continue;
    ui.models[agent] = [];
    invoke("list_models", { agent, key: null, endpoint: null }).then((models) => { ui.models[agent] = models; quietRender(); }, () => {});
  }
}

function modelPicker(agent) {
  const item = service(agent);
  const chosen = ui.data.state.workerModels?.[agent] ?? "";
  const known = [...new Set([...(ui.models[agent] ?? []), ...(item.subscription ? item.planModels ?? [] : [])])].filter((model) => model !== item.savedModel).slice(0, 60);
  if (chosen && !known.includes(chosen)) known.unshift(chosen);
  const save = (model) => run(`model-${agent}`, async () => { await invoke("set_worker_model", { agent, model: model || null }); await refresh(); });
  return choice(
    [["", item.savedModel || t("الموديل الافتراضي", "Default model")], ...known.map((model) => [model, model]), ["\n", t("اكتب اسم موديل…", "Enter a model name…")]],
    chosen,
    (value) => (value === "\n" ? openModelName(agent, save) : save(value)),
    { class: "short", "aria-label": t(`موديل ${label(agent)}`, `${label(agent)} model`), "data-testid": `pick-model-${agent}` }
  );
}

function openModelName(agent, save) {
  let name = ui.data.state.workerModels?.[agent] ?? "";
  openModal(() => [
    h("h2", {}, t(`موديل ${label(agent)}`, `${label(agent)} model`)),
    h("label", { class: "field" }, t("اسم الموديل", "Model name"), h("input", { type: "text", dir: "ltr", value: name, "data-testid": "model-name", oninput: (event) => { name = event.target.value; } })),
    h("p", { class: "muted small" }, t("اكتب الاسم زي ما الخدمة كاتباه. لو باقتك مش فيها الموديل ده، المهمة هترجع برسالة من الخدمة.", "Enter the name as the service writes it. If your plan does not include this model, a task comes back with the service's message.")),
    h("div", { class: "row" }, h("button", { class: "btn primary", "data-testid": "save-model-name", onclick: () => { closeModal(); save(name.trim()); } }, t("احفظ", "Save")), h("button", { class: "btn", onclick: closeModal }, t("إلغاء", "Cancel"))),
  ]);
  render();
}

const planPill = (item) => (item.local ? h("span", { class: "muted small" }, t("على الجهاز ده", "On this computer")) : item.subscription ? h("span", { class: "good-text small" }, `✓ ${t("اشتراك", "Subscription")}`) : h("span", { class: "warn-text small" }, t("بالدفع حسب الاستخدام", "Pay per use")));

function memberDetails(one) {
  const item = service(one.agent);
  return h(
    "div",
    { class: "grow stack" },
    h("div", { class: "row" }, h("strong", {}, label(one.agent)), pill(one.state, one.tone)),
    (item.native || item.configured) && h("div", { class: "row" }, planPill(item), modelPicker(one.agent)),
    one.text ? h("p", { class: "muted small", dir: one.job ? "auto" : undefined }, one.text) : one.issue && h("p", { class: "muted small" }, issueText(one.issue)),
    one.issue && ["sign_in_needed", "key_needed", "key_unreadable"].includes(one.issue.problem) && h("div", { class: "row" }, h("button", { class: "btn small-btn", onclick: () => openAccount(one.agent) }, t("اربطه…", "Connect it…")))
  );
}

function workerRow(one, index, count) {
  const name = label(one.agent);
  const move = (earlier) => change("move", "move_worker", { agent: one.agent, earlier });
  return h(
    "div",
    { class: "member", "data-testid": `member-${one.agent}` },
    h("span", { class: `place ${index ? "" : "first"}` }, index + 1),
    memberDetails(one),
    h(
      "div",
      { class: "row tools" },
      h("button", { class: "btn icon-btn", disabled: Boolean(ui.busy) || index === 0, "aria-label": t(`قدّم ${name}`, `Move ${name} earlier`), "data-testid": `up-${one.agent}`, onclick: () => move(true) }, icon("up")),
      h("button", { class: "btn icon-btn", disabled: Boolean(ui.busy) || index === count - 1, "aria-label": t(`أخّر ${name}`, `Move ${name} later`), "data-testid": `down-${one.agent}`, onclick: () => move(false) }, icon("down")),
      menu(t(`خيارات ${name}`, `Options for ${name}`), `menu-${one.agent}`, [
        { text: t("إعدادات الربط…", "Connection settings…"), action: () => openAccount(one.agent) },
        service(one.agent).ready && { text: t("جرّب الاتصال", "Test the connection"), action: () => testAccount(one.agent) },
        { text: t("شيله من الدور ده", "Remove from this role"), danger: true, id: `remove-${one.agent}`, action: () => change("role", "set_role", { agent: one.agent, role: "worker", on: false }) },
      ])
    )
  );
}

/** Whom a role can go to: the ready ones first. */
function candidates(role) {
  const team = ui.data.state.team;
  const taken = role === "worker" ? [team.primary, team.advisor, ...team.workers] : [team.primary, team[role]];
  return selectableAgents().filter((agent) => !taken.includes(agent));
}

function assign(agent, role) {
  return run("role", async () => {
    await invoke("set_role", { agent, role, on: true });
    await refresh();
    loadHealth();
  }).then(() => { if (!service(agent).ready) openAccount(agent); });
}

function roleItems(role) {
  const all = candidates(role);
  const item = (agent) => ({ text: `${label(agent)}`, id: `add-${role}-${agent}`, action: () => assign(agent, role) });
  const ready = all.filter((agent) => service(agent).ready);
  const rest = all.filter((agent) => !service(agent).ready);
  return [ready.length > 0 && { heading: t("متوصلين وجاهزين", "Connected and ready") }, ...ready.map(item), rest.length > 0 && { heading: t("محتاجين ربط الأول", "Need connecting first") }, ...rest.map(item), { text: t("خدمة تانية…", "Another service…"), action: () => goto("accounts") }];
}

const addMenu = (text, role, primary) => h("details", { class: "menu" }, h("summary", { class: `btn ${primary ? "primary" : ""}`, "data-testid": `add-${role}` }, text, icon("down")), menuList(roleItems(role)));

function advisorRow(role, symbol, title, note) {
  const agent = ui.data.state.team[role];
  return h(
    "div",
    { class: "member" },
    h("span", { class: "circle soft" }, icon(symbol)),
    h("div", { class: "grow stack" }, h("div", {}, h("strong", {}, title), h("p", { class: "muted small" }, note)), agent && memberDetails(member(agent, null))),
    h(
      "div",
      { class: "row tools" },
      agent
        ? menu(t(`خيارات ${title}`, `Options: ${title}`), `menu-${role}`, [{ text: t("إعدادات الربط…", "Connection settings…"), action: () => openAccount(agent) }, { text: t("شيله من الدور ده", "Remove from this role"), danger: true, id: `remove-${role}`, action: () => change("role", "set_role", { agent, role, on: false }) }, { heading: t("حط حد مكانه", "Put another in its place") }, ...roleItems(role).filter((item) => item && !item.heading)])
        : addMenu(t("اختار", "Choose"), role)
    )
  );
}

function teamPage() {
  const team = ui.data.state.team;
  if (!team) return [noTeam()];
  loadModels();
  const workers = team.workers.map((agent, index) => member(agent, index + 1));
  const state = ui.link?.state;
  const folders = ui.data.workspaces.filter((path) => path !== ui.data.firstTaskFolder);
  return [
    h(
      "section",
      { class: "card" },
      h(
        "div",
        { class: "member" },
        h("span", { class: "circle warm" }, icon("crown")),
        h("div", { class: "grow stack" }, h("div", { class: "row" }, h("h2", {}, t(`الأساسي: ${label(team.primary)}`, `Primary: ${label(team.primary)}`)), state && pill(state === "connected" ? t("متوصل", "Connected") : t("مش متوصل", "Not connected"), state === "connected" ? "good" : "bad")), h("p", { class: "muted" }, t("بتكلمه إنت، وهو بيوزّع الشغل ويراجعه.", "You talk to it. It hands out the work and reviews it.")), h("p", { class: "muted small" }, honesty(team.primary))),
        h(
          "div",
          { class: "row tools" },
          button(t("غيّره", "Change"), openPrimaryChoice, { id: "change-primary" }),
          team.primary === "other" ? button(t("خطوات الربط", "Show the steps"), openToolGuide, { id: "guide", primary: true }) : state && state !== "connected" && button(t("وصّل الفريق", "Connect team"), () => run("connect", async () => { await invoke("connect_team"); loadLink(); loadHealth(); toast(t("الفريق اتوصّل. افتح محادثة جديدة في أجنتك.", "Team connected. Start a new chat in your agent.")); }), { id: "reconnect", primary: true }),
          state === "connected" &&
            menu(t("خيارات الربط", "Connection options"), "menu-primary", [
              { text: t("أعد الربط", "Connect again"), action: () => run("connect", async () => { await invoke("connect_team"); loadLink(); toast(t("الفريق اتوصّل. افتح محادثة جديدة في أجنتك.", "Team connected. Start a new chat in your agent.")); }) },
              { text: t("افصل الفريق", "Disconnect team"), danger: true, id: "disconnect", action: () => run("disconnect", async () => { await invoke("disconnect_team"); loadLink(); loadHealth(); }) },
            ])
        )
      )
    ),
    h(
      "section",
      { class: "card" },
      h("div", { class: "row between top" }, h("div", { class: "grow" }, h("h2", {}, t("الفواعليه", "Workers")), h("p", { class: "muted small" }, t("الشغل بيبدأ برقم 1، ولو وقف أو خلص حده اللي بعده بيستلم.", "Work starts with number 1. If it stops or runs out, the next one takes over."))), addMenu(t("ضيف فواعلي", "Add a worker"), "worker", !workers.length)),
      workers.length ? h("div", { class: "rows lined" }, workers.map((one, index) => workerRow(one, index, workers.length))) : h("p", { class: "notice", "data-testid": "no-workers" }, t("لسه مفيش فواعليه، فمفيش شغل هيتوزّع. ضيف واحد على الأقل.", "No workers yet, so no work is handed over. Add at least one."))
    ),
    card(
      t("المستشارين", "Advisors"),
      t("مش لازم تعيّنهم، بس بيحسّنوا النتيجة.", "Optional, and they make the result better."),
      h("div", { class: "rows lined" }, advisorRow("designer", "brush", t("مستشار التصميم", "Design advisor"), t("بياخد كل شغل الشاشات وتجربة الاستخدام.", "Takes all screen and usability work.")), advisorRow("advisor", "chat", t("المستشار", "Advisor"), t("رأي تاني قبل القرارات المهمة.", "A second opinion before important decisions.")))
    ),
    h(
      "section",
      { class: "card" },
      h(
        "div",
        { class: "member" },
        h("span", { class: "circle soft" }, icon("folder")),
        h("div", { class: "grow stack" }, h("h2", {}, t("فولدر المشروع", "Project folder")), h("p", { class: "muted small" }, t("الفواعليه بيشتغلوا جوّه الفولدر اللي تسمح بيه بس، وبيقدروا يقرأوا ويعدّلوا ملفاته.", "Workers only work inside the folder you allow, and can read and edit its files."))),
        h("div", { class: "row tools" }, button(folders.length ? t("ضيف فولدر…", "Add a folder…") : t("اختار الفولدر…", "Choose folder…"), chooseProject, { id: "choose-project", primary: !folders.length }))
      ),
      folders.length > 0 && h("div", { class: "rows lined" }, folders.map((path) => h("div", { class: "row between" }, code(path), h("div", { class: "row" }, h("button", { class: "btn small-btn", onclick: () => invoke("open_folder", { path }).catch(report) }, t("افتحه", "Open")), button(t("امنع الفواعليه", "Remove access"), () => run("revoke", async () => { await invoke("revoke_project", { path }); await refresh(); loadHealth(); }), { danger: true, small: true })))))
    ),
  ];
}

/* ---------- Accounts ---------- */

function accounts() {
  const connected = ui.data.services.filter((item) => (item.native ? item.ready : item.configured));
  const natives = ui.data.services.filter((item) => item.native && !item.ready);
  const others = ui.data.services.filter((item) => !item.native && !item.configured);
  const checking = ui.busy === "verify";
  const row = (item) =>
    h(
      "div",
      { class: "member", "data-testid": `account-${item.agent}` },
      h("div", { class: "grow stack" }, h("div", { class: "row" }, h("strong", {}, label(item.agent)), ui.phases[item.agent] ? pill(phaseText(item.agent), "info") : !item.enabled ? pill(t("متوقف مؤقتًا", "Paused"), "warn") : item.ready ? pill(t("متوصل", "Connected"), "good") : pill(t("محتاج مفتاح", "Needs a key"), "bad")), h("div", { class: "row" }, h("span", { class: "muted small" }, item.native ? accountKind(item.agent) : billingWords(item)), (item.native || item.configured) && modelPicker(item.agent))),
      h(
        "div",
        { class: "row tools" },
        item.native ? signOutButton(item.agent) : button(t("إدارة الربط…", "Manage connection…"), () => openAccount(item.agent), { id: `manage-${item.agent}` }),
        menu(t(`خيارات ${label(item.agent)}`, `Options for ${label(item.agent)}`), `options-${item.agent}`, [
          { text: t("جرّب الاتصال", "Test the connection"), action: () => testAccount(item.agent) },
          !item.native && { text: item.enabled ? t("وقّفه مؤقتًا", "Pause it") : t("شغّله", "Turn it on"), action: () => change("enable", "set_assistant_enabled", { agent: item.agent, enabled: !item.enabled }) },
          ...accountLinks(item.agent).map(([text, url]) => ({ text, action: () => openLink(url) })),
          !item.native && { text: t("إزالة الربط والمفتاح", "Remove connection & key"), danger: true, id: `forget-${item.agent}`, action: () => confirmFirst(t(`تشيل ربط ${label(item.agent)}؟`, `Remove the ${label(item.agent)} connection?`), t("هنمسح إعداداته ومفتاحه من الجهاز ده.", "Its settings and key are removed from this computer."), t("شيله", "Remove"), () => run("remove", async () => { await invoke("remove_assistant", { agent: item.agent }); delete ui.apiForm[item.agent]; delete ui.models[item.agent]; await refresh(); loadHealth(); })) },
        ])
      )
    );
  loadModels();
  return [
    h(
      "section",
      { class: "card" },
      h("div", { class: "row between" }, h("h2", {}, t("حساباتك", "Your accounts")), h("div", { class: "row" }, checking && h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel")), checking ? busyRow(t("بنتحقق من الربط", "Checking connections")) : button(t("تحقق من الربط", "Check connections"), () => run("verify", async () => { await prepareServices(ui.data.services.filter((item) => item.native && item.ready).map((item) => item.agent)); loadHealth(); }), { id: "check-connections" }))),
      connected.length ? h("div", { class: "rows lined" }, connected.map(row)) : h("p", { class: "muted" }, t("لسه مفيش حساب متوصل. ابدأ بواحد من اللي تحت.", "No account is connected yet. Start with one below.")),
      h("p", { class: "muted small" }, t("الموديل هنا لشغل الفواعلي. موديل الأساسي بتختاره من برنامجه.", "The model here is for work done by the team. Choose your primary's model in its own app."))
    ),
    natives.length > 0 && card(t("وصّل اشتراك عندك", "Connect a subscription you have"), t("تسجيل الدخول بيتم في صفحة الخدمة الرسمية.", "You sign in on the service's official page."), h("div", { class: "rows lined" }, natives.map((item) => h("div", { class: "stack" }, h("div", { class: "row between" }, h("span", {}, h("strong", {}, label(item.agent)), h("span", { class: "muted small" }, ` ${accountKind(item.agent)}`)), ui.phases[item.agent] && pill(phaseText(item.agent), ui.phases[item.agent] === "failed" ? "bad" : "info")), ui.reasons[item.agent] && h("p", { class: "muted small", dir: "auto" }, ui.reasons[item.agent]), signInControls(item.agent, false), linkRow(item.agent))))),
    others.length > 0 && fold("other-services", t("ضيف خدمة تانية", "Add another service"), t("بمفتاح من الخدمة، أو موديل شغّال على الجهاز ده.", "With a key from the service, or a model running on this computer."), h("div", { class: "rows" }, others.map((item) => h("div", { class: "row between" }, h("span", {}, h("strong", {}, label(item.agent)), h("span", { class: "muted small" }, ` ${accountKind(item.agent)}`)), h("button", { class: "btn", "data-testid": `setup-${item.agent}`, onclick: () => openAccount(item.agent) }, t("إضافة…", "Add…")))))),
    h("p", { class: "muted small" }, t("المفاتيح محفوظة في مخزن أسرار النظام على الجهاز ده. مفيش تحويل مدفوع تلقائي لو خدمة وقفت.", "Keys are kept in this computer's own key store. A failure never starts a paid service by itself.")),
  ];
}

/* ---------- Rules ---------- */

const saveRules = (rules) => change("rules", "save_rules", { rules });

function rules() {
  const state = ui.data.state;
  const team = state.team;
  if (!team) return [noTeam()];
  const policy = state.delegationPolicy ?? { timeoutSeconds: 900, orders: {}, oneAtATime: false };
  const advisors = state.advisors;
  const kind = ui.rulesKind;
  const own = policy.orders?.[kind]?.length > 0;
  const order = own ? policy.orders[kind].filter((agent) => team.workers.includes(agent)) : [...team.workers];
  const minutes = Math.max(1, Math.round(policy.timeoutSeconds / 60));
  const times = [...new Set([5, 10, 15, 20, 30, 45, 60, minutes])].sort((a, b) => a - b);
  const swap = (index) => { const next = [...order]; [next[index - 1], next[index]] = [next[index], next[index - 1]]; saveRules({ order: [kind, next] }); };
  const allowPaid = (on) => (on ? confirmFirst(t("تسمح بمهام بفلوس؟", "Allow tasks that cost money?"), t("المهام اللي هتروح لمساعد بيتحاسب بالاستخدام هتتخصم من رصيدك، ومش هنسألك قبل كل مهمة.", "Tasks given to a worker billed per use are charged to your balance, and you are not asked before each one."), t("اسمح بالدفع حسب الاستخدام", "Allow pay per use"), () => saveRules({ allowPaidWorkers: true })) : saveRules({ allowPaidWorkers: false }));
  return [
    card(
      t("توزيع الشغل", "Handing out work"),
      null,
      h(
        "div",
        { class: "rows lined" },
        lead(team.primary)?.enforced && toggle(t(`${label(team.primary)} يوزّع الشغل الأول`, `${label(team.primary)} hands work over first`), t("مش هيعدّل ملفات مشروعك بنفسه غير لما يوزّع الشغل أو توافق إنت. التعديلات الصغيرة بتعدّي.", "It does not edit your project itself until it has handed work over or you agree. Small edits go through."), !state.allowDirectEdits, (on) => saveRules({ allowDirectEdits: !on }), "enforce-delegation"),
        toggle(t("الاشتراكات بس، من غير تكلفة زيادة", "Subscriptions only, at no extra cost"), ui.data.paidWorkersAllowed ? t("المساعدين اللي بيتحاسبوا بالاستخدام ممكن ياخدوا مهام، وكل مهمة هتتخصم من رصيدك.", "Workers billed per use can take tasks, and each one is charged to your balance.") : t("أي مساعد بيتحاسب بالاستخدام مش هياخد مهام.", "A worker billed per use gets no tasks."), !ui.data.paidWorkersAllowed, (on) => { render(); allowPaid(!on); }, "subscriptions-only"),
        toggle(t("أكتر من فواعلي في نفس الوقت", "Several workers at the same time"), t("الشغل اللي يتقسم بيتوزّع على كل المتاحين مع بعض، فبيخلص أسرع.", "Work that divides well goes to everyone available together, so it ends sooner."), !policy.oneAtATime, (on) => saveRules({ oneAtATime: !on }), "several-workers"),
        h("label", { class: "row between" }, h("span", { class: "check-words grow" }, h("span", {}, t("أقصى وقت للمهمة", "Longest time for a task")), h("span", { class: "muted small" }, t("لو المهمة عدّته، بتتوقف واللي بعده بيستلم.", "A task that passes it is stopped, and the next worker takes over."))), choice(times.map((value) => [String(value), t(`${value} دقيقة`, `${value} min`)]), String(minutes), (value) => saveRules({ timeoutSeconds: Number(value) * 60 }), { class: "short", "data-testid": "timeout" }))
      )
    ),
    card(
      t("إمتى الأساسي يستشير؟", "When does your primary ask for advice?"),
      null,
      team.advisor
        ? [
            segmented([["important", t("في القرارات المهمة", "Important decisions")], ["on_request", t("لما أطلب بس", "Only when I ask")], ["off", t("ما يستشيرش", "Never")]], advisors.mode, (mode) => saveRules({ mode }), ui.busy),
            h("p", { class: "muted small" }, { important: t("قبل ما يعتمد خطة أو قرار مؤثر.", "Before it commits to a plan or a decision that matters."), on_request: t("بيستشير بس لما تطلب منه رأي تاني.", "It asks only when you want a second opinion."), off: t("بيكمّل من غير ما يرجع للمستشار.", "It goes on without asking the advisor.") }[advisors.mode]),
            advisors.mode !== "off" && h("div", { class: "row" }, h("label", { class: "row" }, t("أقصى عدد جولات نقاش", "Discussion rounds at most"), choice([1, 2, 3, 4, 5].map((value) => [String(value), String(value)]), String(advisors.maxRounds), (value) => saveRules({ maxRounds: Number(value) }), { class: "short" })), h("label", { class: "row" }, t("أقصى وقت للرد", "Longest wait for an answer"), choice(Array.from({ length: 10 }, (_, index) => [String(index + 1), t(`${index + 1} دقيقة`, `${index + 1} min`)]), String(advisors.timeoutMinutes), (value) => saveRules({ timeoutMinutes: Number(value) }), { class: "short" }))),
          ]
        : h("div", { class: "row between" }, h("p", { class: "muted" }, t("لسه مفيش مستشار في فريقك.", "Your team has no advisor yet.")), h("button", { class: "btn", onclick: () => goto("team") }, t("اختار مستشار", "Choose an advisor")))
    ),
    team.workers.length > 1 &&
      fold(
        "orders",
        t("ترتيب مختلف لنوع شغل معيّن", "A different order for one kind of work"),
        t("من غيره، كل الشغل بيمشي بترتيب الفريق.", "Without one, all work follows the team's order."),
        segmented(Object.entries(KINDS()).filter(([value]) => value !== "design"), kind, (value) => { ui.rulesKind = value; render(); }),
        h("p", { class: "muted small" }, own ? t("الترتيب ده لنوع الشغل ده بس.", "This order is for this kind of work only.") : t("ماشي بترتيب الفريق.", "Follows the team's order.")),
        rows(order.map((agent, index) => h("div", { class: "row between" }, h("span", { class: "row" }, h("span", { class: `place ${index ? "" : "first"}` }, index + 1), label(agent)), h("button", { class: "btn icon-btn", disabled: Boolean(ui.busy) || index === 0, "aria-label": t(`قدّم ${label(agent)}`, `Move ${label(agent)} earlier`), onclick: () => swap(index) }, icon("up"))))),
        own && h("div", { class: "row" }, button(t("ارجع لترتيب الفريق", "Go back to the team's order"), () => saveRules({ order: [kind, []] })))
      ),
    boundaryCard(),
  ];
}

/** Only where the system itself cannot keep a worker inside the project. */
function boundaryCard() {
  const state = ui.data.state;
  if (ui.data.platform.os === "windows")
    return fold("boundary", t("شغل Kimi على ويندوز", "Kimi on Windows"), null, toggle(t("اسمح لـKimi يعدّل المشروع", "Let Kimi edit projects"), t("ويندوز مفيهوش طريقة نتأكد بيها إن Kimi هيفضل جوّه فولدر المشروع. من غير الموافقة دي بياخد المهام النصية بس.", "Windows gives the app no way to be sure Kimi stays inside the project folder. Without this, it gets text-only work."), state.allowUnconfinedWindowsKimi, (on) => saveRules({ allowUnconfinedWindowsKimi: on }), "windows-kimi"));
  return fold("boundary", t("لو النظام مش بيحصر الفواعلي", "If the system cannot confine workers"), null, toggle(t("اسمح للفواعلي بالتعديل من غير Landlock", "Let workers edit projects without Landlock"), t("Landlock هو اللي بيخلّي الفواعلي جوّه فولدر المشروع. في الأنظمة القديمة اللي مش فيها، المهام بتتوقف إلا لو سمحت من هنا.", "Landlock keeps workers inside the project folder. On older systems without it, their tasks stop unless you allow them here."), state.allowUnconfinedLinuxWorkers, (on) => saveRules({ allowUnconfinedLinuxWorkers: on }), "linux-unconfined"));
}
