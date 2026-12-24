"use strict";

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
  skillsScope: "project",
  skillsDir: null,
  skills: null,
  daily: null,
  dailyFilter: "all",
  search: "",
  modal: null,
  apiForm: {},
  models: {},
  open: {},
};

/* ---------- Copy ---------- */

// Friendly workshop copy. Action labels, permissions and billing stay literal.
const VOICE = {
  "Welcome to Fawaly": ["أهلًا بيك في الفواعلي. الخوذ جاهزة!", "Welcome to Sudo Interns. Hard hats on."],
  "Set up your team and keep working with your primary agent.": ["وزّع الخوذ. الأساسي يقود، والفواعلي يشيلوا الشغل.", "Hand out the hard hats. Your primary leads; the interns get to work."],
  "Choose your primary, advisor, and workers": ["اختار الكبير، المستشار، واللي هيشيلوا الشغل", "Pick the lead, the second opinion, and the heavy lifters"],
  "Sign in using your browser": ["سجّل الدخول من المتصفح. ورق التعيين بسيط.", "Sign in through your browser. Minimal paperwork."],
  "Connect the team and return to your agent app": ["وصّل الفريق وارجع لأجنتك. هو عارف مكتبك.", "Connect the crew, then head back to your usual agent"],
  "Choose the services you want": ["مين نجيب له خوذة؟", "Who needs a hard hat?"],
  "Your team is ready to connect": ["الفريق واقف على الباب. نوصّله؟", "The crew is at the door. Ready to connect."],
  "Working…": ["بنظبّط الوردية…", "Getting the crew in order…"],
  "Ready to prepare": ["جاهز يستلم الخوذة", "Ready for a hard hat"],
  "Ready for sign-in": ["جاهز. ناقص كارت الدخول.", "Ready. Just needs a badge."],
  "Preparing…": ["بنجهّز العِدّة…", "Packing the toolbox…"],
  "Checking connection…": ["بننادي عليه… سامعنا؟", "Checking the line. Anyone home?"],
  "Please retry": ["المحاولة ما ظبطتش. نعيدها؟", "That did not stick. Please retry."],
  "Your agent plans. Fawaly executes.": ["الكبير يخطّط. والفواعلي يشيلوا الشغل.", "Your agent plans. The interns clock in."],
  "Set up your team, follow its work, and keep chatting with your primary agent.": ["جهّز الوردية، تابع الشغل، وكمّل مع الأساسي. القهوة لسه سخنة.", "Set up the crew, follow the work, and keep chatting with your primary. Coffee optional."],
  "Worker order and advisor policy": ["مين يشيل؟ وإمتى نسأل الكبير؟", "Who lifts first? When do we ask for backup?"],
  "Independent advice, primary decision": ["المستشار يقول رأيه. القرار عند الكبير.", "Second opinion. First-class accountability."],
  "Task results saved in this workshop.": ["دفتر الشغل والمراجعات. الذاكرة مش هنسيبها للصبيان.", "The work log and reviews. The interns cannot claim they forgot."],
  "No results match this search": ["البحث رجع فاضي. حتى الصبي دوّر تحت الترابيزة.", "No matches. We checked under the workbench too."],
  "The ledger is empty": ["دفتر الشغل لسه جديد. أول مهمة هتفك النحس.", "A fresh timesheet. The first task gets the honor."],
  "No consultations yet.": ["لسه مفيش استشارات. المشورة مش عيب.", "No consultations yet. Asking is allowed."],
  "Project skills, memory and instruction templates, with credit and overlap checks before installation.": ["عِدّة أحسن ودفتر ذاكرة. بالكريدت، ومن غير خناقة على التعليمات.", "A better toolbox and a memory notebook. Credits included; instruction pileups checked."],
  "Fresh tools and agent news. Original sources, practical next steps.": ["جديد البرمجة والوكلاء على القهوة. مصدر واضح وخطوة تتجرّب.", "Developer news for your coffee break. Original sources. Something useful to try."],
  "No headlines to show": ["الجرنال فاضي هنا. المطبعة مش في إضراب.", "No headlines here. The printing press is fine."],
  "Save for later": ["احفظه لبعد القهوة", "Save for the next coffee"],
  "Saved for later": ["محفوظة لبعد القهوة", "Saved for the next coffee"],
  "Prepare a team task": ["جهّز مهمة للوردية", "Brief the crew"],
  "Brief copied": ["الطلب اتنسخ. الصقه عند الأساسي يراجع المصدر ويخطّط التجربة. لسه محدش مسك الشاكوش.", "Brief copied. Paste it into your primary chat for source review and a trial plan. No hammers swung yet."],
  "Workshop language and storage.": ["لغة الورشة وحاجتها. كله في الدرج الصح.", "Workshop language and storage. A drawer for everything."],
  "Your accounts": ["الحسابات اللي حضرت الوردية. أضف مساعدًا وحدد له شغله.", "Accounts that showed up for the shift. Add an assistant and give it a job."],
  "Local activity": ["دفتر الحضور والشغل", "The local timesheet"],
  "Keys stay here": ["المفاتيح عندك. الشغل للخدمات اللي تختارها.", "Keys stay on this computer. Tasks go to your chosen services."],
};

function t(arabic, english) {
  const voice = VOICE[english];
  if (voice) return ui.arabic ? voice[0] : voice[1].replaceAll("Fawaly", "Sudo Interns");
  return ui.arabic ? arabic : english.replaceAll("Fawaly", "Sudo Interns");
}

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

const ICONS = {
  hammer: "M14 4l6 6-3 3-6-6zM11 7L3 15l3 3 8-8",
  home: "M3 11l9-8 9 8M5 10v10h14V10M10 20v-6h4v6",
  plug: "M9 3v5M15 3v5M7 8h10v4a5 5 0 01-10 0zM12 17v4",
  rules: "M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6zM9 12l2 2 4-4",
  chat: "M4 4h16v11H9l-5 4zM8 9h8M8 12h5",
  case: "M4 8h16v11H4zM9 8V5h6v3M4 13h16",
  spark: "M12 3l2 6 6 2-6 2-2 6-2-6-6-2 6-2z",
  paper: "M5 4h14v16H5zM8 8h8M8 12h8M8 16h5",
  list: "M6 4h12v17H6zM9 3h6v3H9zM9 11l2 2 4-4M9 17h6",
  gauge: "M4 18a8 8 0 1116 0M12 18l4-6",
  gear: "M12 8a4 4 0 100 8 4 4 0 000-8zM12 2v3M12 19v3M2 12h3M19 12h3M5 5l2 2M17 17l2 2M19 5l-2 2M7 17l-2 2",
};

function icon(name) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("fill", "none");
  svg.setAttribute("stroke", "currentColor");
  svg.setAttribute("stroke-width", "1.8");
  svg.setAttribute("stroke-linecap", "round");
  svg.setAttribute("stroke-linejoin", "round");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
  path.setAttribute("d", ICONS[name]);
  svg.append(path);
  return svg;
}

const ltr = (value) => h("span", { class: "ltr", dir: "ltr" }, value);

let toastTimer;
function toast(message) {
  const node = document.getElementById("toast");
  node.textContent = message;
  node.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => node.classList.remove("show"), 5200);
}

