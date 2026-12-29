"use strict";

/* Connecting accounts, and the first setup of a team. */

/* ---------- Official links ---------- */

const DOWNLOADS = {
  codex: "https://openai.com/codex/",
  claude: "https://claude.com/download",
  gemini: "https://antigravity.google/product/antigravity-cli",
  cursor: "https://cursor.com/download",
  copilot: "https://code.visualstudio.com/download",
  devin: "https://devin.ai/",
  zed: "https://zed.dev/download",
};

function accountLinks(agent) {
  return (
    {
      codex: [[t("حساب ChatGPT والاشتراك", "ChatGPT account & subscription"), "https://chatgpt.com/"]],
      claude: [[t("حساب Claude والاشتراك", "Claude account & subscription"), "https://claude.ai/"]],
      kimi: [[t("حساب Kimi والاشتراك", "Kimi account & subscription"), ui.region === "global" ? "https://www.kimi.ai/" : "https://www.kimi.com/"]],
      gemini: [[t("اشتراك Google AI", "Google AI subscription"), "https://one.google.com/ai"], [t("عن أداة Gemini الرسمية", "About Google's Gemini tool"), "https://antigravity.google/product/antigravity-cli"]],
      geminiAPI: [[t("مفاتيح Gemini API", "Gemini API keys"), "https://aistudio.google.com/apikey"], [t("الأسعار", "Pricing"), "https://ai.google.dev/gemini-api/docs/pricing"]],
      zai: [[t("المفاتيح وحساب GLM", "GLM account & keys"), "https://z.ai/manage-apikey/apikey-list"], [t("دليل الاشتراك", "Subscription guide"), "https://docs.z.ai/devpack/tool/claude"]],
      minimax: [[t("مفتاح اشتراك MiniMax", "MiniMax subscription key"), "https://platform.minimax.io/console/plan"], [t("دليل الربط", "Connection guide"), "https://platform.minimax.io/docs/m-plan/quickstart"]],
      deepseek: [[t("تسجيل الدخول ومفاتيح DeepSeek", "DeepSeek sign-in & keys"), "https://platform.deepseek.com/api_keys"]],
      openrouter: [[t("مفاتيح وحساب OpenRouter", "OpenRouter account & keys"), "https://openrouter.ai/settings/keys"], [t("الموديلات والأسعار", "Models & pricing"), "https://openrouter.ai/models"]],
      ollama: [[t("تنزيل وتجهيز Ollama", "Set up Ollama"), "https://ollama.com/download"]],
      lmstudio: [[t("تنزيل وتجهيز LM Studio", "Set up LM Studio"), "https://lmstudio.ai/download"]],
    }[agent] || []
  );
}

const linkRow = (agent) => accountLinks(agent).length > 0 && h("div", { class: "row" }, accountLinks(agent).map(([text, url]) => link(text, url)));

const accountKind = (agent) =>
  ({
    codex: t("اشتراك ChatGPT", "ChatGPT subscription"),
    claude: t("اشتراك Claude", "Claude subscription"),
    kimi: t("اشتراك Kimi", "Kimi subscription"),
    gemini: t("اشتراك Google", "Google subscription"),
  })[agent] ?? (service(agent).local ? t("على الجهاز ده", "On this computer") : service(agent).planAvailable ? t("بمفتاح اشتراكك", "With your subscription key") : t("بمفتاح", "With a key"));

const billingWords = (item) =>
  item.local ? t("على الجهاز ده", "On this computer") : item.subscription ? t("على اشتراكك", "On your subscription") : t("بالدفع حسب الاستخدام", "Pay per use");

/* ---------- Status of one account ---------- */

function phaseText(agent) {
  const phase = ui.phases[agent];
  const item = service(agent);
  if (phase === "preparing") return t("جاري التجهيز…", "Preparing…");
  if (phase === "signing") return t("كمّل تسجيل الدخول في المتصفح", "Complete sign-in in your browser");
  if (phase === "verifying") return t("بنتحقق من الربط…", "Checking connection…");
  if (phase === "failed") return t("محتاج محاولة تانية", "Please retry");
  if (!item.enabled) return t("متوقف مؤقتًا", "Paused");
  if (item.ready) return item.native ? t("متوصل", "Connected") : t("إعداد الخدمة محفوظ ومفعّل", "Service configured and enabled");
  if (item.native) return item.installed ? t("جاهزة لتسجيل الدخول", "Ready for sign-in") : t("جاهزة للتجهيز", "Ready to prepare");
  return item.configured ? t("محتاج مفتاح", "Needs a key") : t("لسه ما اتظبطش", "Not set up yet");
}

