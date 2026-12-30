"use strict";

/* Settings: language, what works here, updates, help and the user's data. */

function openReport() {
  const view = { words: "", text: null, said: null };
  let asked = 0;
  const read = async () => {
    const turn = ++asked;
    const text = await invoke("problem_report", { words: view.words }).catch((error) => problem(error));
    if (turn !== asked) return;
    view.text = text;
    const node = document.querySelector('[data-testid="report-text"]');
    if (node) node.textContent = text;
    else render();
  };
  openModal(() => [
    h("h2", {}, t("بلّغ عن مشكلة", "Report a problem")),
    h("p", { class: "muted" }, t("التطبيق مش بيبعت أي حاجة لوحده. اكتب اللي حصل، وراجع التقرير اللي تحت، وبعدين انسخه أو افتحه على GitHub.", "The app sends nothing by itself. Write what happened, look at the report below, then copy it or open it on GitHub.")),
    h("label", { class: "field" }, t("إيه اللي حصل؟ وكنت بتعمل إيه؟", "What happened, and what were you doing?"), h("textarea", { rows: 4, value: view.words, "data-testid": "report-words", oninput: (event) => { view.words = event.target.value; read(); } })),
    view.text === null ? busyRow(t("لحظات…", "Working…")) : h("div", { class: "pre ltr", dir: "ltr", "data-testid": "report-text" }, view.text),
    h("p", { class: "muted small" }, t("التقرير مفيهوش أسماء مشاريعك أو ملفاتك أو مهامك، ولا حساباتك ولا مفاتيحك. اللي بيتنشر على GitHub أي حد يقدر يشوفه.", "The report leaves out your projects, files, tasks, accounts and keys. Anyone can see what is posted on GitHub.")),
    view.said && h("p", { class: "good-text", role: "status" }, view.said),
    h(
      "div",
      { class: "row" },
      h("button", { class: "btn primary", disabled: view.text === null, "data-testid": "copy-report", onclick: async () => { view.said = (await copy(view.text)) ? t("اتنسخ.", "Copied.") : t("النسخ ما نجحش.", "Could not copy."); render(); } }, t("انسخ التقرير", "Copy the report")),
      h(
        "button",
        {
          class: "btn",
          disabled: view.text === null,
          onclick: async () => {
            try {
              const whole = await invoke("send_problem_report", { words: view.words });
              if (!whole) await copy(view.text);
              view.said = whole ? t("راجعه هناك ودوس الإرسال بنفسك.", "Look it over there and submit it yourself.") : t("التقرير طويل، فنسخناه ليك. الصقه في الصفحة اللي اتفتحت.", "The report is long, so it was copied. Paste it into the page that opened.");
              render();
            } catch (error) {
              report(error);
            }
          },
        },
        t("افتحه على GitHub", "Open it on GitHub")
      ),
      h("button", { class: "btn", "data-testid": "close-modal", onclick: closeModal }, t("تم", "Done"))
    ),
  ]);
  read();
}

function updatesCard() {
  const updates = ui.data.updates ?? {};
  const words = updates.available
    ? t(`فيه نسخة أحدث: ${isolate(updates.available)}. نزّلها من الموقع وسطّبها فوق دي. إعداداتك وحساباتك بتفضل زي ما هي.`, `A newer version is available: ${updates.available}. Get it from the website and install it over this one. Your settings and accounts stay.`)
    : updates.unreachable
      ? t("ما قدرناش نعرف لو فيه نسخة أحدث. هنجرّب تاني لوحدنا، أو نزّل آخر نسخة من الموقع.", "We could not find out whether there is a newer version. We will try again, or get the latest one from the website.")
      : updates.checked
        ? t(`عندك آخر نسخة. آخر فحص: ${moment(updates.checked)}`, `You have the latest version. Last checked: ${moment(updates.checked)}`)
        : t("بنفحص لوحدنا مرة كل يوم. التسطيب باختيارك.", "The app looks once a day by itself. You choose when to install.");
  return card(
    t("التحديثات", "Updates"),
    t(`النسخة ${isolate(ui.data.version)}`, `Version ${ui.data.version}`),
    h("p", { class: updates.available ? "" : "muted" }, words),
    h("div", { class: "row" }, updates.available && button(t("افتح صفحة التنزيل", "Open the download page"), () => openLink("https://daxow.com/fawaly"), { primary: true }), button(t("افحص التحديثات", "Check for updates"), () => run("updates", async () => { ui.data.updates = (await invoke("check_updates")).state; }), { id: "check-updates" }), ui.busy === "updates" && h("span", { class: "spin" }))
  );
}