/** The engine words its errors in English, because agents read them too. */
const KNOWN = {
  "The engine is already running a job. Retry after it finishes.": "فيه مهمة شغّالة دلوقتي، والتغيير ده بيأثر على الفريق كله. استنى لحد ما تخلص أو وقّفها من المهام والمراجعات.",
  "This assistant or project is already in use. Retry when its current task finishes.": "المساعد ده شغّال في مهمة دلوقتي. استنى لحد ما يخلص أو وقّفها من المهام والمراجعات.",
  "Sudo Interns is changing its configuration. Retry after setup finishes.": "الفواعلي بيغيّر إعداداته دلوقتي. جرّب تاني بعد لحظة.",
  "The official service download could not be verified.": "ما قدرناش نتأكد إن الملف اللي نزل هو الرسمي. جرّب تاني.",
  "The download did not pass its integrity check. Please retry.": "الملف اللي نزل مش سليم. جرّب تاني.",
  "The downloaded service could not be verified or prepared.": "الملف نزل، بس ما قدرناش نتأكد منه أو نجهّزه. جرّب تاني.",
  "The official download service is unavailable. Please retry.": "موقع التنزيل الرسمي مش بيرد. راجع الإنترنت وجرّب تاني.",
  "The official service manifest is incomplete.": "بيانات التنزيل الرسمية ناقصة. جرّب تاني بعد شوية.",
  "The official Claude Code version could not be read.": "ما قدرناش نعرف آخر نسخة رسمية من Claude Code. جرّب تاني.",
  "The service could not be located after preparation.": "التجهيز خلص بس البرنامج مش موجود. جرّب تاني.",
  "This service needs to be prepared first.": "الخدمة دي محتاجة تتجهّز الأول.",
  "Sign-in was not completed. You can retry from this screen.": "تسجيل الدخول ما كملش. تقدر تجرّب تاني من هنا.",
  "The service has not confirmed your sign-in yet.": "الخدمة لسه ما أكدتش تسجيل دخولك. استنى لحظة وجرّب تاني.",
  "Sign-in timed out. Please try again.": "وقت تسجيل الدخول خلص. جرّب تاني.",
  "The sign-in process could not be started or monitored.": "تسجيل الدخول ما بدأش. جرّب تاني.",
  "Sign-out could not be completed. Please retry.": "تسجيل الخروج ما كملش. جرّب تاني.",
  "Prepare your primary agent first.": "جهّز الأجنت الأساسي الأول.",
  "Secure sign-in could not be prepared.": "تسجيل الدخول الآمن ما اتجهّزش. جرّب تاني.",
  "Invalid sign-in callback. No account was connected.": "رد تسجيل الدخول مش سليم. مفيش حساب اتربط.",
  "Open your browser to connect OpenRouter.": "افتح المتصفح عشان تربط OpenRouter.",
  "The local sign-in callback could not start.": "تسجيل الدخول ما قدرش يستقبل رد المتصفح. جرّب تاني.",
  "OpenRouter sign-in timed out. Try again.": "وقت تسجيل الدخول في OpenRouter خلص. جرّب تاني.",
  "OpenRouter authorization could not be completed. Try again or use an API key.": "الربط بـOpenRouter ما كملش. جرّب تاني أو استخدم مفتاح API.",
  "The team connection could not be saved in your primary agent. Please retry.": "ربط الفريق ما اتحفظش عند الأجنت الأساسي. جرّب تاني.",
  "The primary agent has not confirmed its team settings. Please retry.": "الأجنت الأساسي ما أكدش إعدادات الفريق. جرّب تاني.",
  "The team connection was saved, but its engine check failed. Please retry.": "الربط اتحفظ، بس فحص تشغيله فشل. جرّب تاني.",
  "Claude Code's settings file could not be read, so it was left as it is. Fix ~/.claude/settings.json and retry.": "ملف إعدادات Claude Code ما اتقراش، فسبناه زي ما هو. صلّح ~/.claude/settings.json وجرّب تاني.",
  "Choose a different agent for each team role.": "اختار أجنت مختلف لكل دور في الفريق.",
  "Enter a valid service key.": "المفتاح اللي كتبته مش سليم. انسخه تاني كامل.",
  "Enter this service's key first.": "اكتب مفتاح الخدمة الأول.",
  "The service key is invalid.": "مفتاح الخدمة مش سليم.",
  "This service has no subscription plan the app can use.": "الخدمة دي مفيهاش اشتراك التطبيق يقدر يستخدمه.",
  "This provider must use its official API host. Choose a custom service for another host.": "الخدمة دي لازم تستخدم رابطها الرسمي. لو عندك رابط تاني، اختار خدمة مخصصة.",
  "A subscription must use the provider's official plan address.": "الاشتراك لازم يستخدم الرابط الرسمي بتاعه.",
  "OpenRouter must use its official chat endpoint.": "OpenRouter لازم يستخدم الرابط الرسمي بتاعه.",
  "Invalid assistant configuration file.": "ملف إعدادات المساعدين مش سليم.",
  "The provider model list is unavailable. Keep the configured model.": "قائمة الموديلات مش متاحة دلوقتي. كمّل بالموديل المكتوب.",
  "This assistant reached your local daily API-request cap. Change the cap in Sudo Interns or wait until the next UTC day. No fallback was sent.": "المساعد وصل حد الطلبات اليومي اللي إنت حاطه. زوّده من إعداداته أو استنى لبكرة. ما اتبعتش طلب بديل.",
  "The service returned invalid JSON.": "رد الخدمة مش مفهوم. جرّب تاني.",
  "No assistant response was returned.": "الخدمة ما رجّعتش أي رد.",
  "No assistant content was returned.": "الخدمة ما رجّعتش أي رد.",
  "No usable final response was returned.": "الخدمة ما رجّعتش رد ينفع نستخدمه.",
  "The API worker reached its time limit. Review any partial edits.": "العامل عدّى الوقت المسموح للمهمة. راجع أي تعديلات ما كملتش.",
  "The API worker reached its round limit. Review partial edits before continuing.": "العامل خلّص عدد الجولات المسموح. راجع أي تعديلات ما كملتش قبل ما تكمّل.",
  "The worker conversation reached its size limit.": "المحادثة مع العامل وصلت أقصى حجم. قسّم المهمة لأجزاء أصغر.",
  "Connect this assistant in Sudo Interns first.": "اربط المساعد ده في الفواعلي الأول.",
  "Sudo Interns could not start the worker process.": "العامل ما بدأش. جرّب تاني.",
  "Sudo Interns lost the worker process.": "الاتصال بالعامل اتقطع. راجع المشروع قبل ما تجرّب تاني.",
  "The worker exceeded its output limit.": "رد العامل أكبر من المسموح. قسّم المهمة لأجزاء أصغر.",
  "Workspace access is off. Choose and approve this project folder from the Sudo Interns home screen first.": "الوصول للمشاريع مقفول. اختار فولدر المشروع ووافق عليه من الصفحة الرئيسية الأول.",
  "Choose a specific, existing project folder.": "اختار فولدر مشروع محدد وموجود.",
  "Invalid worker model identifier.": "اسم الموديل مش سليم.",
  "Choose a timeout from 1 to 3600 seconds and an order of assigned workers.": "اختار وقت من ثانية لحد ساعة، وترتيب للفواعلي اللي في فريقك.",
  "A skill download did not match its pinned checksum. Nothing was installed.": "ملف المهارة اللي نزل مش مطابق للأصلي. ما اتسطّبش حاجة.",
  "This package is already installed. Existing files were preserved.": "المهارة دي متسطّبة بالفعل. ملفاتك زي ما هي.",
  "This project already has a skill with the same name, possibly in another folder. It was preserved.": "المشروع فيه مهارة بنفس الاسم. سبناها زي ما هي.",
  "An existing instruction section differs. Review it before installing.": "فيه تعليمات موجودة مختلفة عن اللي هنضيفها. راجعها قبل التثبيت.",
  "The installation scope changed. Review the destination again.": "مكان التثبيت اتغيّر. راجعه تاني.",
};
/** Why a worker stopped. What a service itself said stays in its own words. */
const STOPPED = {
  "The worker stopped. It reported: ": "العامل اتوقف. ده اللي قاله: ",
  "The worker exited before returning a result. Check its isolated sign-in and CLI version.": "العامل اتوقف قبل ما يرجّع نتيجة. راجع تسجيل دخوله من صفحة المساعدين.",
  "The worker exceeded its time limit.": "العامل عدّى الوقت المسموح للمهمة. تقدر تزوّده من قواعد التفويض.",
  "The worker rejected its isolated sign-in. Reconnect it in Services.": "تسجيل دخول العامل اترفض. اربطه تاني من صفحة المساعدين.",
  "Stopped by the user. Review any partial changes before continuing.": "إنت وقّفت المهمة. راجع أي تعديلات ما كملتش.",
};
/** What an API assistant reports when its service answers with an error. */
const REFUSED = [
  ["The service rejected the key. Check it in Assistants & plans.", "الخدمة رفضت المفتاح. راجعه من صفحة المساعدين والاشتراكات."],
  ["The account has no balance left.", "رصيد الحساب خلص."],
  ["The service does not know this address or model.", "الخدمة مش عارفة الرابط أو الموديل ده."],
  ["The account reached a limit at the service, or its balance ran out.", "الحساب وصل حد عند الخدمة، أو رصيده خلص."],
  ["The service has a problem on its side. Try again later.", "فيه مشكلة عند الخدمة نفسها. جرّب بعد شوية."],
  ["Check the key, model or provider limits.", "راجع المفتاح أو الموديل أو حدود الخدمة."],
  [" No automatic retry or paid fallback was sent.", " ما اتبعتش محاولة تانية ولا طلب مدفوع بديل."],
  [" It said: ", " وده ردها: "],
];
function refused(message) {
  const status = / returned HTTP (\d{3})\./;
  if (!/^[^\n]{1,40} returned HTTP \d{3}\. /.test(message)) return null;
  return REFUSED.reduce((text, [english, arabic]) => text.replace(english, () => arabic), message.replace(status, " رفضت الطلب (HTTP $1)."));
}
function problem(error) {
  const message = String(error);
  if (!ui.arabic) return message;
  const known = KNOWN[message] ?? refused(message);
  if (known) return known;
  const reason = Object.keys(STOPPED).find((english) => message.startsWith(english));
  return reason ? STOPPED[reason] + message.slice(reason.length).replace(" Review the workspace for partial edits.", " راجع المشروع، ممكن يكون فيه تعديلات ما كملتش.") : message;
}

function report(error) {
  toast(problem(error));
}

/* ---------- Data ---------- */

function service(agent) {
  return ui.data.services.find((item) => item.agent === agent);
}

function label(agent) {
  return service(agent)?.label ?? agent;
}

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
  render();
}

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
  return h("button", { class: "btn", onclick: () => setArabic(!ui.arabic), "data-testid": "language" }, ui.arabic ? "English" : "العربية");
}

function header(title, subtitle, art) {
  return h("div", { class: "header" }, h("div", {}, h("h1", {}, title), h("p", {}, subtitle)), art && h("img", { src: `assets/${art}.png`, alt: "" }));
}

function segmented(options, current, onChange, disabled) {
  return h(
    "div",
    { class: "segmented", role: "group" },
    options.map(([value, text]) =>
      h("button", { class: value === current ? "active" : "", disabled, "aria-pressed": String(value === current), onclick: () => onChange(value), "data-testid": `choice-${value}` }, text)
    )
  );
}

function busyRow(text) {
  return h("div", { class: "row" }, h("span", { class: "spin", "aria-hidden": "true" }), h("span", {}, text));
}

const BILLING = () => ({
  subscription: t("اشتراكك", "Your subscription"),
  provider_account: t("حسابك عند الخدمة (مدفوع)", "Your provider account (paid)"),
  local_endpoint: t("محلي على جهازك", "Local on this computer"),
});

/* ---------- Team editor ---------- */

// A first setup starts with the primary the user already has.
function suggestedTeam() {
  const present = ui.data.presentPrimaries;
  return present.length === 1 ? { primary: present[0], advisor: null, workers: [] } : { primary: "codex", advisor: "claude", workers: [] };
}

function selectableAgents() {
  return ui.data.services.filter((item) => item.native || item.configured || ["openrouter", "deepseek", "minimax", "zai", "ollama", "lmstudio"].includes(item.agent)).map((item) => item.agent);
}

function teamEditor() {
  const team = ui.draft;
  const others = selectableAgents().filter((agent) => agent !== team.primary);
  const workers = others.filter((agent) => agent !== team.advisor);
  return h(
    "div",
    { class: "stack" },
    h("h2", {}, t("اختار فريقك", "Choose your team")),
    h("p", { class: "muted" }, t("هتكمّل شغلك في تطبيق أجنتك المعتاد. الأساسي يقود الشغل، والمستشار يديله رأي مستقل، والفواعلي ينفّذوا الأجزاء اللي يفوّضها لهم.", "Keep working in your usual agent app. Your primary leads the work, an advisor provides an independent opinion, and workers handle delegated tasks.")),
    h("h3", {}, t("الوكيل الرئيسي", "Primary agent")),
    segmented(
      [["codex", "Codex"], ["claude", "Claude Code"]],
      team.primary,
      (value) => {
        team.primary = value;
        team.workers = team.workers.filter((agent) => agent !== value);
        if (team.advisor === value) team.advisor = value === "codex" ? "claude" : "codex";
        team.workers = team.workers.filter((agent) => agent !== team.advisor);
        render();
      }
    ),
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
      )
    ),
    team.advisor &&
      h(
        "label",
        { class: "field" },
        t("المستشار يتدخل", "Advisor involvement"),
        h(
          "select",
          { onchange: (event) => { ui.mode = event.target.value; } },
          [["important", t("قبل الخطط والقرارات المهمة", "Before plans and important decisions")], ["on_request", t("لما أطلب بس", "Only when I ask")], ["off", t("متوقف حاليًا", "Paused for now")]].map(([value, text]) => h("option", { value, selected: ui.mode === value }, text))
        )
      ),
    h("h3", {}, t("الفواعلي", "Workers")),
    !team.workers.length && h("div", { class: "notice", "data-testid": "no-workers" }, t("اختار واحد على الأقل. من غير فواعلي مفيش شغل هيتوزّع.", "Choose at least one. Without workers, no work is handed over.")),
    workers.map((agent) =>
      h(
        "label",
        { class: "check" },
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
        h("span", {}, label(agent)),
        h("span", { class: "muted small" }, BILLING()[service(agent).billing])
      )
    )
  );
}