function statusLine(agent) {
  const phase = ui.phases[agent];
  const active = ["preparing", "signing", "verifying"].includes(phase);
  return h(
    "div",
    { class: "row between" },
    h("div", { class: "row" }, active && h("span", { class: "spin", "aria-hidden": "true" }), h("strong", {}, label(agent))),
    pill(phaseText(agent), phase === "failed" ? "bad" : active ? "info" : service(agent).ready ? "good" : ""),
    ui.reasons[agent] && !service(agent).ready && h("p", { class: "muted small wide", dir: "auto" }, ui.reasons[agent])
  );
}

/* ---------- Accounts that sign in ---------- */

// One service that cannot be prepared must not keep the others, or the team, waiting.
async function prepareServices(agents) {
  for (const agent of agents) {
    ui.phases[agent] = service(agent).installed ? "verifying" : "preparing";
    delete ui.reasons[agent];
    render();
    try {
      const reply = await invoke("prepare_service", { agent });
      delete ui.phases[agent];
      if (reply.message) ui.reasons[agent] = problem(reply.message);
    } catch (error) {
      ui.phases[agent] = "failed";
      ui.reasons[agent] = problem(error);
    }
    await refresh();
    render();
  }
}

/** Installs the official tool if it is missing, then opens the sign-in page. */
async function connectNative(agent) {
  if (!service(agent).installed) await prepareServices([agent]);
  if (service(agent).ready || !service(agent).installed) {
    if (!service(agent).installed) toast(ui.reasons[agent] ?? phaseText(agent));
    return;
  }
  ui.phases[agent] = "signing";
  render();
  try {
    await invoke("sign_in", { agent, region: ui.region });
    delete ui.phases[agent];
    delete ui.reasons[agent];
    toast(t(`${label(agent)} اتربط.`, `${label(agent)} connected.`));
  } catch (error) {
    ui.phases[agent] = "failed";
    ui.reasons[agent] = problem(error);
    report(error);
  }
  await refresh();
  loadHealth();
}

/** The sign-in itself: the Kimi account first, then one button, then the browser. */
function signInControls(agent, primary = true) {
  const item = service(agent);
  const waiting = ui.busy === `in-${agent}`;
  return [
    agent === "kimi" && h("label", { class: "row" }, t("حساب Kimi", "Kimi account"), choice([["global", t("دولي (kimi.ai)", "Global (kimi.ai)")], ["mainland-cn", "kimi.com"]], ui.region, (value) => { ui.region = value; render(); }, { class: "short" })),
    h(
      "div",
      { class: "row" },
      button(item.installed ? t(`اربط ${label(agent)}`, `Connect ${label(agent)}`) : t(`سطّب ${label(agent)} واربطه`, `Install and connect ${label(agent)}`), () => run(`in-${agent}`, () => connectNative(agent)), { id: `connect-${agent}`, primary }),
      waiting && h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel")),
      waiting && ui.browserUrl && h("button", { class: "btn", onclick: () => openLink(ui.browserUrl) }, t("افتح صفحة تسجيل الدخول", "Open sign-in page"))
    ),
  ];
}

function signOutButton(agent) {
  return button(t("تسجيل خروج", "Sign out"), () => run(`out-${agent}`, async () => { await invoke("sign_out", { agent }); await refresh(); loadHealth(); }), { id: `sign-out-${agent}` });
}

function nativeControls(agent) {
  return h(
    "div",
    { class: "stack" },
    statusLine(agent),
    linkRow(agent),
    agent === "gemini" && h("p", { class: "muted small" }, t("بيشتغل من أداة جوجل الرسمية Antigravity على اشتراكك، وبيستخدم دخولها نفسه. فالخروج من هنا بيخرّجك منها كمان.", "Runs in Google's official Antigravity tool on your subscription, and uses that tool's own sign-in. Signing out here signs you out there too.")),
    service(agent).ready ? h("div", { class: "row" }, signOutButton(agent)) : signInControls(agent)
  );
}

/* ---------- Accounts with a key, and local models ---------- */

const PLAN_NOTES = () => ({
  zai: t("الشغل بيتحسب على GLM Coding Plan، وبيتنفّذ من خلال Claude Code لأنه من الأدوات اللي الاشتراك بيدعمها. لو مش موجود هننزّله.", "Work counts against your GLM Coding Plan and runs through Claude Code, a tool the plan supports. The app installs it if it is missing."),
  minimax: t("الشغل بيتحسب على اشتراك MiniMax، وبيتنفّذ من خلال Claude Code. استخدم مفتاح الاشتراك، مش مفتاح API العادي.", "Work counts against your MiniMax plan and runs through Claude Code. Use the plan key, not a pay-as-you-go API key."),
});