function settings() {
  const state = ui.data.state;
  const levels = { supported: [t("مدعوم", "Supported"), "good"], limited: [t("محدود", "Limited"), "warn"], unavailable: [t("مش متاح", "Unavailable"), "bad"] };
  return [
    card(
      t("الشكل واللغة", "Language and appearance"),
      null,
      h("div", { class: "row between" }, h("span", {}, t("اللغة", "Language")), segmented([["arabic", "العربية"], ["english", "English"]], ui.arabic ? "arabic" : "english", (value) => setArabic(value === "arabic").catch(report))),
      h("div", { class: "row between" }, h("span", {}, t("المظهر", "Appearance")), segmented([["system", t("زي النظام", "System")], ["light", t("فاتح", "Light")], ["dark", t("داكن", "Dark")]], state.appearance, async (appearance) => { await invoke("set_preferences", { appearance }).catch(report); await refresh(); render(); }))
    ),
    updatesCard(),
    fold(
      "capabilities",
      t("اللي شغّال على الجهاز ده", "What works on this computer"),
      t("إيه المدعوم على نظامك، وإيه اللي لسه للماك بس.", "What your system supports, and what is still only on the Mac."),
      h("p", { class: "muted small", dir: "ltr" }, `${ui.data.platform.os} · ${ui.data.platform.arch}`),
      rows(ui.data.capabilities.map((item) => h("div", { class: "row between top" }, h("p", { class: "grow" }, ui.arabic ? item.ar : item.en), pill(...levels[item.level]))))
    ),
    fold(
      "help",
      t("مساعدة", "Help"),
      t("فحص النظام، والبلاغات، والموقع.", "The system check, reports and the website."),
      h("div", { class: "row" }, h("button", { class: "btn", onclick: () => goto("home") }, t("فحص جاهزية النظام", "Check the system")), h("button", { class: "btn", "data-testid": "report", onclick: openReport }, t("بلّغ عن مشكلة…", "Report a problem…"))),
      h("div", { class: "row" }, link(t("موقع الفواعلي", "Sudo Interns website"), "https://daxow.com/fawaly"), link(t("سياسة الخصوصية", "Privacy policy"), "https://daxow.com/fawaly/privacy"))
    ),
    fold(
      "advanced",
      t("متقدّم", "Advanced"),
      t("البيانات اللي على جهازك، وشيل التطبيق.", "The data on your computer, and removing the app."),
      h("p", { class: "muted" }, t("الشغل وسجله محفوظين محليًا. عند تنفيذ مهمة، السياق والملفات اللي سمحت بيها ممكن تتبعت لمزوّد المساعد المختار.", "Work and history are saved locally. During a task, authorized context and files may be sent to the selected assistant's provider.")),
      h("div", { class: "row" }, button(t("افصل الفريق وامسح بياناتي من الجهاز…", "Disconnect the team and remove my data…"), () => confirmFirst(t("تمسح كل بيانات الفواعلي؟", "Remove everything this app saved?"), t("هيتمسح ربط الفريق وسجل المهام ومفاتيحك وتسجيلات الدخول الخاصة بالتطبيق. مشاريعك مش هتتأثر. مش هتقدر ترجع في الخطوة دي.", "This removes the team connection, the task log, your keys and this app's sign-ins. Your projects are not touched. This cannot be undone."), t("امسح نهائيًا", "Remove permanently"), () => run("remove", async () => { await invoke("remove_my_data"); Object.assign(ui, { skillsDir: null, health: null, activity: null, link: null, models: {}, apiForm: {}, draft: null, step: 0, page: "home" }); await refresh(); toast(t("اتمسحت.", "Removed.")); })), { id: "remove-data", danger: true })),
      h("p", { class: "muted small" }, ui.data.platform.os === "windows" ? t("لشيل التطبيق نفسه بعد كده: إعدادات ويندوز، وبعدها التطبيقات.", "To remove the app itself afterwards, use Apps in Windows Settings.") : t("لشيل التطبيق نفسه بعد كده استخدم مدير البرامج في نظامك، أو امسح ملف AppImage.", "To remove the app itself afterwards, use your package manager, or delete the AppImage file."))
    ),
    fold(
      "about",
      t("عن الفواعلي", "About Sudo Interns"),
      t("صاحب الفكرة والاسم، والتراخيص.", "Who had the idea and the name, and the licences."),
      h("p", {}, t("أحمد نجدي هو صاحب الفكرة الأساسية للمشروع واسم «الفواعلي». أخذنا الفكرة وطوّرناها وأضفنا عليها. كل الشكر والتقدير له على الفكرة والاسم.", "Ahmed Nagdy created the original idea and the Arabic name «الفواعلي». We developed and expanded the idea. Our thanks and appreciation for the idea and name.")),
      h("p", {}, t("التطوير: Daxow والمساهمون. النسخة الرسمية مجانية وهتفضل مجانية. اشتراكات واستخدام خدمات الذكاء الاصطناعي منفصلة.", "Development: Daxow and contributors. The official app is free and will remain free. AI service subscriptions and usage are separate.")),
      h("div", { class: "row" }, link(t("موقع أحمد نجدي", "Ahmed Nagdy's website"), "https://nagdy.me/"), link(t("الفكرة الأصلية", "The original idea"), "https://github.com/amElnagdy/delegate-skills"), link(t("الكود المصدر، AGPL-3.0-or-later", "Source code, AGPL-3.0-or-later"), "https://github.com/daxowapp/fawaly")),
      h("p", { class: "muted small" }, t("خط لاليزار برخصة SIL OFL. أسماء الخدمات والعلامات لأصحابها.", "Lalezar font under the SIL OFL. Provider names and trademarks belong to their owners."))
    ),
  ];
}