/* ---------- Assistant connections ---------- */

function phaseText(agent) {
  const phase = ui.phases[agent];
  const item = service(agent);
  if (phase === "preparing") return t("جاري التجهيز…", "Preparing…");
  if (phase === "signing") return t("كمّل تسجيل الدخول في المتصفح", "Complete sign-in in your browser");
  if (phase === "verifying") return t("بنتحقق من الربط…", "Checking connection…");
  if (phase === "failed") return t("محتاج محاولة تانية", "Please retry");
  if (item.ready) return item.native ? t("تم التحقق من تسجيل الدخول", "Sign-in verified") : t("إعداد الخدمة محفوظ ومفعّل", "Service configured and enabled");
  if (item.native && !item.installed) return t("جاهزة للتجهيز", "Ready to prepare");
  return item.native ? t("جاهزة لتسجيل الدخول", "Ready for sign-in") : t("محتاج مفتاح وموديل", "Needs a key and model");
}

function statusLine(agent) {
  const phase = ui.phases[agent];
  const active = ["preparing", "signing", "verifying"].includes(phase);
  return h(
    "div",
    { class: "status-line" },
    h("div", { class: "row" }, active && h("span", { class: "spin", "aria-hidden": "true" }), h("strong", {}, label(agent))),
    h("span", { class: `badge ${service(agent).ready ? "good" : phase === "failed" ? "bad" : ""}` }, phaseText(agent)),
    ui.reasons[agent] && !service(agent).ready && h("p", { class: "muted small", dir: "auto", style: "flex-basis:100%" }, ui.reasons[agent])
  );
}

// One service that cannot be prepared must not keep the others, or the team, waiting.
async function prepareServices(agents) {
  for (const agent of agents) {
    if (!service(agent).native) continue;
    ui.phases[agent] = service(agent).installed ? "verifying" : "preparing";
    delete ui.reasons[agent];
    render();
    try {
      const reply = await invoke("prepare_service", { agent });
      delete ui.phases[agent];
      if (reply.message) ui.reasons[agent] = reply.message;
    } catch (error) {
      ui.phases[agent] = "failed";
      ui.reasons[agent] = problem(error);
    }
    await refresh();
    render();
  }
}

async function connectNative(agent) {
  ui.phases[agent] = "signing";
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
}

function nativeControls(agent) {
  const item = service(agent);
  return h(
    "div",
    { class: "stack" },
    statusLine(agent),
    agent === "kimi" && !item.ready && h("label", { class: "field" }, t("حساب Kimi", "Kimi account"), h("select", { onchange: (event) => { ui.region = event.target.value; } }, h("option", { value: "global", selected: ui.region === "global" }, t("دولي (kimi.ai)", "Global (kimi.ai)")), h("option", { value: "mainland-cn", selected: ui.region === "mainland-cn" }, "kimi.com"))),
    h(
      "div",
      { class: "row" },
      item.ready
        ? h("button", { class: "btn", disabled: ui.busy, onclick: () => run(`out-${agent}`, async () => { await invoke("sign_out", { agent }); await refresh(); }) }, t("تسجيل خروج", "Sign out"))
        : h("button", { class: "btn primary", disabled: ui.busy || !item.installed, "data-testid": `connect-${agent}`, onclick: () => run(`in-${agent}`, () => connectNative(agent)) }, `${t("اربط", "Connect")} ${item.label}`),
      ui.busy === `in-${agent}` && h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel")),
      ui.busy === `in-${agent}` && ui.browserUrl && h("button", { class: "btn", onclick: () => openLink(ui.browserUrl) }, t("افتح صفحة تسجيل الدخول", "Open sign-in page"))
    )
  );
}

const KEY_LINKS = {
  zai: "https://z.ai/manage-apikey/apikey-list",
  minimax: "https://platform.minimax.io/user-center/basic-information/interface-key",
  deepseek: "https://platform.deepseek.com/api_keys",
  openrouter: "https://openrouter.ai/settings/keys",
};

const PLAN_NOTES = () => ({
  zai: t("الشغل بيتحسب على اشتراك GLM Coding Plan، وبيتنفّذ من خلال Claude Code لأن الاشتراك بيدعمه رسميًا. لو Claude Code مش موجود هننزّله.", "Work counts against your GLM Coding Plan. It runs through Claude Code, which the plan officially supports, and the app installs it if it is missing."),
  minimax: t("الشغل بيتحسب على اشتراك MiniMax. استخدم مفتاح الاشتراك (M Plan)، مش مفتاح الدفع بالاستهلاك. بيتنفّذ من خلال Claude Code، ولو مش موجود هننزّله.", "Work counts against your MiniMax plan. Use the plan's own key (M Plan), not a pay-per-use key. It runs through Claude Code, and the app installs it if it is missing."),
});

function apiForm(agent) {
  const item = service(agent);
  const form = (ui.apiForm[agent] ||= { model: item.model || "", key: "", endpoint: item.endpoint || "", limit: item.dailyRequestLimit, query: "", oauth: false });
  const models = ui.models[agent] || [];
  const custom = ["anthropicAPI", "openAIAPI"].includes(agent);
  const query = form.query.toLowerCase();
  const shown = models.filter((model) => model.toLowerCase().includes(query)).slice(0, 80);
  // A new GLM or MiniMax connection starts on the user's plan. A saved one keeps its choice.
  if (item.planAvailable && form.plan === undefined) {
    form.plan = item.configured ? item.subscription : true;
    if (!item.configured) form.model = item.planModel;
  }
  const save = async () => {
    await invoke("save_assistant", { input: { agent, model: form.model, endpoint: custom ? form.endpoint : null, key: form.key || null, usePendingOpenrouter: form.oauth, dailyRequestLimit: form.limit, subscription: item.planAvailable ? form.plan : null } });
    // A plan runs on Claude Code, so the app fetches it when this computer has none.
    if (form.plan) await invoke("prepare_service", { agent });
  };
  return h(
    "div",
    { class: "stack" },
    statusLine(agent),
    item.planAvailable &&
      segmented([["plan", t("اشتراكي", "My subscription")], ["metered", t("بالاستهلاك (مدفوع)", "Pay per use")]], form.plan ? "plan" : "metered", (value) => {
        form.plan = value === "plan";
        form.model = form.plan === item.subscription && item.configured ? item.model : form.plan ? item.planModel : item.meteredModel;
        delete ui.models[agent];
        render();
      }, ui.busy),
    h("p", { class: "muted small" }, form.plan ? PLAN_NOTES()[agent] : BILLING()[item.billing === "subscription" ? "provider_account" : item.billing]),
    agent === "openrouter" &&
      h(
        "div",
        { class: "row" },
        h("button", { class: "btn primary", disabled: ui.busy, "data-testid": "openrouter-browser", onclick: () => run("openrouter", async () => { await invoke("openrouter_sign_in"); form.oauth = true; ui.models[agent] = await invoke("list_models", { agent }); toast(t("التفويض وصل. اختار الموديل واحفظ.", "Authorized. Choose a model and save.")); }) }, t("اربط من المتصفح", "Connect in browser")),
        ui.busy === "openrouter" && h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel")),
        form.oauth && h("span", { class: "badge good" }, t("التفويض جاهز", "Authorization ready"))
      ),
    !item.local && !form.oauth && h("label", { class: "field" }, t("مفتاح الخدمة", "Service key"), h("input", { type: "password", autocomplete: "off", dir: "ltr", placeholder: item.configured ? t("محفوظ في مخزن النظام", "Saved in the system store") : "", oninput: (event) => { form.key = event.target.value; } })),
    KEY_LINKS[agent] && !form.oauth && h("button", { class: "btn", style: "align-self:flex-start", onclick: () => openLink(KEY_LINKS[agent]) }, t("هات مفتاح من الموقع الرسمي", "Get a key from the official site")),
    custom && h("label", { class: "field" }, t("عنوان الخدمة", "Endpoint"), h("input", { type: "text", dir: "ltr", value: form.endpoint, oninput: (event) => { form.endpoint = event.target.value; } })),
    h("label", { class: "field" }, t("الموديل", "Model"), h("input", { type: "text", dir: "ltr", value: form.model, "data-testid": `model-${agent}`, oninput: (event) => { form.model = event.target.value; } })),
    !form.plan && !item.local && h("label", { class: "field" }, t("حد طلبات الموديل في اليوم (1–10000)", "Daily model request limit (1–10000)"), h("input", { type: "number", min: 1, max: 10000, value: form.limit, "data-testid": `limit-${agent}`, oninput: (event) => { form.limit = Number(event.target.value); } })),
    h(
      "div",
      { class: "row" },
      !form.plan && h("button", { class: "btn", disabled: ui.busy, onclick: () => run(`models-${agent}`, async () => { ui.models[agent] = await invoke("list_models", { agent, key: form.key || null, endpoint: custom ? form.endpoint : null }); if (!ui.models[agent].length) toast(t("مفيش موديلات متاحة.", "No models were listed.")); }) }, t("هات قائمة الموديلات", "Load models")),
      h("button", { class: "btn primary", disabled: ui.busy, "data-testid": `save-${agent}`, onclick: () => run(`save-${agent}`, async () => { await save(); delete ui.reasons[agent]; form.key = ""; form.oauth = false; await refresh(); toast(t("اتحفظ.", "Saved.")); }) }, t("احفظ", "Save")),
      h("button", { class: "btn", disabled: ui.busy, title: form.plan ? t("بيبعت طلب حقيقي من اشتراكك.", "Sends one real request on your plan.") : t("بيبعت طلب حقيقي ممكن يتحسب عليك.", "Sends one real request, which may be billed."), onclick: () => run(`test-${agent}`, async () => { await save(); await refresh(); const reply = await invoke("test_assistant", { agent }); toast(t(`الرد: ${reply}`, `Reply: ${reply}`)); }) }, form.plan ? t("احفظ وجرّب", "Save & test") : t("احفظ وجرّب (طلب مدفوع)", "Save & test (paid request)"))
    ),
    models.length > 0 &&
      h(
        "div",
        { class: "stack" },
        h("input", { type: "search", dir: "ltr", value: form.query, placeholder: t("دوّر على موديل", "Search models"), "aria-label": t("دوّر على موديل", "Search models"), "data-testid": `search-models-${agent}`, oninput: (event) => { form.query = event.target.value; render(); } }),
        h("select", { size: 6, dir: "ltr", "aria-label": t("اختار موديل", "Choose a model"), onchange: (event) => { form.model = event.target.value; render(); } }, shown.map((model) => h("option", { value: model, selected: model === form.model }, model))),
        agent === "openrouter" && h("p", { class: "muted small" }, t("بنعرض الموديلات النصية اللي بتدعم الأدوات بس. الطلبات بتستخدم رصيدك على OpenRouter ومن غير تحويل تلقائي لمزوّد تاني.", "Only text models that support tools are shown. Requests use your OpenRouter credits, with provider fallback turned off."))
      )
  );
}