function apiForm(agent) {
  const item = service(agent);
  const form = (ui.apiForm[agent] ||= { model: item.savedModel || item.model || "", key: "", endpoint: item.endpoint || "", limit: item.dailyRequestLimit, rounds: item.maxRounds, reply: item.replyLimit, enabled: item.enabled, query: "", oauth: false });
  const models = ui.models[agent] || [];
  const custom = ["anthropicAPI", "openAIAPI"].includes(agent) || item.local;
  const query = form.query.toLowerCase();
  const shown = models.filter((model) => model.toLowerCase().includes(query)).slice(0, 80);
  // A new GLM or MiniMax connection starts on the user's plan. A saved one keeps its choice.
  if (item.planAvailable && form.plan === undefined) {
    form.plan = item.configured ? item.subscription : true;
    if (!item.configured) form.model = item.planModel;
  }
  const switched = item.configured && form.plan && !item.subscription;
  const save = async () => {
    if (switched && !form.key) throw "Enter this service's key first.";
    await invoke("save_assistant", {
      input: { agent, model: form.model, endpoint: custom ? form.endpoint : null, key: form.key || null, usePendingOpenrouter: form.oauth, dailyRequestLimit: form.limit, maxRounds: form.rounds, maxOutputTokens: form.reply === item.replyLimit ? null : form.reply, enabled: form.enabled, subscription: item.planAvailable ? form.plan : null },
    });
    // A plan runs on Claude Code, so the app fetches it when this computer has none.
    if (form.plan) await invoke("prepare_service", { agent });
  };
  const saved = async () => {
    delete ui.reasons[agent];
    delete ui.apiForm[agent];
    await refresh();
    loadHealth();
  };
  const field = (text, input, note) => h("label", { class: "field" }, text, input, note && h("span", { class: "muted small" }, note));
  const numeric = (name, min, max, id) => h("input", { type: "number", min, max, value: form[name], "data-testid": id, oninput: (event) => { form[name] = Number(event.target.value); } });
  return h(
    "div",
    { class: "stack" },
    statusLine(agent),
    item.planAvailable &&
      segmented([["plan", t("اشتراكي", "My subscription")], ["metered", t("الدفع حسب الاستخدام", "Pay per use")]], form.plan ? "plan" : "metered", (value) => {
        form.plan = value === "plan";
        form.model = form.plan === item.subscription && item.configured ? item.savedModel : form.plan ? item.planModel : item.meteredModel;
        delete ui.models[agent];
        render();
      }, ui.busy),
    h("p", { class: "muted small" }, form.plan ? PLAN_NOTES()[agent] : item.local ? t("بيشتغل على جهازك. افتح البرنامج وحمّل موديل فيه الأول.", "Runs on this computer. Open the program and load a model in it first.") : t("بيتحسب من رصيد حسابك عند الخدمة، مش من اشتراكك.", "Charged to your balance at the service, not to a subscription.")),
    switched && h("div", { class: "notice" }, t("مفتاحك المحفوظ بتاع الدفع بالاستخدام، والخدمة بتحاسبك على حسب نوع المفتاح. هات مفتاح الاشتراك من صفحة حسابك وحطه هنا مرة واحدة.", "Your saved key is for pay per use, and the service bills by the kind of key. Get your subscription key from your account page and enter it here once.")),
    agent === "openrouter" &&
      h(
        "div",
        { class: "row" },
        button(t("سجّل الدخول إلى OpenRouter…", "Sign in to OpenRouter…"), () => run("openrouter", async () => { await invoke("openrouter_sign_in"); form.oauth = true; ui.models[agent] = await invoke("list_models", { agent }); toast(t("تم التفويض. اختار الموديل واحفظ.", "Authorized. Choose a model and save.")); }), { id: "openrouter-browser" }),
        ui.busy === "openrouter" && h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel")),
        form.oauth && pill(t("التفويض جاهز", "Authorization ready"), "good")
      ),
    !item.local && !form.oauth && field(form.plan ? t("مفتاح الاشتراك", "Subscription key") : t("مفتاح الخدمة", "Service key"), h("input", { type: "password", autocomplete: "off", dir: "ltr", "data-testid": `key-${agent}`, placeholder: item.configured && !switched ? isolate(t("المفتاح محفوظ. اكتب هنا لو عايز تغيّره.", "Your key is saved. Type here to replace it.")) : "", oninput: (event) => { form.key = event.target.value; } })),
    linkRow(agent),
    custom && field(t("رابط الطلب الكامل", "Full request endpoint"), h("input", { type: "text", dir: "ltr", value: form.endpoint, "data-testid": `endpoint-${agent}`, oninput: (event) => { form.endpoint = event.target.value; } })),
    field(t("الموديل", "Model"), h("input", { type: "text", dir: "ltr", value: form.model, "data-testid": `model-${agent}`, oninput: (event) => { form.model = event.target.value; } })),
    form.plan && item.planModels?.length > 0 && h("div", { class: "row" }, item.planModels.map((model) => h("button", { class: "btn small-btn ltr", dir: "ltr", onclick: () => { form.model = model; render(); } }, model))),
    models.length > 0 &&
      h(
        "div",
        { class: "stack" },
        h("input", { type: "search", dir: "ltr", value: form.query, placeholder: t("ابحث باسم الموديل أو الشركة", "Search model or provider"), "aria-label": t("ابحث باسم الموديل أو الشركة", "Search model or provider"), "data-testid": `search-models-${agent}`, oninput: (event) => { form.query = event.target.value; render(); } }),
        h("select", { size: 6, dir: "ltr", "aria-label": t("اختار موديل…", "Choose a model…"), "data-testid": `list-models-${agent}`, onchange: (event) => { form.model = event.target.value; render(); } }, shown.map((model) => h("option", { value: model, selected: model === form.model }, model))),
        agent === "openrouter" && h("p", { class: "muted small" }, t("القائمة بتعرض الموديلات النصية اللي بتدعم الأدوات بس. الطلبات بتتحسب من رصيد OpenRouter، ومفيش اختيار تلقائي لموديل بديل.", "Only text models that support tools are listed. Requests use your OpenRouter credits, and no other model is chosen automatically."))
      ),
    disclosure(
      `limits-${agent}`,
      { class: "plain" },
      false,
      h("summary", {}, t("حدود الاستخدام", "Usage limits")),
      h(
        "div",
        { class: "stack inset" },
        !form.plan && !item.local && field(t("حد طلبات الموديل في اليوم (1–10000)", "Daily model request limit (1–10000)"), numeric("limit", 1, 10000, `limit-${agent}`), t("حد محلي من التطبيق، مش حد مصاريف بالفلوس.", "A local cap of this app, not a spending limit.")),
        field(t("أقصى جولات للمهمة (1–32)", "Maximum rounds per task (1–32)"), numeric("rounds", 1, 32)),
        !form.plan && field(t("حد الرد في كل جولة (1024–65536 tokens)", "Reply limit per round (1024–65536 tokens)"), numeric("reply", 1024, 65536), t("زوّده بس لو الموديل بيسمح برد أطول.", "Raise it only if the model allows longer replies.")),
        item.configured && toggle(t("فعّل المساعد", "Enable assistant"), null, form.enabled, (value) => { form.enabled = value; }, `enable-${agent}`)
      )
    ),
    h(
      "div",
      { class: "row" },
      button(t("احفظ", "Save"), () => run(`save-${agent}`, async () => { await save(); await saved(); toast(t("اتحفظ.", "Saved.")); if (ui.modal?.saves === agent) closeModal(); }), { id: `save-${agent}`, primary: true }),
      button(form.plan || item.local ? t("احفظ وجرّب", "Save & test") : t("احفظ وجرّب (طلب مدفوع)", "Save & test (paid request)"), () => run(`test-${agent}`, async () => { await save(); await saved(); const reply = await invoke("test_assistant", { agent }); await refresh(); toast(t(`الرد: ${isolate(reply)}`, `Reply: ${reply}`)); }), { id: `test-${agent}`, title: t("بيبعت طلب قصير حقيقي للخدمة.", "Sends one short real request to the service.") }),
      !form.plan && button(t("هات قائمة الموديلات", "Load models"), () => run(`models-${agent}`, async () => { ui.models[agent] = await invoke("list_models", { agent, key: form.key || null, endpoint: custom ? form.endpoint : null }); if (!ui.models[agent].length) toast(t("الخدمة ما عرضتش موديلات. تقدر تكتب الاسم بإيدك.", "No models were listed. You can type a name yourself.")); })),
      (ui.busy === `test-${agent}` || ui.busy === `models-${agent}`) && h("span", { class: "spin", role: "status", "aria-label": t("لحظات…", "Working…") })
    )
  );
}

