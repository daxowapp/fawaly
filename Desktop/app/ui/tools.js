"use strict";

/* Tools: skills to install, and news for developers. */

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
        h("div", { class: "row between" }, h("strong", {}, ui.arabic ? item.nameAR : item.name), h("span", { class: `pill ${kind}` }, text)),
        h("p", {}, ui.arabic ? item.descriptionAR : item.description),
        h("p", { class: "muted small" }, `${t("الكريدت", "Credit")}: ${item.author} · ${item.license} · ${item.stars.toLocaleString("en")} ★ (${item.checked})`),
        item.hasScripts && h("span", { class: "pill warn", style: "align-self:flex-start" }, item.hasHooks ? t("فيها سكربتات وHooks", "Includes scripts and hooks") : t("فيها سكربتات", "Includes scripts")),
        h(
          "div",
          { class: "row" },
          h("button", { class: "btn", onclick: () => openLink(item.sourceUrl) }, t("المصدر", "Source")),
          ["absent", "global", "incomplete"].includes(item.status) && h("button", { class: "btn", disabled: ui.busy || !canInstall, "data-testid": `preview-${item.id}`, onclick: () => run("preview", async () => openSkill(await invoke("skills_preview", { id: item.id, scope: ui.skillsScope, directory }))) }, t("راجع وثبّت", "Review and install"))
        )
      );
    }),
  ];
}

function openSkill(plan) {
  openModal(() => [
    h("h2", {}, plan.name),
    h("p", { class: "muted small" }, `${t("الكريدت", "Credit")}: ${isolate(plan.author)} · ${isolate(plan.license)}`),
    h("p", {}, plan.scope === "allProjects" ? t("هيتثبت لكل مشاريعك المحلية.", "This installs for all your local projects.") : code(plan.destination)),
    plan.warnings.length > 0 && h("div", { class: "notice" }, plan.warnings.map((warning) => h("p", {}, warning))),
    plan.requirements.length > 0 && h("div", { class: "stack" }, h("strong", {}, t("متطلبات التشغيل", "Requirements")), plan.requirements.map((requirement) => h("p", { class: "muted small", dir: "auto" }, requirement))),
    disclosure("install-files", { class: "plain" }, false, h("summary", {}, `${t("الملفات", "Files")} (${plan.writes.length})`), h("div", { class: "pre ltr", dir: "ltr" }, plan.writes.join("\n"))),
    disclosure("install-preview", { class: "plain" }, false, h("summary", {}, t("معاينة", "Preview")), h("div", { class: "pre ltr", dir: "ltr" }, plan.preview)),
    h("p", { class: "muted small" }, t("تعليماتك الحالية بتفضل زي ما هي، والجديد بيتضاف في قسم منفصل.", "Your existing instructions stay as they are; new text goes in a separate section.")),
    plan.warnings.length > 0 && h("label", { class: "check" }, h("input", { type: "checkbox", checked: plan.acknowledged, "data-testid": "acknowledge-install", onchange: (event) => { plan.acknowledged = event.target.checked; render(); } }), t("راجعت التداخلات ومتطلبات التشغيل", "I reviewed overlaps and execution requirements")),
    h("div", { class: "row" }, button(t("ثبّت", "Install"), () => run("install", async () => { await invoke("skills_install", { id: plan.id }); ui.modal = null; await loadSkills(); toast(t("اتثبت.", "Installed.")); }), { id: "confirm-install", primary: true, disabled: plan.warnings.length > 0 && !plan.acknowledged }), h("button", { class: "btn", "data-testid": "close-modal", onclick: closeModal }, t("إلغاء", "Cancel"))),
  ]);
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
    h("div", { class: "row between" }, segmented([["all", t("الكل", "All")], ...Object.entries(topics), ["saved", t("المحفوظ", "Saved")]], ui.dailyFilter, (value) => { ui.dailyFilter = value; render(); }), h("button", { class: "btn", disabled: ui.busy, onclick: () => run("daily", () => loadDaily(true)) }, t("حدّث", "Refresh"))),
    data?.snapshot.failures.length > 0 && h("div", { class: "notice" }, t("بعض المصادر مش متاحة دلوقتي.", "Some sources are unavailable right now.")),
    issues.cache && h("div", { class: "notice" }, t("الأخبار المتخزنة ما اتقرتش، فجبنا نسخة جديدة.", "The saved news could not be read, so a fresh copy was fetched.")),
    issues.save && h("div", { class: "notice" }, t("الأخبار دي ظاهرة بس ما اتحفظتش على الجهاز.", "These headlines could not be saved on this computer.")),
    issues.reading && h("div", { class: "notice" }, t("قايمة المحفوظات ما اتقرتش، فالحفظ متوقف دلوقتي.", "Your saved list could not be read, so saving is off for now.")),
    !data && busyRow(t("لحظات…", "Working…")),
    data && articles.length === 0 && h("p", { class: "muted" }, t("الجرنال فاضي هنا. المطبعة مش في إضراب.", "No headlines here. The printing press is fine.")),
    articles.map((article) => {
      const saved = reading.saved.includes(article.url);
      return h(
        "div",
        { class: "card" },
        h("strong", { dir: "auto" }, article.title),
        h("p", { class: "muted small" }, `${data.sources[article.sourceId] ?? ""} · ${new Date(article.published).toLocaleDateString(locale(), { day: "numeric", month: "long" })} · ${topics[article.topic]}`),
        h(
          "div",
          { class: "row" },
          h("button", { class: "btn", onclick: () => { openLink(article.url); if (!issues.reading) invoke("daily_mark", { article, read: true }).then((value) => { data.reading = value; render(); }).catch(report); } }, t("اقرأ المصدر", "Read source")),
          h("button", { class: "btn", disabled: issues.reading, onclick: () => invoke("daily_mark", { article, saved: !saved }).then((value) => { data.reading = value; render(); }).catch(report) }, saved ? t("محفوظة", "Saved") : t("احفظه لبعدين", "Save for later")),
          h("button", { class: "btn", onclick: async () => { const brief = await invoke("daily_brief", { article, arabic: ui.arabic }); toast((await copy(brief)) ? t("الطلب اتنسخ. الصقه عند الأساسي، يراجع المصدر ويخطّط التجربة.", "Brief copied. Paste it into your primary chat for source review and a trial plan.") : t("النسخ ما نجحش.", "Could not copy.")); } }, t("جهّز مهمة للفريق", "Prepare a team task"))
        )
      );
    }),
  ];
}