function connectionList(agents) {
  return agents.map((agent) => h("div", { class: "card" }, service(agent).native ? nativeControls(agent) : apiForm(agent)));
}

/* ---------- Onboarding ---------- */

// The primary can join as soon as its own tool is there. Anyone still missing is
// listed on Home, where they can be fixed later.
function teamReady() {
  return Boolean(ui.draft && service(ui.draft.primary).installed);
}

function missingSupporters(team) {
  return [team.advisor, ...team.workers].filter((agent) => agent && !service(agent).ready);
}

function onboarding() {
  const editing = ui.data.state.onboardingVersion != null;
  const team = ui.draft;
  const natives = team ? [...new Set([team.primary, team.advisor, ...team.workers].filter((agent) => agent && service(agent).native))] : [];
  const supporters = team ? [team.advisor, ...team.workers].filter(Boolean) : [];
  const steps = [
    () => [
      h("img", { class: "onboard-art", src: "assets/crew-home-v2.png", alt: "" }),
      h("ul", { class: "steps" }, h("li", {}, t("اختار الأساسي والمستشار والفواعلي", "Choose your primary, advisor, and workers")), h("li", {}, t("سجّل الدخول في المتصفح", "Sign in using your browser")), h("li", {}, t("وصّل الفريق وارجع لتطبيق أجنتك", "Connect the team and return to your agent app"))),
      h("p", { class: "muted small" }, t("الفواعلي هيجهّز الربط بنفسه. كل خدمة هتطلب منك تسجيل الدخول في صفحتها الرسمية أو مفتاحك. بيانات الدخول الخاصة بالفواعلي بتتحفظ بشكل مستقل.", "Fawaly handles the setup. Each service asks you to sign in on its official page or use your own key. Fawaly keeps its service sign-ins separate.")),
    ],
    () => [teamEditor()],
    () => [
      h("h2", {}, t("اختار الخدمات اللي هتستخدمها", "Choose the services you want")),
      natives.map((agent) => statusLine(agent)),
      h("p", { class: "muted small" }, t("لو خدمة ناقصة، هننزّل نسختها الرسمية ونتحقق من بصمتها. التجهيز جوّه حسابك على الجهاز ومش محتاج صلاحيات مدير.", "Missing services are downloaded from their official source and checked against their published checksum. Setup stays in your account and does not need administrator rights.")),
    ],
    () => [
      h("h2", {}, t("اربط حسابات فريقك", "Connect your team's accounts")),
      h("p", { class: "muted" }, t("الأساسي هيستخدم حسابه في تطبيقه المعتاد. اربط هنا المستشار والفواعلي اللي اخترتهم.", "Your primary uses its account in its usual app. Connect your chosen advisor and workers here.")),
      connectionList(supporters),
    ],
    () => [
      h("h2", {}, t("فريقك جاهز للربط", "Your team is ready to connect")),
      h("div", {}, h("strong", {}, `${t("الأساسي", "Primary")} · ${label(team.primary)}`)),
      supporters.map((agent) => statusLine(agent)),
      team && missingSupporters(team).length > 0 && h("div", { class: "notice" }, t("اللي مش جاهز هيستنى. هنوصّل الفريق دلوقتي، وتقدر تكمّل الباقي من الصفحة الرئيسية.", "Anyone not ready can wait. The team connects now, and you can finish the rest from Home.")),
      h("p", { class: "muted" }, t(`هنوصّل الفريق بإعدادات ${label(team.primary)}. بعد الربط افتح محادثة جديدة في تطبيق أجنتك، ولو الفريق ما ظهرش أعد فتح التطبيق. الأجنت ممكن يطلب موافقتك على استخدام الفريق.`, `We'll connect the team in ${label(team.primary)}'s settings. Start a new chat afterward. If the team does not appear, reopen your agent app. Your agent may ask you to approve team tools.`)),
      ui.issue && h("div", { class: "notice" }, ui.issue),
    ],
  ];

  const next = {
    0: [t("ابدأ الإعداد", "Start setup"), () => { ui.draft = ui.draft || suggestedTeam(); ui.step = 1; render(); }],
    1: [
      t("جهّز الفريق", "Prepare team"),
      () =>
        run("save-team", async () => {
          // An edit stays a draft until step 5, so that Cancel really cancels.
          if (editing) {
            await invoke("check_team", { team: ui.draft });
          } else {
            await invoke("save_team", { team: ui.draft, mode: ui.draft.advisor ? ui.mode : "off" });
            await refresh();
          }
          ui.step = 2;
        }),
    ],
    2: [t("جهّز الخدمات", "Prepare services"), () => run("prepare", async () => { await prepareServices(natives); if (service(team.primary).installed) ui.step = 3; else throw t(`${label(team.primary)} ما اتجهزش: ${ui.reasons[team.primary] ?? ""}`, `${label(team.primary)} could not be prepared: ${ui.reasons[team.primary] ?? ""}`); })],
    3: [t("التالي", "Continue"), () => { ui.step = 4; render(); }],
    4: [
      `${t("وصّل الفريق بـ", "Connect team to ")}${team ? label(team.primary) : ""}`,
      () =>
        run("connect", async () => {
          ui.issue = null;
          let stillConnected;
          try {
            stillConnected = await invoke("commit_team", { team: ui.draft, mode: ui.draft.advisor ? ui.mode : "off" });
          } catch (error) {
            ui.issue = problem(error);
            return;
          }
          await invoke("finish_onboarding");
          await refresh();
          ui.rulesForm = null;
          ui.draft = null;
          ui.step = 0;
          goto("home");
          toast(
            stillConnected
              ? t(`الفريق اتوصّل، بس الربط القديم في ${label(stillConnected)} ما اتشالش. شيل fawaly_team من إعدادات MCP بتاعته.`, `Team connected, but the old connection in ${label(stillConnected)} could not be removed. Remove fawaly_team from its MCP settings.`)
              : t("الفريق اتوصّل. افتح محادثة جديدة في أجنتك.", "Team connected. Start a new chat in your agent.")
          );
        }),
      !team || !teamReady(),
    ],
  };
  const [text, action, blocked] = next[ui.step];
  const canExit = editing || ui.step > 0;
  return h(
    "div",
    { class: "onboard" },
    h(
      "div",
      { class: "row between" },
      h("div", {}, h("h1", {}, editing ? t("عدّل فريقك", "Edit your team") : t("أهلًا بيك في الفواعلي", "Welcome to Fawaly")), h("p", { class: "muted" }, t("جهّز فريقك، وكمّل شغلك مع أجنتك الأساسي.", "Set up your team and keep working with your primary agent."))),
      h("div", { class: "row" }, h("span", { class: "muted small", dir: "ltr" }, `${ui.step + 1} / 5`), languageButton())
    ),
    h("div", { class: "progress", role: "progressbar", "aria-valuemin": "1", "aria-valuemax": "5", "aria-valuenow": String(ui.step + 1) }, h("span", { style: `width:${((ui.step + 1) / 5) * 100}%` })),
    h("div", { class: "onboard-scroll" }, steps[ui.step]()),
    h(
      "div",
      { class: "row between" },
      h(
        "div",
        { class: "row" },
        ui.busy ? busyRow(t("لحظات…", "Working…")) : ui.step > 0 && h("button", { class: "btn", onclick: () => { ui.step -= 1; render(); } }, t("رجوع", "Back")),
        ui.busy && h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel"))
      ),
      h(
        "div",
        { class: "row" },
        canExit && !ui.busy && h("button", { class: "btn", "data-testid": "skip-setup", onclick: () => run("finish", async () => { await invoke("finish_onboarding"); await refresh(); ui.draft = null; ui.step = 0; ui.page = "home"; }) }, editing ? t("إلغاء التعديل", "Cancel changes") : t("كمّل الإعداد بعدين", "Finish setup later")),
        h("button", { class: "btn primary", disabled: Boolean(ui.busy) || blocked, onclick: action, "data-testid": "next" }, text)
      )
    )
  );
}

/* ---------- Pages ---------- */

const PAGES = () => [
  ["home", "home", t("الرئيسية", "Home")],
  ["connection", "plug", t("ربط الوكيل الرئيسي", "Primary connection")],
  ["rules", "rules", t("قواعد التفويض", "Delegation rules")],
  ["advisor", "chat", t("المستشار", "Advisor")],
  ["assistants", "case", t("المساعدون والاشتراكات", "Assistants & plans")],
  ["skills", "spark", "Skills"],
  ["daily", "paper", t("أخبار المطوّرين", "Developer Daily"), true],
  ["tasks", "list", t("المهام والمراجعات", "Tasks & reviews")],
  ["usage", "gauge", t("الاستخدام والحدود", "Usage & limits")],
  ["settings", "gear", t("الإعدادات", "Settings")],
];

const DESCRIPTIONS = () => ({
  connection: t("ربط الفريق بـCodex أو Claude Code", "Connect the team to Codex or Claude Code"),
  rules: t("Worker order and advisor policy", "Worker order and advisor policy"),
  advisor: t("Independent advice, primary decision", "Independent advice, primary decision"),
  assistants: t("الحسابات والمفاتيح والموديلات", "Accounts, keys and models"),
  skills: t("عِدّة وذاكرة لفريقك", "Tools and memory for your crew"),
  daily: t("Fresh tools and agent news. Original sources, practical next steps.", "Fresh tools and agent news. Original sources, practical next steps."),
});

function goto(page) {
  ui.page = page;
  if (["home", "tasks", "advisor", "usage"].includes(page)) loadActivity();
  if (page === "connection" || page === "home") loadLink();
  if (page === "home") loadHealth();
  if (page === "skills") loadSkills();
  if (page === "daily") loadDaily(false);
  render();
}

async function loadActivity() {
  try {
    ui.activity = await invoke("activity");
    render();
  } catch (error) {
    report(error);
  }
}

// Redraws only when something changed, so reading and typing are left in peace.
async function refreshActivity() {
  try {
    const latest = await invoke("activity");
    if (JSON.stringify(latest) === JSON.stringify(ui.activity)) return;
    ui.activity = latest;
    render();
  } catch {
    // The next look may work, and a page the user is reading should not report it.
  }
}

async function loadLink() {
  try {
    ui.link = await invoke("connection_status");
    render();
  } catch {
    ui.link = { linked: false, unreadable: true };
    render();
  }
}

function statusLabel(status) {
  return (
    { running: t("شغّال", "Running"), completed: t("خلصت", "Completed"), needs_handoff: t("محتاج مراجعة الأساسي", "Needs primary review"), cancelled: t("اتلغت", "Cancelled"), reviewed: t("اتراجعت واتقبلت", "Reviewed and accepted"), changes_requested: t("محتاجة تعديل", "Changes requested"), rejected: t("مرفوضة بعد المراجعة", "Rejected after review"), interrupted: t("اتقطعت قبل ما تخلص", "Interrupted") }[status] || t("ما اكتملتش", "Failed")
  );
}