const accountForm = (agent) => (service(agent).native ? nativeControls(agent) : apiForm(agent));

/** The same form, over any page that finds an account missing. */
function openAccount(agent) {
  delete ui.apiForm[agent];
  openModal(() => [
    h("h2", {}, service(agent).native ? t(`ربط ${label(agent)}`, `Connect ${label(agent)}`) : t(`إعداد ${label(agent)}`, `Set up ${label(agent)}`)),
    accountForm(agent),
    h("div", { class: "row end" }, h("button", { class: "btn", "data-testid": "close-modal", disabled: Boolean(ui.busy), onclick: closeModal }, t("تمام", "Done"))),
  ]);
  ui.modal.saves = agent;
}

/* ---------- Choosing the team ---------- */

/** What a program can promise about handing work out, said before it is chosen. */
function honesty(agent) {
  if (agent === "other") return t("أي برنامج بيدعم MCP. هنديك خطوات جاهزة، والتوزيع فيه بالتعليمات بس، فممكن يتخطّى الفريق.", "Any program that supports MCP. You get ready steps. It only has instructions to follow, so it can skip the team.");
  if (!lead(agent)?.enforced) return t("بالتعليمات بس. التطبيق مش بيوقف تعديلاته هنا، فممكن يتخطّى الفريق.", "Instructions only. The app cannot hold its edits here, so it can skip the team.");
  if (agent === "codex") return t("بيلتزم بالتوزيع بعد ما توافق على القواعد مرة واحدة جوّه Codex.", "Held to the team once you approve the hooks in Codex, one time.");
  return t("بيلتزم بالتوزيع: تعديلاته بتستنى لحد ما يوزّع أو إنت توافق.", "Held to the team: its edits wait until it has delegated or you agree.");
}