function confinementLabel(value) {
  return (
    {
      app_enforced: t("الملفات من أدوات التطبيق فقط", "Files through the app's tools only"),
      landlock_git_monitored: t("محصور جوّه المشروع، و.git تحت المراقبة", "Limited to the project; .git monitored"),
      tool_level: t("محدود بإعدادات الأداة، مش النظام", "Limited by the tool's settings, not the OS"),
      unconfined_by_choice: t("من غير حدود (باختيارك)", "No boundary (your choice)"),
      no_project_access: t("نصي بس، من غير وصول للمشروع", "Text only, no project access"),
    }[value] || value
  );
}

/** What changed on disk, because a worker can say it finished without changing anything. */
function changedFiles(job) {
  const total = job.changedFileCount;
  if (total == null) return null;
  if (!total) return h("div", { class: "notice" }, t("المساعد ده ما غيّرش أي ملف في المشروع.", "This worker did not change any project file."));
  const hidden = total - job.changedFiles.length;
  return h("div", { class: "stack" }, h("strong", {}, `${t("الملفات اللي اتغيّرت", "Changed files")}: ${total}`), h("div", { class: "pre ltr", dir: "ltr" }, job.changedFiles.join("\n") + (hidden > 0 ? `\n… +${hidden}` : "")));
}

function jobCard(job) {
  const review = job.reviews?.[job.reviews.length - 1];
  return disclosure(
    `job-${job.id}`,
    { class: "card" },
    false,
    h("summary", {}, job.title),
    h("div", { class: "row" }, h("span", { class: "muted small" }, label(job.worker)), h("span", { class: `badge ${job.status === "reviewed" ? "good" : ""}` }, statusLabel(job.status)), job.confinement && h("span", { class: "badge" }, confinementLabel(job.confinement))),
    job.status === "running" && h("button", { class: "btn danger", style: "align-self:flex-start", "data-testid": `stop-${job.id}`, onclick: () => run("stop", async () => { await invoke("stop_job", { id: job.id }); toast(t("طلبنا منه يقف. راجع أي تعديل ناقص.", "Asked it to stop. Check for partial edits.")); await loadActivity(); }) }, t("وقّف المهمة", "Stop this task")),
    changedFiles(job),
    job.gitChanges?.length > 0 && h("div", { class: "notice" }, t("اتغيّرت ملفات جوّه .git أثناء المهمة. راجعها.", "Files inside .git changed during this job. Please review them."), h("div", { class: "pre ltr", dir: "ltr" }, job.gitChanges.join("\n"))),
    job.gitScanIncomplete && h("div", { class: "notice" }, t("المشروع كبير قوي ومقدرناش نفحص كل ملفات .git. راجع .git/config و.git/hooks بنفسك.", "This project is too large to check every .git file. Please inspect .git/config and .git/hooks yourself.")),
    job.result && h("div", { class: "pre", dir: "auto" }, job.reviews?.length ? job.result : problem(job.result)),
    review && h("div", { class: "stack" }, h("strong", {}, `${t("مراجعة الأساسي", "Primary review")} · ${label(review.primary)}${review.score ? ` · ${review.score}/5` : ""}`), h("p", {}, review.summary), h("p", { class: "muted small" }, review.verification))
  );
}

function issueText(issue) {
  const name = issue.agent ? label(issue.agent) : "";
  return {
    tool_missing: t(`${name} مش متسطّب أو مش بيفتح. هنسطّبه.`, `${name} is missing or does not start. The app will install it.`),
    launcher_missing: t("ملف تشغيل الفريق ناقص. هنرجّعه.", "The team's launcher is missing. The app will restore it."),
    not_connected: t(`الفريق مش متوصل بـ${name}.`, `The team is not connected to ${name}.`),
    connected_elsewhere: t(`${name} عنده ربط باسم fawaly_team من مكان تاني. راجعه في إعدادات MCP.`, `${name} has a fawaly_team connection that belongs to something else. Review it in its MCP settings.`),
    settings_unreadable: t(`إعدادات ${name} ما اتقرتش. افتح ${name} وراجع ملف إعداداته.`, `${name}'s settings could not be read. Open ${name} and check its settings file.`),
    delegation_not_enforced: t("Claude Code متوصل، بس لسه يقدر يتخطّى الفريق.", "Claude Code is connected but can still skip the team."),
    sign_in_needed: t(`${name} محتاج تسجيل دخول.`, `${name} needs you to sign in.`),
    key_needed: t(`${name} محتاج مفتاحك.`, `${name} needs your key.`),
    key_unreadable: t(`مفتاح ${name} محفوظ بس النظام مش سامح نقراه. احفظه تاني.`, `${name}'s key is saved, but the system will not let the app read it. Save it again.`),
    assistant_paused: t(`${name} متوقف.`, `${name} is paused.`),
    no_project: t("لسه ما وافقتش على فولدر مشروع، فالعمال مش هيقدروا يعدّلوا ملفات.", "No project folder is approved yet, so workers cannot edit files."),
    no_workers: t("فريقك مفيهوش فواعلي، فمفيش شغل هيتوزّع. ضيف واحد على الأقل.", "Your team has no workers, so no work will be handed over. Add at least one."),
    primary_missing: t(`ما لقيناش ${name} على الجهاز. ده البرنامج اللي هتكتب فيه شغلك. نزّله وسجّل دخولك، وارجع هنا.`, `${name} was not found on this computer. It is where you write your requests. Install it, sign in, and come back.`),
    primary_signed_out: t(`أمر ${name} في الـTerminal محتاج تسجيل دخول. لو بتستخدم تطبيق سطح المكتب بس، دخوله منفصل وتقدر تتخطّى دي.`, `The ${name} command in the terminal needs you to sign in. If you only use the desktop app, it has its own sign-in and you can skip this.`),
  }[issue.problem];
}

const issueKey = (issue) => `${issue.problem}:${issue.agent ?? ""}`;

function healthCard() {
  if (!ui.health) return null;
  if (ui.repairing) return h("div", { class: "notice" }, busyRow(ui.repairing), h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel")));
  const again = h("button", { class: "btn", disabled: ui.busy, "data-testid": "check-system", onclick: () => run("health", loadHealth) }, t("فحص جاهزية النظام", "Check the system"));
  if (!ui.health.length) return h("div", { class: "card" }, h("div", { class: "row" }, h("span", { class: "badge good grow", "data-testid": "team-healthy" }, t("الفريق جاهز ومتوصل", "The team is ready and connected")), again));
  const automatic = ui.health.some((issue) => issue.automatic);
  const page = (issue) => (issue.problem === "no_project" ? "connection" : ["sign_in_needed", "key_needed", "key_unreadable", "assistant_paused"].includes(issue.problem) ? "assistants" : null);
  const action = (issue) => {
    if (issue.problem === "no_workers") return [t("عدّل الفريق", "Edit team"), startEdit];
    if (issue.problem === "primary_missing") return [t("نزّله", "Get it"), () => openLink(issue.agent === "codex" ? "https://openai.com/codex/" : "https://claude.com/download")];
    if (issue.problem === "primary_signed_out") return [t("سجّل دخول", "Sign in"), () => run("primary-in", async () => { await invoke("sign_in_primary"); await loadHealth(); })];
    return page(issue) && [t("كمّلها", "Finish"), () => goto(page(issue))];
  };
  return h(
    "div",
    { class: "notice", "data-testid": "team-health" },
    h("strong", {}, t("فيه حاجات ناقصة عشان الفريق يشتغل", "The team needs a few things before it can work")),
    ui.health.map((issue) => h("div", { class: "status-line" }, h("span", {}, issueText(issue)), action(issue) && h("button", { class: "btn", disabled: ui.busy, "data-testid": `fix-${issue.problem}`, onclick: action(issue)[1] }, action(issue)[0]))),
    ui.busy === "primary-in" && h("div", { class: "row" }, busyRow(t("كمّل تسجيل الدخول في المتصفح", "Complete sign-in in your browser")), ui.browserUrl && h("button", { class: "btn", onclick: () => openLink(ui.browserUrl) }, t("افتح صفحة تسجيل الدخول", "Open sign-in page")), h("button", { class: "btn", onclick: () => invoke("cancel_operation") }, t("إلغاء", "Cancel"))),
    ui.failures.map((failure) => h("p", { class: "small" }, failure.agent && `${label(failure.agent)}: `, h("bdi", {}, problem(failure.message)))),
    h("div", { class: "row" }, automatic && h("button", { class: "btn primary", disabled: ui.busy, "data-testid": "fix-everything", onclick: () => repairTeam(false) }, t("صلّح كل حاجة", "Fix everything")), again)
  );
}

// Answers the question a user cannot see from a chat: is work being handed over?
function pulseCard() {
  const pulse = ui.activity?.pulse;
  if (!pulse || ui.data.state.team?.primary !== "claude" || !ui.link?.linked) return null;
  const seen = pulse.lastSeen && new Date(pulse.lastSeen);
  const [tone, badge] = !seen
    ? ["warn", t("Claude Code لسه ما استلمش الأوامر", "Claude Code has not picked up the team yet")]
    : pulse.delegated
      ? ["good", t("الشغل بيتوزّع", "Work is being handed over")]
      : pulse.directEdits
        ? ["bad", t("الشغل مش بيتوزّع", "Work is not being handed over")]
        : ["", t("Claude Code متوصل ومستني أول شغل", "Claude Code is connected, waiting for its first work")];
  return h(
    "div",
    { class: "card", "data-testid": "team-pulse" },
    h("div", { class: "row" }, h("h2", { class: "grow" }, t("الشغل بيتوزّع؟", "Is work being handed over?")), h("span", { class: `badge ${tone}` }, badge)),
    seen
      ? [
          h("div", { class: "status-line" }, h("span", {}, t("مهام راحت للعمال آخر ٧ أيام", "Tasks given to workers in the past 7 days")), h("strong", {}, String(pulse.delegated))),
          h("div", { class: "status-line" }, h("span", {}, t("تعديلات عملها Claude بنفسه", "Edits Claude made itself")), h("strong", {}, String(pulse.directEdits))),
          h("p", { class: "muted small" }, `${t("آخر مرة Claude Code اشتغل مع الفريق", "Claude Code last worked with the team")}: ${seen.toLocaleString(ui.arabic ? "ar-EG" : "en-US", { dateStyle: "medium", timeStyle: "short" })}`),
        ]
      : h("p", {}, t("اقفل المحادثة المفتوحة وافتح محادثة جديدة في Claude Code. لازم تشوف أول سطر فيها: «الفواعلي شغّال».", "Close the open chat and start a new one in Claude Code. It should begin with “Sudo Interns is on”."))
  );
}

async function loadHealth() {
  if (!ui.data.state.team || ui.repairing) return;
  try {
    ui.health = await invoke("team_health");
  } catch {
    ui.health = null;
  }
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
    report(error);
  } finally {
    ui.repairing = null;
    await refresh();
    loadLink();
    render();
  }
}