/** Every program that can lead, the ones on this computer first. */
function primaryChoice(current, onChange) {
  const found = ui.data.leads.filter((item) => item.present || item.agent === "other");
  const missing = ui.data.leads.filter((item) => !item.present && item.agent !== "other");
  const option = (item) =>
    h(
      "button",
      { class: `lead ${item.agent === current ? "active" : ""}`, role: "radio", "aria-checked": String(item.agent === current), disabled: Boolean(ui.busy), "data-testid": `choice-${item.agent}`, onclick: () => onChange(item.agent) },
      h("span", { class: "lead-dot", "aria-hidden": "true" }),
      h("span", { class: "check-words" }, h("strong", {}, label(item.agent), !item.present && item.agent !== "other" && h("span", { class: "muted small" }, ` · ${t("مش لاقيينه على الجهاز", "Not found on this computer")}`)), h("span", { class: "muted small" }, honesty(item.agent)))
    );
  return h(
    "div",
    { class: "stack", role: "radiogroup", "aria-label": t("بتشتغل من أنهي برنامج؟", "Which program do you work in?") },
    found.map(option),
    missing.length > 0 && disclosure("missing-leads", { class: "plain" }, found.length < 2 || missing.some((item) => item.agent === current), h("summary", {}, t("برامج مش لاقيينها على الجهاز ده", "Programs not found on this computer")), h("div", { class: "stack inset" }, missing.map(option)))
  );
}

/** The same team with another program in the lead. Nobody keeps two places. */
function withPrimary(team, primary) {
  return { ...team, primary, advisor: team.advisor === primary ? null : team.advisor, designer: team.designer === primary ? null : team.designer, workers: team.workers.filter((agent) => agent !== primary) };
}

// A first setup starts with a program the user already has.
function suggestedTeam() {
  const present = ui.data.leads.filter((item) => item.present && item.agent !== "other").map((item) => item.agent);
  const first = ["claude", "codex"].find((agent) => present.includes(agent)) ?? present[0];
  return first ? { primary: first, advisor: null, workers: [], designer: null } : { primary: "codex", advisor: "claude", workers: [], designer: null };
}

const selectableAgents = () => ui.data.services.filter((item) => item.native || item.configured || !["anthropicAPI", "openAIAPI"].includes(item.agent)).map((item) => item.agent);