function home() {
  const team = ui.data.state.team;
  const jobs = ui.activity?.jobs ?? [];
  const links = ["connection", "assistants", "rules", "advisor", "skills", "daily"];
  const names = Object.fromEntries(PAGES().map(([id, iconName, title]) => [id, [iconName, title]]));
  const description = DESCRIPTIONS();
  return [
    header(t("Your agent plans. Fawaly executes.", "Your agent plans. Fawaly executes."), t("Set up your team, follow its work, and keep chatting with your primary agent.", "Set up your team, follow its work, and keep chatting with your primary agent."), "crew-home-v2"),
    !team && h("div", { class: "notice" }, t("لسه ما اخترتش فريق.", "You have not chosen a team yet."), " ", h("button", { class: "btn", onclick: startEdit }, t("جهّز فريقك", "Set up your team"))),
    team && healthCard(),
    team && pulseCard(),
    h("div", { class: "grid" }, links.map((id) => h("button", { class: "card link-card", onclick: () => goto(id) }, icon(names[id][0]), h("div", { class: "grow" }, h("strong", {}, names[id][1]), h("div", { class: "muted small" }, description[id]))))),
    h("div", { class: "card" }, h("h2", {}, t("النشاط والمراجعة", "Activity & review")), jobs.length ? jobs.slice(0, 3).map(jobCard) : h("p", { class: "muted" }, t("The ledger is empty", "The ledger is empty"))),
  ];
}

function startEdit() {
  const team = ui.data.state.team;
  ui.draft = team ? structuredClone(team) : suggestedTeam();
  ui.mode = ui.data.state.advisors.mode === "on_request" && !team ? "important" : ui.data.state.advisors.mode;
  ui.step = 1;
  ui.page = "edit";
  render();
}

function connection() {
  const team = ui.data.state.team;
  const project = ui.data.state.projectDirectory;
  return [
    header(t("ربط الوكيل الرئيسي", "Primary connection"), t("كمّل شغلك في تطبيقك المعتاد. الفريق بيتوصل عن طريق MCP.", "Keep working in your usual app. The team joins through MCP."), "crew-connection-v2"),
    h(
      "div",
      { class: "card" },
      h("h2", {}, team ? label(team.primary) : t("لسه مفيش فريق", "No team yet")),
      ui.link && h("span", { class: `badge ${ui.link.linked ? "good" : "warn"}`, style: "align-self:flex-start" }, ui.link.linked ? t("متوصل", "Connected") : t("مش متوصل", "Not connected")),
      h(
        "div",
        { class: "row" },
        h("button", { class: "btn", onclick: startEdit }, t("عدّل الفريق", "Edit team")),
        team && h("button", { class: "btn primary", disabled: ui.busy, "data-testid": "reconnect", onclick: () => run("connect", async () => { await invoke("connect_team"); await loadLink(); toast(t("اتوصّل.", "Connected.")); }) }, t("وصّل الفريق", "Connect team")),
        team && ui.link?.linked && h("button", { class: "btn", disabled: ui.busy, onclick: () => run("disconnect", async () => { await invoke("disconnect_team"); await loadLink(); }) }, t("افصل الفريق", "Disconnect team"))
      )
    ),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("مشروع مسموح للعمال", "Project the workers may edit")),
      h("p", { class: "muted" }, t("العمال يقدروا يعدّلوا في الفولدرات اللي بتوافق عليها هنا بس.", "Workers can edit only the folders you approve here.")),
      project ? h("code", { class: "ltr", dir: "ltr" }, project) : h("p", { class: "muted" }, t("مفيش مشروع متحدد.", "No project selected.")),
      h("div", { class: "row" }, h("button", { class: "btn primary", disabled: ui.busy, onclick: () => run("project", async () => { await invoke("choose_project"); await refresh(); }) }, t("اختار فولدر المشروع", "Choose project folder"))),
      ui.data.workspaces.length > 0 && h("div", { class: "stack" }, ui.data.workspaces.map((path) => h("div", { class: "status-line" }, h("code", { class: "ltr", dir: "ltr" }, path), h("button", { class: "btn danger", onclick: () => run("revoke", async () => { await invoke("revoke_project", { path }); await refresh(); }) }, t("إلغاء السماح", "Revoke")))))
    ),
  ];
}

function rules() {
  const state = ui.data.state;
  const team = state.team;
  const policy = state.delegationPolicy || { timeoutSeconds: 900, orders: {} };
  const form = (ui.rulesForm ||= {
    mode: state.advisors.mode,
    maxRounds: state.advisors.maxRounds,
    timeoutMinutes: state.advisors.timeoutMinutes,
    timeoutSeconds: policy.timeoutSeconds,
    orders: structuredClone(policy.orders),
    allowPaidFallback: state.allowPaidFallback,
    allowDirectEdits: state.allowDirectEdits,
    allowUnconfinedWindowsKimi: state.allowUnconfinedWindowsKimi,
    allowUnconfinedLinuxWorkers: state.allowUnconfinedLinuxWorkers,
  });
  const kinds = [["general", t("عام", "General")], ["code", t("كود", "Code")], ["research", t("بحث", "Research")], ["review", t("مراجعة", "Review")]];
  const orderRows = (kind) => {
    const order = form.orders[kind]?.length ? form.orders[kind] : [...(team?.workers ?? [])];
    return order.map((agent, index) =>
      h(
        "div",
        { class: "status-line" },
        h("span", {}, `${index + 1}. ${label(agent)}`),
        h(
          "div",
          { class: "row" },
          h("span", { class: "muted small" }, BILLING()[service(agent).billing]),
          h("button", { class: "btn", disabled: index === 0, "aria-label": t("لفوق", "Move up"), onclick: () => { const next = [...order]; [next[index - 1], next[index]] = [next[index], next[index - 1]]; form.orders[kind] = next; render(); } }, "↑")
        )
      )
    );
  };
  return [
    header(t("قواعد التفويض", "Delegation rules"), t("Worker order and advisor policy", "Worker order and advisor policy"), "crew-shift"),
    !team && h("div", { class: "notice" }, t("اختار فريقك الأول.", "Choose your team first.")),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("المستشار", "Advisor")),
      h("label", { class: "field" }, t("يتدخل", "Involvement"), h("select", { onchange: (event) => { form.mode = event.target.value; } }, [["important", t("قبل الخطط والقرارات المهمة", "Before plans and important decisions")], ["on_request", t("لما أطلب بس", "Only when I ask")], ["off", t("متوقف", "Paused")]].map(([value, text]) => h("option", { value, selected: form.mode === value }, text)))),
      h("label", { class: "field" }, t("أقصى عدد جولات (1–5)", "Maximum rounds (1–5)"), h("input", { type: "number", min: 1, max: 5, value: form.maxRounds, oninput: (event) => { form.maxRounds = Number(event.target.value); } })),
      h("label", { class: "field" }, t("مهلة المستشار بالدقايق (1–10)", "Advisor timeout in minutes (1–10)"), h("input", { type: "number", min: 1, max: 10, value: form.timeoutMinutes, oninput: (event) => { form.timeoutMinutes = Number(event.target.value); } }))
    ),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("ترتيب العمال", "Worker order")),
      h("label", { class: "field" }, t("مهلة العامل بالثواني (1–3600)", "Worker timeout in seconds (1–3600)"), h("input", { type: "number", min: 1, max: 3600, value: form.timeoutSeconds, oninput: (event) => { form.timeoutSeconds = Number(event.target.value); } })),
      team?.workers.length ? kinds.map(([kind, text]) => disclosure(`rules-${kind}`, {}, false, h("summary", {}, text), orderRows(kind))) : h("p", { class: "muted" }, t("مفيش عمال متعيّنين.", "No workers assigned."))
    ),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("الأذونات", "Permissions")),
      team?.primary === "claude" && h("label", { class: "check" }, h("input", { type: "checkbox", checked: !form.allowDirectEdits, "data-testid": "enforce-delegation", onchange: (event) => { form.allowDirectEdits = !event.target.checked; } }), t("خلّي Claude Code يوزّع الشغل قبل ما يعدّل بنفسه", "Make Claude Code delegate before it edits files itself")),
      team?.primary === "claude" && h("p", { class: "muted small" }, t("شغّال افتراضيًا في المشاريع اللي وافقت عليها. أول تعديل مباشر بيقف لحد ما يفوّض. ولو أصرّ يعدّل بنفسه، بيسألك الأول. الأوامر اللي بيشغّلها في الـTerminal مش داخلة في ده.", "On by default in projects you approved. Its first direct edit waits until it has delegated. If it tries again, you are asked first. Commands it runs in the terminal are not covered.")),
      h("label", { class: "check" }, h("input", { type: "checkbox", checked: form.allowPaidFallback, "data-testid": "paid-fallback", onchange: (event) => { form.allowPaidFallback = event.target.checked; } }), t("اسمح بعامل بالدفع حسب الاستخدام لو الاشتراكات مش متاحة", "Allow workers billed per use when your subscriptions are unavailable")),
      h("p", { class: "muted small" }, t("مقفول افتراضيًا. لما يكون مقفول، الطلب بيقف ويسألك بدل ما يتحسب عليك. الوكيل مش يقدر يفتحه بنفسه.", "Off by default. While it is off, the request stops and asks you instead of billing you. An agent cannot turn this on.")),
      ui.data.platform.os === "windows" && h("label", { class: "check" }, h("input", { type: "checkbox", checked: form.allowUnconfinedWindowsKimi, onchange: (event) => { form.allowUnconfinedWindowsKimi = event.target.checked; } }), t("اسمح لـKimi يعدّل المشروع على ويندوز من غير حدود مؤكدة", "Let Kimi edit projects on Windows without a verified boundary")),
      ui.data.platform.os === "linux" && h("label", { class: "check" }, h("input", { type: "checkbox", checked: form.allowUnconfinedLinuxWorkers, onchange: (event) => { form.allowUnconfinedLinuxWorkers = event.target.checked; } }), t("اسمح للعمال بالتعديل لو الكيرنل مفيهوش Landlock", "Let native workers edit projects when this kernel has no Landlock"))
    ),
    h("div", { class: "row" }, h("button", { class: "btn primary", disabled: ui.busy || !team, "data-testid": "save-rules", onclick: () => run("rules", async () => { await invoke("save_rules", { rules: form }); await refresh(); ui.rulesForm = null; toast(t("القواعد محفوظة.", "Rules saved.")); }) }, t("احفظ القواعد", "Save rules"))),
  ];
}

function advisorPage() {
  const consults = ui.activity?.consults ?? [];
  const team = ui.data.state.team;
  return [
    header(t("المستشار", "Advisor"), t("Independent advice, primary decision", "Independent advice, primary decision"), "crew-advisor-v2"),
    h("div", { class: "card" }, h("h2", {}, team?.advisor ? label(team.advisor) : t("مفيش مستشار", "No advisor")), h("p", { class: "muted" }, t("الأساسي بيستشير حسب سياستك من جوّه محادثتك. الاستشارات بتظهر هنا.", "Your primary consults according to your policy, from inside your chat. Consultations appear here."))),
    consults.length
      ? consults.map((record) =>
          disclosure(
            `consult-${record.id}`,
            { class: "card" },
            false,
            h("summary", {}, record.question),
            h("div", { class: "row" }, h("span", { class: "muted small" }, record.provider), h("span", { class: "badge" }, record.decision ?? record.status), record.confinement && h("span", { class: "badge" }, confinementLabel(record.confinement))),
            record.rounds.map((round) => h("div", { class: "pre" }, round.advice)),
            record.summary && h("p", {}, record.summary)
          )
        )
      : h("p", { class: "muted" }, t("No consultations yet.", "No consultations yet.")),
  ];
}

function assistants() {
  const natives = ui.data.services.filter((item) => item.native).map((item) => item.agent);
  const apis = ui.data.services.filter((item) => !item.native).map((item) => item.agent);
  return [
    header(t("المساعدون والاشتراكات", "Assistants & plans"), t("Your accounts", "Your accounts"), "crew-contractors"),
    h("h2", {}, t("الحسابات الرسمية", "Official accounts")),
    h("div", { class: "row" }, h("button", { class: "btn", disabled: ui.busy, onclick: () => run("prepare", () => prepareServices(natives.filter((agent) => !service(agent).installed))) }, t("جهّز الخدمات الناقصة", "Prepare missing services"))),
    connectionList(natives),
    h("h2", {}, t("مساعدين عبر API أو محليين", "API and local assistants")),
    apis.map((agent) => disclosure(`api-${agent}`, { class: "card" }, service(agent).configured, h("summary", {}, label(agent)), apiForm(agent), service(agent).configured && h("button", { class: "btn danger", style: "align-self:flex-start", onclick: () => run("remove", async () => { await invoke("remove_assistant", { agent }); delete ui.apiForm[agent]; await refresh(); }) }, t("احذف الخدمة ومفتاحها", "Remove service and key")))),
  ];
}

async function loadSkills() {
  try {
    ui.skills = await invoke("skills_list", { scope: ui.skillsScope, directory: ui.skillsScope === "project" ? ui.skillsDir || ui.data.state.projectDirectory : null });
    render();
  } catch (error) {
    report(error);
  }
}

function skillStatus(status) {
  return (
    { absent: [t("مش متثبت", "Not installed"), ""], installed: [t("متثبت", "Installed"), "good"], modified: [t("اتعدّل بعد التثبيت", "Changed since install"), "warn"], incomplete: [t("تثبيت ناقص", "Incomplete install"), "warn"], external: [t("موجود من مصدر تاني", "Already present from elsewhere"), "warn"], global: [t("موجودة في السكيلز العامة", "Detected in global skills"), ""] }[status] || [t("اختار مكان التثبيت", "Choose a destination"), ""]
  );
}

function skillsPage() {
  const directory = ui.skillsScope === "project" ? ui.skillsDir || ui.data.state.projectDirectory : null;
  const canInstall = ui.skillsScope === "allProjects" || directory;
  return [
    header("Skills", t("Project skills, memory and instruction templates, with credit and overlap checks before installation.", "Project skills, memory and instruction templates, with credit and overlap checks before installation."), "crew-skills-v2"),
    h(
      "div",
      { class: "card" },
      h("h3", {}, t("تثبيت في", "Install to")),
      segmented([["project", t("مشروع محدد", "A specific project")], ["allProjects", t("كل المشاريع", "All projects")]], ui.skillsScope, (value) => { ui.skillsScope = value; ui.skills = null; loadSkills(); render(); }),
      ui.skillsScope === "project" && h("div", { class: "row" }, directory ? h("code", { class: "ltr", dir: "ltr" }, directory) : h("span", { class: "muted" }, t("مفيش فولدر متحدد.", "No folder chosen.")), h("button", { class: "btn", disabled: ui.busy, onclick: () => run("folder", async () => { const picked = await invoke("pick_folder"); if (picked) { ui.skillsDir = picked; await loadSkills(); } }) }, t("اختار فولدر", "Choose folder")))
    ),
    !ui.skills && busyRow(t("لحظات…", "Working…")),
    (ui.skills ?? []).map((item) => {
      const [text, kind] = skillStatus(item.status);
      return h(
        "div",
        { class: "card" },
        h("div", { class: "row between" }, h("strong", {}, ui.arabic ? item.nameAR : item.name), h("span", { class: `badge ${kind}` }, text)),
        h("p", {}, ui.arabic ? item.descriptionAR : item.description),
        h("p", { class: "muted small" }, `${t("الكريدت", "Credit")}: ${item.author} · ${item.license} · ${item.stars.toLocaleString("en")} ★ (${item.checked})`),
        item.hasScripts && h("span", { class: "badge warn", style: "align-self:flex-start" }, item.hasHooks ? t("فيها سكربتات وHooks", "Includes scripts and hooks") : t("فيها سكربتات", "Includes scripts")),
        h(
          "div",
          { class: "row" },
          h("button", { class: "btn", onclick: () => openLink(item.sourceUrl) }, t("المصدر", "Source")),
          ["absent", "global", "incomplete"].includes(item.status) && h("button", { class: "btn primary", disabled: ui.busy || !canInstall, "data-testid": `preview-${item.id}`, onclick: () => run("preview", async () => { ui.modal = await invoke("skills_preview", { id: item.id, scope: ui.skillsScope, directory }); }) }, t("راجع وثبّت", "Review and install"))
        )
      );
    }),
  ];
}

function skillModal() {
  const plan = ui.modal;
  return h(
    "div",
    { class: "modal-back" },
    h(
      "div",
      { class: "modal", role: "dialog", "aria-modal": "true" },
      h("h2", {}, plan.name),
      h("p", { class: "muted small" }, `${t("الكريدت", "Credit")}: ${plan.author} · ${plan.license}`),
      h("p", {}, plan.scope === "allProjects" ? t("هيتثبت لكل مشاريعك المحلية.", "This installs for all your local projects.") : h("code", { class: "ltr", dir: "ltr" }, plan.destination)),
      plan.warnings.length > 0 && h("div", { class: "notice" }, plan.warnings.map((warning) => h("p", {}, warning))),
      plan.requirements.length > 0 && h("div", { class: "stack" }, h("strong", {}, t("متطلبات التشغيل", "Requirements")), plan.requirements.map((requirement) => h("p", { class: "muted small", dir: "auto" }, requirement))),
      disclosure("install-files", {}, false, h("summary", {}, `${t("الملفات", "Files")} (${plan.writes.length})`), h("div", { class: "pre ltr", dir: "ltr" }, plan.writes.join("\n"))),
      disclosure("install-preview", {}, false, h("summary", {}, t("معاينة", "Preview")), h("div", { class: "pre ltr", dir: "ltr" }, plan.preview)),
      h("p", { class: "muted small" }, t("تعليماتك الحالية بتفضل زي ما هي، والجديد بيتضاف في قسم منفصل.", "Your existing instructions stay as they are; new text goes in a separate section.")),
      plan.warnings.length > 0 && h("label", { class: "check" }, h("input", { type: "checkbox", checked: plan.acknowledged, "data-testid": "acknowledge-install", onchange: (event) => { plan.acknowledged = event.target.checked; render(); } }), t("راجعت التداخلات ومتطلبات التشغيل", "I reviewed overlaps and execution requirements")),
      h("div", { class: "row" }, h("button", { class: "btn primary", disabled: ui.busy || (plan.warnings.length > 0 && !plan.acknowledged), "data-testid": "confirm-install", onclick: () => run("install", async () => { await invoke("skills_install", { id: plan.id }); ui.modal = null; await loadSkills(); toast(t("اتثبت.", "Installed.")); }) }, t("ثبّت", "Install")), h("button", { class: "btn", onclick: () => { ui.modal = null; render(); } }, t("إلغاء", "Cancel")))
    )
  );
}

async function loadDaily(force) {
  try {
    ui.daily = await invoke("daily_load", { refresh: force });
    render();
  } catch (error) {
    report(error);
  }
}

function dailyPage() {
  const data = ui.daily;
  const reading = data?.reading ?? { saved: [], read: [], bookmarks: [] };
  const issues = data?.issues ?? {};
  // Saved articles stay here after they leave the 14-day news window.
  const articles = ui.dailyFilter === "saved" ? reading.bookmarks : (data?.snapshot.articles ?? []).filter((article) => ui.dailyFilter === "all" || article.topic === ui.dailyFilter);
  const topics = { models: t("النماذج والأبحاث", "Models & research"), coding: t("أدوات البرمجة", "Coding tools"), agents: t("الوكلاء والاستخدام العملي", "Agents & practice") };
  return [
    header(t("أخبار المطوّرين", "Developer Daily"), t("Fresh tools and agent news. Original sources, practical next steps.", "Fresh tools and agent news. Original sources, practical next steps."), "crew-daily-v2"),
    h("div", { class: "row between" }, segmented([["all", t("الكل", "All")], ...Object.entries(topics), ["saved", t("المحفوظ", "Saved")]], ui.dailyFilter, (value) => { ui.dailyFilter = value; render(); }), h("button", { class: "btn", disabled: ui.busy, onclick: () => run("daily", () => loadDaily(true)) }, t("حدّث", "Refresh"))),
    data?.snapshot.failures.length > 0 && h("div", { class: "notice" }, t("بعض المصادر مش متاحة دلوقتي.", "Some sources are unavailable right now.")),
    issues.cache && h("div", { class: "notice" }, t("الأخبار المتخزنة ما اتقرتش، فجبنا نسخة جديدة.", "The saved news could not be read, so a fresh copy was fetched.")),
    issues.save && h("div", { class: "notice" }, t("الأخبار دي ظاهرة بس ما اتحفظتش على الجهاز.", "These headlines could not be saved on this computer.")),
    issues.reading && h("div", { class: "notice" }, t("قايمة المحفوظات ما اتقرتش، فالحفظ متوقف دلوقتي.", "Your saved list could not be read, so saving is off for now.")),
    !data && busyRow(t("لحظات…", "Working…")),
    data && articles.length === 0 && h("p", { class: "muted" }, t("No headlines to show", "No headlines to show")),
    articles.map((article) => {
      const saved = reading.saved.includes(article.url);
      return h(
        "div",
        { class: "card" },
        h("strong", { dir: "auto" }, article.title),
        h("p", { class: "muted small" }, `${data.sources[article.sourceId] ?? ""} · ${new Date(article.published).toLocaleDateString(ui.arabic ? "ar-EG" : "en-US")} · ${topics[article.topic]}`),
        h(
          "div",
          { class: "row" },
          h("button", { class: "btn", onclick: () => { openLink(article.url); if (!issues.reading) invoke("daily_mark", { article, read: true }).then((value) => { data.reading = value; render(); }).catch(report); } }, t("اقرأ المصدر", "Read source")),
          h("button", { class: "btn", disabled: issues.reading, onclick: () => invoke("daily_mark", { article, saved: !saved }).then((value) => { data.reading = value; render(); }).catch(report) }, saved ? t("Saved for later", "Saved for later") : t("Save for later", "Save for later")),
          h("button", { class: "btn primary", onclick: async () => { const brief = await invoke("daily_brief", { article, arabic: ui.arabic }); toast((await copy(brief)) ? t("Brief copied", "Brief copied") : t("النسخ ما نجحش.", "Could not copy.")); } }, t("Prepare a team task", "Prepare a team task"))
        )
      );
    }),
  ];
}