function teamEditor() {
  const team = ui.draft;
  const others = selectableAgents().filter((agent) => agent !== team.primary);
  const workers = others.filter((agent) => agent !== team.advisor);
  return h(
    "div",
    { class: "stack loose" },
    h("h2", {}, t("اختار فريقك", "Choose your team")),
    h("div", {}, h("h3", {}, t("بتشتغل من أنهي برنامج؟", "Which program do you work in?")), h("p", { class: "muted small" }, t("ده الأساسي: بتكلمه إنت، وهو بيوزّع الشغل على الفريق.", "This is your primary. You talk to it, and it hands work to the team."))),
    primaryChoice(team.primary, (value) => { ui.draft = withPrimary(team, value); render(); }),
    h("div", {}, h("h3", {}, t("الفواعلي", "Workers")), h("p", { class: "muted small" }, t("دول اللي بينفّذوا الشغل. اختار واحد على الأقل.", "They do the work. Choose at least one."))),
    !team.workers.length && h("div", { class: "notice", "data-testid": "no-workers" }, t("من غير فواعلي مفيش شغل هيتوزّع.", "Without workers, no work is handed over.")),
    h(
      "div",
      { class: "picks" },
      workers.map((agent) =>
        h(
          "label",
          { class: "pick" },
          h("input", {
            type: "checkbox",
            checked: team.workers.includes(agent),
            "data-testid": `worker-${agent}`,
            onchange: (event) => {
              team.workers = team.workers.filter((value) => value !== agent);
              if (event.target.checked) team.workers.push(agent);
              render();
            },
          }),
          h("span", { class: "check-words" }, h("span", {}, label(agent)), h("span", { class: "muted small" }, accountKind(agent)))
        )
      )
    ),
    h("h3", {}, t("المستشارين", "Advisors")),
    h(
      "label",
      { class: "field" },
      t("مستشاره", "Its advisor"),
      h(
        "select",
        {
          "data-testid": "advisor",
          onchange: (event) => {
            team.advisor = event.target.value || null;
            team.workers = team.workers.filter((agent) => agent !== team.advisor);
            if (team.advisor && ui.mode === "off") ui.mode = "important";
            render();
          },
        },
        h("option", { value: "", selected: !team.advisor }, t("من غير مستشار حاليًا", "No advisor for now")),
        others.map((agent) => h("option", { value: agent, selected: agent === team.advisor }, label(agent)))
      ),
      h("span", { class: "muted small" }, t("رأي تاني قبل القرارات المهمة.", "A second opinion before important decisions."))
    ),
    h(
      "label",
      { class: "field" },
      t("مستشار التصميم (UI/UX)", "Design advisor (UI/UX)"),
      choice([["", t("من غير مستشار تصميم", "No design advisor")], ...others.map((agent) => [agent, label(agent)])], team.designer ?? "", (value) => { team.designer = value || null; render(); }, { "data-testid": "designer" }),
      h("span", { class: "muted small" }, team.designer ? t(`كل شغل الشاشات وتجربة الاستخدام هيروح لـ${label(team.designer)}. ولو مش متاح هننبّهك.`, `All screen and usability work goes to ${label(team.designer)}. If it is not available, you are told.`) : t("من غيره، الأساسي والفواعلي هيعملوا التصميم زي أي شغل تاني.", "Without one, your primary and the workers design like any other work."))
    )
  );
}

/* ---------- Onboarding ---------- */

// The team can connect as soon as the program that leads it is there. Anyone still
// missing is listed on Home, where they can be fixed later.
function teamReady() {
  const primary = ui.draft?.primary;
  if (!primary) return false;
  return primary === "other" || (service(primary)?.native ? service(primary).installed : Boolean(lead(primary)?.present));
}