function tasks() {
  const query = ui.search.toLowerCase();
  const jobs = (ui.activity?.jobs ?? []).filter((job) => !query || `${job.title} ${job.result ?? ""}`.toLowerCase().includes(query));
  return [
    header(t("المهام والمراجعات", "Tasks & reviews"), t("Task results saved in this workshop.", "Task results saved in this workshop."), "crew-worklog"),
    h("input", { type: "search", value: ui.search, placeholder: t("دوّر في المهام", "Search tasks"), "aria-label": t("دوّر في المهام", "Search tasks"), "data-testid": "search-tasks", oninput: (event) => { ui.search = event.target.value; render(); } }),
    jobs.length ? jobs.map(jobCard) : h("p", { class: "muted" }, ui.search ? t("No results match this search", "No results match this search") : t("The ledger is empty", "The ledger is empty")),
  ];
}

function usage() {
  const jobs = ui.activity?.jobs ?? [];
  const consults = ui.activity?.consults ?? [];
  // Work on a plan is counted by the provider, not by the app.
  const metered = ui.data.services.filter((item) => item.configured && !item.subscription);
  return [
    header(t("الاستخدام والحدود", "Usage & limits"), t("Local activity", "Local activity"), "crew-usage"),
    h("div", { class: "grid" }, h("div", { class: "card" }, h("h2", {}, String(jobs.length)), h("p", { class: "muted" }, t("مهام اتفوضت", "Delegated tasks"))), h("div", { class: "card" }, h("h2", {}, String(consults.length)), h("p", { class: "muted" }, t("استشارات", "Consultations")))),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("طلبات API النهارده", "API requests today")),
      metered.length
        ? metered.map((item) => h("div", { class: "status-line" }, h("strong", {}, item.label), h("span", { dir: "ltr" }, `${item.usage?.requests ?? 0} / ${item.dailyRequestLimit} · ${item.usage?.input ?? 0} in · ${item.usage?.output ?? 0} out`)))
        : h("p", { class: "muted" }, t("مفيش خدمات API متوصلة.", "No API services connected.")),
      h("p", { class: "muted small" }, t("الحد اليومي محلي من التطبيق. رصيد حسابك الرسمي مش ظاهر هنا.", "The daily cap is set locally. Your official account balance is not shown here."))
    ),
  ];
}

function settings() {
  const state = ui.data.state;
  return [
    header(t("الإعدادات", "Settings"), t("Workshop language and storage.", "Workshop language and storage."), "crew-settings"),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("الشكل واللغة", "Appearance and language")),
      segmented([["system", t("زي النظام", "System")], ["light", t("فاتح", "Light")], ["dark", t("غامق", "Dark")]], state.appearance, async (appearance) => { await invoke("set_preferences", { appearance }); await refresh(); render(); }),
      languageButton()
    ),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("اللي شغّال على الجهاز ده", "What works on this computer")),
      h("p", { class: "muted small", dir: "ltr" }, `${ui.data.platform.os} · ${ui.data.platform.arch} · ${ui.data.version}`),
      ui.data.capabilities.map((item) =>
        h("div", { class: "status-line", style: "align-items:flex-start" }, h("p", {}, ui.arabic ? item.ar : item.en), h("span", { class: `badge ${item.level === "supported" ? "good" : item.level === "limited" ? "warn" : "bad"}` }, { supported: t("مدعوم", "Supported"), limited: t("محدود", "Limited"), unavailable: t("مش متاح", "Unavailable") }[item.level]))
      )
    ),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("مجاني ومفتوح المصدر", "Free and open source")),
      h("p", {}, t("نسخة الفواعلي الرسمية مجانية وهتفضل دائمًا مجانية. الرخصة AGPL-3.0-or-later.", "The official app is free and will remain free. Licensed AGPL-3.0-or-later.")),
      h("p", {}, t("الفكرة والاسم الأصلي: أحمد نجدي. التطوير: Daxow والمساهمون.", "Original idea and name: Ahmed Nagdy. Development: Daxow and contributors.")),
      h("div", { class: "row" }, h("button", { class: "btn", onclick: () => openLink("https://nagdy.me/") }, t("أحمد نجدي", "Ahmed Nagdy")), h("button", { class: "btn", onclick: () => openLink("https://github.com/amElnagdy/delegate-skills") }, t("الفكرة الأصلية", "The original idea")), h("button", { class: "btn", onclick: () => openLink("https://github.com/daxowapp/fawaly") }, t("الكود المصدري", "Source code"))),
      h("p", { class: "muted small" }, t("خط لاليزار برخصة SIL OFL. أسماء الخدمات والعلامات لأصحابها.", "Lalezar font under the SIL OFL. Provider names and trademarks belong to their owners."))
    ),
    h(
      "div",
      { class: "card" },
      h("h2", {}, t("الخصوصية والبيانات", "Privacy and data")),
      h("p", { class: "muted" }, t("Keys stay here", "Keys stay here")),
      h("button", { class: "btn danger", style: "align-self:flex-start", disabled: ui.busy, "data-testid": "remove-data", onclick: () => { ui.confirmRemove = true; render(); } }, t("افصل الفريق وامسح بياناتي من الجهاز", "Disconnect the team and remove my data")),
      ui.confirmRemove &&
        h("div", { class: "notice" }, h("p", {}, t("هيتمسح ربط الفريق وسجل المهام ومفاتيحك وتسجيلات الدخول الخاصة بالتطبيق. مشاريعك مش هتتأثر. مش هتقدر ترجع في الخطوة دي.", "This removes the team connection, the task log, your keys and this app's sign-ins. Your projects are not touched. This cannot be undone.")), h("div", { class: "row" }, h("button", { class: "btn danger", "data-testid": "confirm-remove", onclick: () => run("remove", async () => { await invoke("remove_my_data"); ui.confirmRemove = false; ui.skillsDir = null; await refresh(); ui.step = 0; ui.draft = null; toast(t("اتمسحت.", "Removed.")); }) }, t("امسح نهائيًا", "Remove permanently")), h("button", { class: "btn", onclick: () => { ui.confirmRemove = false; render(); } }, t("إلغاء", "Cancel"))))
    ),
  ];
}

/* ---------- Root ---------- */

function render() {
  if (!ui.data) return;
  const root = document.getElementById("app");
  const active = document.activeElement;
  const focusId = active?.dataset?.testid;
  const caret = focusId ? active.selectionStart : null;
  const onboardingNeeded = ui.data.state.onboardingVersion == null || ui.page === "edit";
  let content;
  if (onboardingNeeded) {
    content = onboarding();
  } else {
    const views = { home, connection, rules, advisor: advisorPage, assistants, skills: skillsPage, daily: dailyPage, tasks, usage, settings };
    content = h(
      "div",
      { class: "shell" },
      h("div", { class: "topbar" }, h("span", { class: "brand-mark" }, icon("hammer")), h("span", { class: "brand" }, ui.arabic ? "الفواعلي" : "Sudo Interns"), h("span", { class: "spacer" }), languageButton()),
      h("div", { class: "stripe", "aria-hidden": "true" }),
      h(
        "div",
        { class: "body" },
        h(
          "nav",
          { class: "sidebar", "aria-label": t("الأقسام", "Sections") },
          PAGES().map(([id, iconName, title, child]) => h("button", { class: `nav ${child ? "child" : ""} ${ui.page === id ? "active" : ""}`, "aria-current": ui.page === id ? "page" : undefined, "data-testid": `nav-${id}`, onclick: () => goto(id) }, !child && icon(iconName), h("span", {}, title))),
          h("div", { class: "sidebar-note" }, h("strong", {}, ui.arabic ? "القهوة علينا. الشغل عليهم." : "Overprompted. Underpaid."), h("p", { class: "muted small" }, t("Keys stay here", "Keys stay here")))
        ),
        h("main", {}, h("div", { class: "page" }, views[ui.page]()))
      )
    );
  }
  root.replaceChildren(content, ...(ui.modal ? [skillModal()] : []));
  if (focusId) {
    const next = document.querySelector(`[data-testid="${focusId}"]`);
    next?.focus();
    if (caret != null) next?.setSelectionRange?.(caret, caret);
  }
}

// A rendering bug must never leave a silent blank window.
function showFatal(detail) {
  const root = document.getElementById("app");
  if (!root.firstChild) root.textContent = `Sudo Interns could not open this screen: ${detail}`;
}
window.addEventListener("error", (event) => showFatal(event.message));
window.addEventListener("unhandledrejection", (event) => showFatal(event.reason));

async function start() {
  try {
    await refresh();
  } catch (error) {
    document.getElementById("app").textContent = String(error);
    return;
  }
  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => theme(ui.data.state.appearance));
  await listen("signin-url", (event) => {
    ui.browserUrl = event.payload;
    render();
  });
  await listen("team-reconnected", () => { loadLink(); loadHealth(); });
  await listen("repair-step", (event) => {
    if (!ui.repairing) return;
    ui.repairing = issueText(event.payload);
    render();
  });
  // Work runs in another app, so the pages that show it look again on their own.
  // A sign-in or a connection can break while the user works in another app.
  setInterval(async () => {
    if (ui.busy || ui.modal || ui.repairing || !ui.health || ui.data.state.onboardingVersion == null) return;
    const known = new Set(ui.health.map(issueKey));
    await loadHealth();
    const fresh = ui.health?.find((issue) => !known.has(issueKey(issue)));
    if (fresh) toast(issueText(fresh));
  }, 300000);
  setInterval(() => {
    if (!document.hidden && !ui.busy && !ui.modal && ["home", "tasks", "advisor", "usage"].includes(ui.page) && ui.data.state.onboardingVersion != null) refreshActivity();
  }, 5000);
  ui.mode = "important";
  if (ui.data.state.team) ui.draft = structuredClone(ui.data.state.team);
  if (ui.data.state.onboardingVersion != null) {
    goto("home");
    if (ui.data.state.team) repairTeam(true);
  } else render();
  if (ui.data.selftest) {
    const report = () => invoke("selftest_report", { text: document.body.innerText, dir: document.documentElement.dir });
    await report();
    await setArabic(!ui.arabic);
    await report();
  }
}

start();