function onboarding() {
  const editing = ui.data.state.onboardingVersion != null;
  const team = ui.draft;
  const supporters = team ? [...new Set([team.advisor, team.designer, ...team.workers].filter(Boolean))] : [];
  const natives = team ? [team.primary, ...supporters].filter((agent) => service(agent)?.native) : [];
  const missing = supporters.filter((agent) => !service(agent).ready);
  const absent = team && team.primary !== "other" && !service(team.primary)?.native && !lead(team.primary)?.present;
  const found = ui.data.leads.filter((item) => item.present && item.agent !== "other").map((item) => item.agent);
  const steps = [
    () => [
      h("img", { class: "onboard-art", src: "assets/crew-home-v2.png", alt: "" }),
      found.length > 0 && h("p", { class: "good-text" }, t(`لقينا على الجهاز ده: ${names(found)}. تقدر تكمّل شغلك من أي واحد فيهم.`, `Found on this computer: ${names(found)}. You can keep working in any of them.`)),
      h("ol", { class: "steps" }, [t("اختار الأساسي والمستشار والفواعلي", "Choose your primary, advisor, and workers"), t("سجّل الدخول في المتصفح", "Sign in using your browser"), t("وصّل الفريق وارجع لتطبيق أجنتك", "Connect the team and return to your agent app")].map((step) => h("li", {}, step))),
      h("p", { class: "muted small" }, t("الفواعلي هيجهّز الربط بنفسه. كل خدمة هتطلب منك تسجيل الدخول في صفحتها الرسمية أو مفتاحك. بيانات الدخول الخاصة بالفواعلي بتتحفظ بشكل مستقل.", "Sudo Interns handles the setup. Each service asks you to sign in on its official page or use your own key. The app keeps its service sign-ins separate.")),
    ],
    () => [teamEditor()],
    () => [
      h("h2", {}, t("الخدمات اللي فريقك محتاجها", "The services your team needs")),
      absent && h("div", { class: "notice" }, h("p", {}, t(`ما لقيناش ${label(team.primary)} على الجهاز ده. نزّله الأول، أو ارجع واختار البرنامج اللي بتشتغل منه.`, `${label(team.primary)} was not found on this computer. Install it first, or go back and choose the program you work in.`)), DOWNLOADS[team.primary] && link(t(`نزّل ${label(team.primary)}`, `Get ${label(team.primary)}`), DOWNLOADS[team.primary])),
      rows(natives.map((agent) => statusLine(agent))),
      h("p", { class: "muted small" }, t("لو خدمة ناقصة، هننزّل نسختها الرسمية ونتحقق منها. التجهيز جوّه حسابك على الجهاز ومش محتاج صلاحيات مدير.", "Missing services are downloaded from their official source and verified. Setup stays in your account and does not need administrator rights.")),
    ],
    () => [
      h("h2", {}, t("اربط حسابات فريقك", "Connect your team's accounts")),
      h("p", { class: "muted" }, t("الأساسي هيستخدم حسابه في تطبيقه المعتاد. اربط هنا المستشار والفواعلي اللي اخترتهم.", "Your primary uses its account in its usual app. Connect your chosen advisor and workers here.")),
      supporters.map((agent) => h("div", { class: "card" }, accountForm(agent))),
      missing.length > 0 && h("p", { class: "muted small" }, t(`لسه مش متوصل: ${names(missing)}. تقدر تكمّل، بس مش هيستلموا شغل لحد ما تربطهم.`, `Not connected yet: ${names(missing)}. You can continue, but they get no work until you connect them.`)),
    ],
    () => [
      h("h2", {}, t("فريقك جاهز للربط", "Your team is ready to connect")),
      rows(h("div", { class: "row between" }, h("strong", {}, label(team.primary)), pill(t("الأساسي", "Primary"), "warn")), supporters.map((agent) => statusLine(agent))),
      missing.length > 0 && h("div", { class: "notice" }, t("اللي مش جاهز هيستنى. هنوصّل الفريق دلوقتي، وتقدر تكمّل الباقي من الصفحة الرئيسية.", "Anyone not ready can wait. The team connects now, and you can finish the rest from Home.")),
      h(
        "p",
        { class: "muted" },
        team.primary === "other"
          ? t("هنجهّز الربط، وبعدها هنوريك السطور اللي تضيفها في البرنامج اللي بتشتغل منه، بزرار نسخ لكل خطوة.", "We'll prepare the connection, then show you what to add to the program you work in, with a copy button for each step.")
          : t(`هنوصّل الفريق بإعدادات ${label(team.primary)}. بعد الربط افتح محادثة جديدة في تطبيق أجنتك، ولو الفريق ما ظهرش أعد فتح التطبيق. الأجنت ممكن يطلب موافقتك على استخدام الفريق.`, `We'll connect the team in ${label(team.primary)}'s settings. Start a new chat afterward. If the team does not appear, reopen your agent app. Your agent may ask you to approve team tools.`)
      ),
      h("p", { class: "muted small" }, honesty(team.primary)),
      ui.issue && h("div", { class: "notice", role: "alert" }, h("strong", {}, t("الربط ما اكتملش. السبب:", "Connection did not complete. Reason:")), h("p", { dir: "auto" }, ui.issue)),
    ],
  ];

  const next = {
    0: [t("ابدأ الإعداد", "Start setup"), () => { ui.draft = ui.draft || suggestedTeam(); ui.step = 1; render(); }],
    1: [
      t("جهّز الفريق", "Prepare team"),
      () =>
        run("save-team", async () => {
          // An edit stays a draft until step 5, so that Cancel really cancels.
          if (editing) await invoke("check_team", { team: ui.draft });
          else {
            await invoke("save_team", { team: ui.draft, mode: ui.draft.advisor ? ui.mode : "off" });
            await refresh();
          }
          ui.step = 2;
        }),
    ],
    2: [
      absent ? t("دوّر عليه تاني", "Look for it again") : t("جهّز الخدمات", "Prepare services"),
      () =>
        run("prepare", async () => {
          await refresh();
          await prepareServices(natives);
          if (teamReady()) ui.step = 3;
          else if (service(team.primary)?.native) throw t(`${label(team.primary)} ما اتجهزش: ${ui.reasons[team.primary] ?? ""}`, `${label(team.primary)} could not be prepared: ${ui.reasons[team.primary] ?? ""}`);
        }),
    ],
    3: [t("التالي", "Continue"), () => { ui.step = 4; render(); }],
    4: [
      team?.primary === "other" ? t("جهّز خطوات الربط", "Prepare the steps") : t(`وصّل الفريق بـ${team ? label(team.primary) : ""}`, `Connect team to ${team ? label(team.primary) : ""}`),
      () =>
        run("connect", async () => {
          ui.issue = null;
          if (!(await commitTeam(ui.draft))) return;
          await invoke("finish_onboarding");
          await refresh();
          ui.draft = null;
          ui.step = 0;
          goto("home");
        }),
      !team || !teamReady(),
    ],
  };
  const [text, action, blocked] = next[ui.step];
  return h(
    "div",
    { class: "onboard" },
    h("div", { class: "stripe", "aria-hidden": "true" }),
    h(
      "div",
      { class: "onboard-body" },
      h(
        "div",
        { class: "row between" },
        h("div", {}, h("h1", {}, editing ? t("عدّل فريقك", "Edit your team") : t("أهلًا بيك في الفواعلي", "Welcome to Sudo Interns")), ui.step === 0 && h("p", { class: "muted" }, t("جهّز فريقك، وكمّل شغلك مع أجنتك الأساسي.", "Set up your team and keep working with your primary agent."))),
        h("div", { class: "row" }, h("span", { class: "muted small", dir: "ltr" }, `${ui.step + 1} / 5`), languageButton())
      ),
      h("div", { class: "progress", role: "progressbar", "aria-valuemin": "1", "aria-valuemax": "5", "aria-valuenow": String(ui.step + 1), "aria-label": t("خطوات الإعداد", "Setup steps") }, h("span", { style: `width:${((ui.step + 1) / 5) * 100}%` })),
      h("div", { class: "onboard-scroll", "data-scroll": `step-${ui.step}` }, steps[ui.step]()),
      h(
        "div",
        { class: "row between" },
        h(
          "div",
          { class: "row" },
          ui.busy ? busyRow(t("لحظات…", "Working…")) : ui.step > 0 && h("button", { class: "btn", "data-testid": "back", onclick: () => { ui.step -= 1; render(); } }, t("رجوع", "Back")),
          ui.busy && h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel"))
        ),
        h(
          "div",
          { class: "row" },
          (editing || ui.step > 0) && !ui.busy && h("button", { class: "btn", "data-testid": "skip-setup", onclick: () => run("finish", async () => { await invoke("finish_onboarding"); await refresh(); ui.draft = null; ui.step = 0; goto("home"); }) }, editing ? t("إلغاء التعديل", "Cancel changes") : t("كمّل بعدين", "Finish later")),
          h("button", { class: "btn primary", disabled: Boolean(ui.busy) || blocked, onclick: action, "data-testid": "next" }, text)
        )
      )
    )
  );
}

/** Saves the team and connects it. Says what the user still has to do. */
async function commitTeam(team) {
  let stillConnected;
  try {
    stillConnected = await invoke("commit_team", { team, mode: team.advisor ? ui.mode : "off" });
  } catch (error) {
    ui.issue = problem(error);
    return false;
  }
  // What was found before the team was connected no longer holds.
  healthCheck += 1;
  ui.health = null;
  if (team.primary === "other") setTimeout(openToolGuide);
  toast(
    stillConnected
      ? t(`الفريق اتوصّل، بس الربط القديم في ${label(stillConnected)} ما اتشالش. شيل fawaly_team من إعدادات MCP بتاعته.`, `Team connected, but the old connection in ${label(stillConnected)} could not be removed. Remove fawaly_team from its MCP settings.`)
      : t("الفريق اتوصّل. افتح محادثة جديدة في أجنتك.", "Team connected. Start a new chat in your agent.")
  );
  return true;
}

function startEdit() {
  const team = ui.data.state.team;
  ui.draft = team ? structuredClone(team) : suggestedTeam();
  ui.mode = team ? ui.data.state.advisors.mode : "important";
  ui.issue = null;
  ui.step = 1;
  ui.page = "edit";
  render();
}
