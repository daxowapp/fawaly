<div align="center">

# Sudo Interns · الفواعلي

**Overprompted. Underpaid.**<br>
**الكبير يخطّط. والفواعلي يشيلوا الشغل.**

A free, open-source workshop for your AI coding crew, on Mac, Windows and Linux. Your primary leads, an advisor questions the plan, and the interns do the lifting. Hard hats included. Independent review required.

[Download for Mac](https://github.com/daxowapp/fawaly/releases/tag/v1.2.1) · [Windows and Linux preview](https://github.com/daxowapp/fawaly/releases/tag/desktop-v1.2.1) · [Website](https://daxow.com/fawaly) · [العربية](#العربية) · [Get started](#get-started) · [Contribute](CONTRIBUTING.md) · [License](LICENSE)

[![macOS build and secret scan](https://github.com/daxowapp/fawaly/actions/workflows/macos.yml/badge.svg)](https://github.com/daxowapp/fawaly/actions/workflows/macos.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)
![SwiftUI](https://img.shields.io/badge/SwiftUI-native-orange)
![AGPL v3 or later](https://img.shields.io/badge/license-AGPL--3.0--or--later-blue)

</div>

![Sudo Interns — your AI coding crew](Docs/Screenshots/workshop-en.png)

Keep working in the program you are used to: **Codex, Claude Code, Gemini, Cursor, VS Code, Devin Desktop, Zed** or any other that supports MCP. Sudo Interns connects an independent advisor and supporting workers through MCP. Your primary agent owns the plan, delegates bounded work, inspects the actual changes, runs checks, and records its decision.

**The official app is free and will remain free.** No app subscription, paid unlocks, or artificial feature tiers. AI provider accounts, subscriptions, and usage are separate and subject to each provider’s terms. The interns are free; their providers still keep a tab.

> **Version 1.2.1, signed and notarized by Apple.** 352 tests pass on Apple Silicon and Intel. An installed copy updated itself to it on the development Mac and finished a real task. Installation on a separate, clean Mac has not been tested yet. [Release notes](https://github.com/daxowapp/fawaly/releases/tag/v1.2.1)

## Two names, one crew

**الفواعلي (Fawaly)** is our original Egyptian Arabic name. It evokes the workers doing the heavy lifting on a building site. In the coding workshop, those are the assistants who turn the lead agent’s plan into working code. Thanks to [Ahmed Nagdy](https://nagdy.me/) for the original name and [the idea behind it](https://github.com/amElnagdy/delegate-skills).

**Sudo Interns** is a Unix joke. Pair `sudo`, the command for running something with elevated privileges, with the interns who get all the tickets. The app gives assistants the project scope you approve and grants them no administrator privileges.

## What’s new in 1.2.1

- **A plan with nothing left rests until it starts over.** Before, its worker was shown as ready again after half an hour, got the next task and lost a few minutes on it. For Codex and MiniMax the app now goes by the provider’s own numbers, shows the day and time the plan starts over, and gives the work to the next worker at once. If the plan has use again earlier, the worker comes back within about ten minutes.
- **A finished task is not done twice.** With many workers at once, an answer whose record could not be saved in time was thrown away and the task went to someone else. The answer is now handed over in any case.
- **An update asks once.** After **Update now** the app downloads it, closes and opens again by itself.
- **Clearer pages.** **Fix now** is not offered for a limit that only time ends. Tasks handed to someone else have their own filter in Work. A task whose process ended is closed even while its worker is busy with the next one. News from GitHub is read again.

**Windows and Linux are at 1.2.1 too.** The preview went from 0.7.0 to the Mac app's level: the same five sections, workers that take over from each other, long work, Gemini, the design advisor, GLM and MiniMax plans, Cursor, VS Code and other programs as the primary, and changes you can read and take back. It tells you about a new version, and you install it yourself. Comparisons, the menu bar, notifications and cloud sessions stay on the Mac for now. The installers are unsigned. [What works and what was tested](Docs/Windows-Linux.md)

## What’s new in 1.2.0

This is the first public release since 0.7.1. Everything below down to 0.8.0 is new if you come from that version.

- **Long work outlives the chat.** Hundreds of parts can be handed over in one go. They are saved, and a process of their own does them with every free worker, except Kimi, whose plan is for interactive use only. Closing the chat or the app does not stop it. When every plan is used up it waits and goes on by itself, and after a restart it continues once the app or your primary is open. Home shows how far it is and lets you pause or stop it.
- **The assistants’ tools stay up to date.** Once a day Fawaly looks for a newer official release of each tool it installed itself. The new one replaces the old one between two tasks, and only if its publisher signed it and it starts on your Mac. Tools you installed yourself are left alone.
- **A log that does not grow for ever.** Tasks, consultations and finished long work stay for 90 days at least, and the newest 5,000 tasks stay however old they are.
- **Report a problem.** Settings writes a report you can read first. It leaves out your projects, files, tasks, accounts and keys. The app sends nothing itself: you copy it or open it on GitHub.
- **Remove the app cleanly.** Settings disconnects the team from Claude Code, Codex, Gemini and your editors, takes back its hooks and moves the app to the Trash. Your settings and keys go too only if you say so.
- **See what a task changed, and take it back.** Every finished task that changed files shows them line by line, before and after. One button puts them back as they were, with no need for Git, and another brings the changes back. A file you changed after the task is never overwritten. Earlier versions are kept on your Mac for 30 days.
- **See how much of your plans is left.** Codex and MiniMax show what is used of each limit and when it starts over, in their own numbers. The other providers have no official way to give apps these numbers, so the app says "Not available" and links to your account instead of guessing.
- **Write notes on the lines.** Click any changed line and write what you want different. All your notes go in one message to the worker who made the changes.
- **A Home that tells you what needs you.** One box gathers everything that waits for you, from a missing key to a task that stopped halfway, each with its button. Below it are the workers, the long work, and what the team did in the past 7 days. **Who takes over if one stops?** shows the order a task would follow now, without sending anything.
- **Your first task, for real.** Setup ends with a worker making a small page in a practice folder. You open it and see for yourself that the team works.
- **Five sections instead of twelve pages.** Home, Team, Work, Tools and Settings, with everything else as tabs inside them. The old local queue is gone. Its saved results stay in the log.

## What’s new in 0.9.0

- **No surprise charges.** A worker billed per use gets no task until you allow it on the **Rules** page, even when the whole team bills per use. The app says so and offers to switch to your subscription.
- **Gemini on the team.** It can be the primary, the advisor, the design advisor or a worker. It runs on your Google AI plan through Google’s official Antigravity CLI (`agy`). The app installs it, checks its signature and signs you in from the browser. You can add a Gemini API key instead, which is pay-per-use.
- **A design advisor.** A separate role for screens and user experience. The primary has to hand it every UI/UX part, and its edit to an interface file is held if it has not asked. When the design advisor is not ready, the app and the primary tell you, so nobody quietly designs without it.
- **A new team page.** Each role has its own card, and workers are numbered in the order they get work. You see who is ready or resting, who runs on a subscription and who bills per use. Fill a role, change its model or reorder workers in place, and settle whatever an assistant needs from its own card.
- **Use my subscription really switches.** The button opens the assistant on its plan and asks for the plan key. A pay-per-use key is never reused, because MiniMax and Z.AI bill by the kind of key.
- **Workers write straight into your project.** The primary knows whether the folder you are in is approved. If it is not, the first line of the chat says so and where to allow it.

## What’s new in 0.8.1

- **Work does not stop with one worker.** When a worker reaches a limit, fails or runs out of time, it rests for a while and the next one in your order takes the task over at once, with whatever was half done. It comes back by itself. Your billing rule still decides who may be asked, and design work still waits for your design advisor.
- **Several workers at the same time.** Your primary agent can split a task into parts and run them on two or more workers together. Each part owns its files, a part whose worker drops out goes to the others, and the results come back as one. Turn it off on the **Rules** page to run one at a time.
- **See who is doing what.** Home lists your workers in order: who is working and on which part, who is resting and until when, and who took over.
- **The app checks itself.** On first launch, and any time from **Check the system**, it goes through your copies of the app, the official tools, the connection to your primary agent, sign-ins, each assistant and your project folders. Every step says what is ready and what is missing, with a button to settle it.
- **It tells you when something breaks.** While it runs, it watches for an ended sign-in, a key it cannot read, an assistant that went back to pay per use, a broken connection, a stuck task, an assistant that keeps failing or a new version, and offers **Fix now**.
- **Subscriptions only, if you want.** A worker billed per use gets no task while your team also has a subscription or local worker. **Subscriptions only** on the **Rules** page refuses pay-per-use work altogether, and allowing it asks you first.
- **One copy, updated safely.** Opening a newer copy can replace the installed one. The old one goes to the Trash; your settings and keys stay. A second copy no longer takes the team or its keys.
- **GLM and MiniMax in the first setup.** Give your plan key there and test it on the spot.
- **Reasons you can act on.** A stopped worker or a refused key now says why, in Arabic too. When nobody can take a task, Claude Code is told what is missing and tells you.
- **Settings no longer wait.** You can save one assistant, or remove a project’s access, while another assistant works.
- **Limits that do not get in the way.** MiniMax starts at 5,000 requests a day, local models at 10,000 and other pay-per-use services at 500. A MiniMax or local assistant still on the old default of 100 is raised once. A limit you chose stays.

## What’s new in 0.8.0

- **Claude Code really hands work out.** The app adds [hooks](https://code.claude.com/docs/en/hooks) to `~/.claude/settings.json`. Each request carries the order to delegate, and a direct edit in an approved project is held until Claude delegates or you allow it. A few small edits pass. Turn it off on the **Rules** page.
- **So do Codex and the editors that allow it.** Codex, Cursor (now also called Grok Build), VS Code with GitHub Copilot and Devin Desktop (formerly Windsurf) get the same hooks in their own settings. Codex runs them once you approve them there, one time, and the app tells you while it waits. Where a program's hooks cannot ask you, the model asks in the chat and your next message opens the edits. Zed and other MCP programs have no such hooks, so they only get instructions and can skip the team. The app says this before you choose.
- **Any MCP program can lead.** Choose **Another tool** in setup and copy the ready settings, command and instructions. When a program stops waiting for a tool after a minute, the work goes on and the model collects the result.
- **You can see it.** Claude Code says who is ready when a session starts, and who did the work when it stops. Home shows whether Claude Code is connected and what was delegated. Each task lists the files that really changed.
- **It repairs itself.** At launch the app reinstalls a missing or damaged official tool and restores its launcher and hooks. **Fix everything** also reconnects your primary agent. Signing in and entering keys stay with you.
- **Your GLM and MiniMax plans.** A plan key runs through Claude Code, one of the tools those plans support, instead of the pay-per-use API.

**Cloud sessions reach your Mac.** A Claude plugin lets cloud sessions hand whole tasks to your Fawaly team on your Mac and get back a report and a patch. See the [cloud guide](Docs/Cloud.md) or its [Arabic version](Docs/Cloud.ar.md).

## What’s new in 0.7.1

- **Your team comes first.** The primary agent is told to use the team before changing files. When your advisor policy is **Important**, the engine refuses the first project delegation of a session until the advisor has been consulted. A failed or busy advisor does not block the work.
- **Windows and Linux preview.** [Installers](https://github.com/daxowapp/fawaly/releases/tag/desktop-v0.7.0) are available. They are unsigned, so Windows SmartScreen will warn you. See [what has and has not been tested](Docs/Windows-Linux.md).

## What’s new in 0.7.0

- **Skills.** Install curated skills and instruction templates for one project or all local projects. Preview potential overlaps and see what’s installed. [Skills guide](Docs/Skills.md)
- **Developer Daily.** Browse original developer news, save stories, and prepare a practical brief for your crew. [Developer Daily guide](Docs/Developer-Daily.md)
- **OpenRouter.** Connect in your browser or use your own key, then search and pick a model in the app.
- **Guided setup.** Connect providers from the app, manage saved assistants in one place, and set your delegation order. New installations default to English, with Arabic available in Settings.

## How the team works

```mermaid
flowchart LR
    You[You, in the program you work in] --> Primary[Primary agent: plan and verify]
    Primary <-->|Independent advice| Advisor[Advisor]
    Primary -->|Bounded assignment| Worker[Worker]
    Worker -->|Files and report| Primary
    Primary -->|Independent decision and evidence| Workshop[Fawaly workshop]
```

| Role | Available assistants |
| --- | --- |
| Primary | Codex, Claude Code, Gemini, Cursor, VS Code (Copilot), Devin Desktop, Zed, any MCP program |
| Advisor | Native accounts plus configured API/local assistants |
| Design advisor (UI/UX, optional) | Native accounts plus configured API/local assistants |
| Worker | Native accounts plus configured API/local assistants |

An agent has one role in a saved team. A typical team is **Codex → Claude advisor + Kimi worker**. You can change roles in setup. Primary agents decide when to call tools; integrations cannot guarantee every model will always follow a policy. The hooks cover the programs' file editing tools, not files they change through a shell command.

## Get started

The signed, notarized app supports macOS 14 or later on Apple Silicon and Intel Macs. On Windows or Linux, [pick your package](Docs/Windows-Linux.md#install) and go on from step 2.

1. [Download the Mac ZIP](https://github.com/daxowapp/fawaly/releases/download/v1.2.1/Sudo-Interns-1.2.1.zip), unzip it, and move Sudo Interns to Applications. Open it from there.
2. Follow the Arabic or English setup: choose your primary, advisor, and workers.
3. Let Fawaly prepare the official supporting tools. Sign in through each provider’s own browser flow. No Terminal commands or pasted setup tokens.
4. Connect the team. Fawaly registers MCP in your primary agent’s user settings. Reopen that client or start a new chat if it cached its tools.
5. Choose a project folder when you want workers to edit files. Continue your work in your usual primary client.

For substantial tasks, the team instructions ask the primary to consult according to your advisor policy, delegate suitable bounded work, inspect the result independently, and save a review. Native client tool approvals still apply.

## Inside the workshop

- Native SwiftUI interface, English by default for new installations, Arabic/English switching, mirrored layout, light/dark/system appearance, and the original illustrated workshop identity. Existing language choices stay saved.
- **Developer Daily:** original publisher headlines, publication dates, source/topic filters, a local reading list, and practical prompts to review an idea with your crew. Refreshes once every 24 hours when opened; no automatic paid AI calls. [Sources, privacy and limits](Docs/Developer-Daily.md).
- Browser-based native account setup, connection checks, cancellation, sign-out, and saved team roles.
- Advisor policy, rounds and timeouts; ordered workers by task type; a 15-minute default worker timeout.
- Searchable tasks and reviews, live progress, stop controls, independent review evidence, and optional primary ratings.
- Isolated Git HEAD comparisons with two assistants. Your uncommitted files stay outside the snapshots. Selecting a winner never merges it automatically.
- Explicit supporting-agent model choices, a verified signed reference catalog, local activity counts, and settings export/import without credentials.
- Menu bar status, background monitoring after the window closes, optional launch at login, local notifications and morning account checks. Quitting stops monitoring.
- Folder-based preference sync suitable for iCloud Drive, with explicit approval of incoming settings and stale-revision protection. Credentials, roles, project grants and history remain local.
- Z.AI, MiniMax, DeepSeek, OpenRouter, custom OpenAI/Anthropic-compatible APIs, Ollama and LM Studio configuration through the UI and Keychain. Project tools have bounded reads and coordinated writes, no shell, and required primary review. Local request caps and provider-reported tokens are distinct from official account balances.

Configured API/local assistants appear in **Your accounts** alongside native accounts, with readiness, model and connection-management actions. The add-assistant list shows services that have not been configured yet. Saved, paused, and missing-key states are distinguished; appearing in this list does not automatically assign a team role.

The **Skills** page offers nine curated skills/templates with source credit, declared licenses, dated GitHub popularity, pinned revisions and per-file checksums. Each installation asks **all local projects** or **a specific project**, with a folder chooser. It previews the scope, overlaps and executable hooks before installation, detects existing skills, and appends attributed instruction sections while preserving older content and MCP/hook settings. Planning with Files provides on-disk project context; globally available skills still keep each project's memory separate. [Skills, scopes, compatibility and memory limits](Docs/Skills.md).

![Developer Daily — original sources and practical crew briefs](Docs/Screenshots/developer-daily-en.png)

Daily news is a reading list, not an instruction to install everything that moves. **Brief the crew** prepares a source-review request for your usual agent; it does not silently spend your AI credits.

Services include official account/key or local setup links. OpenRouter supports browser PKCE sign-in or a manual key, plus a searchable live catalog of text/tool-capable models. OAuth-derived keys can be saved without a paid generation probe; Save & test is a separate explicit action. Requests use the user's OpenRouter credits, a selected model, and `provider.allow_fallbacks=false`; unrelated website subscriptions are not imported. See [OpenRouter OAuth](https://openrouter.ai/docs/guides/overview/auth/oauth) and [model catalog](https://openrouter.ai/docs/api/api-reference/models/get-models).

Subscription keys are provider-specific: MiniMax's M Plan/Coding Plan key is separate from its pay-as-you-go key ([official guide](https://platform.minimax.io/docs/m-plan/quickstart)). Z.ai's GLM Coding Plan provides a key under Personal Coding Plan → Plan Overview, but [restricts subscription use to supported tools](https://docs.z.ai/devpack/tool/others), including Claude Code and ZCode. Fawaly itself is not listed, so it runs a plan key only through the official Claude Code CLI, in a separate configuration that never touches your own Claude Code provider settings. The pay-per-use preset still uses the standard, separately billed API endpoint. The plan route has fixture coverage and has not yet been verified with a live plan. Existing saved endpoints are preserved.
- Signed-update infrastructure and a universal Developer ID/notarization packaging script. Ad-hoc previews cannot self-update; see [distribution](Docs/Distribution.md).

Official subscription balances and dollar spending caps are unavailable. A task moves to another worker by itself only within the user’s billing rule, so never to a pay-per-use worker while subscriptions only is on. Compatible APIs can list their models; Anthropic-compatible services keep the explicitly configured ID. New API adapters have fixture coverage; live cloud-provider verification requires the user’s keys and is not claimed. Complete old app/widget parity is not claimed. Account availability and local job counts are not quota measurements.

## Build and test

For repeat local development, [replace the one installed app](Docs/Development.md) instead of keeping old launchable copies.

Requires macOS 14+, full Xcode, and acceptance of Xcode’s license. Tested locally with Xcode 27.2. Sparkle 2.10.1 is pinned through Swift Package Manager; Xcode downloads the official binary package.

```sh
git clone https://github.com/daxowapp/fawaly.git
cd fawaly
xcodebuild -project "Fawaly Rebuilt.xcodeproj" -scheme "Fawaly Rebuilt" \
  -destination 'platform=macOS' -derivedDataPath Build/DerivedData \
  -parallel-testing-enabled NO test
```

To run from Xcode, select **Fawaly Rebuilt → My Mac → Run**. Keep the app at a stable location before connecting MCP. To use the optional `Engine/fawaly` developer launcher, copy the built app to `Build/Fawaly Rebuilt.app`:

```sh
ditto "Build/DerivedData/Build/Products/Debug/Fawaly Rebuilt.app" "Build/Fawaly Rebuilt.app"
```

The checked-in Xcode project is ready to open. When adding source files, regenerate it with the dependency-free script:

```sh
ruby Scripts/generate-project.rb "$PWD"
```

Do not commit downloaded runtimes, local builds, account data, or your project files. Native providers are downloaded separately from their official sources and retain their own licenses. See [architecture and privacy](Docs/Architecture.md).

## Free forever, with shared improvements

Our maintainer commitment: **the official Fawaly app remains free**. The code is licensed **AGPL-3.0-or-later**. You may use, study, modify, and share it. When conveying covered modified software, provide corresponding source under the license; modified network-facing versions must offer corresponding source to their remote users as required by section 13.

Private modifications do not automatically require a public repository, and the license does not require an upstream pull request. We warmly encourage sharing improvements here for everyone. AGPL permits commercial use and charging for copies; our free-app pledge concerns the official project and does not restrict those freedoms. The full [license](LICENSE) controls.

## العربية

الفواعلي بيخلّيك تكمّل شغلك من البرنامج اللي متعوّد عليه: Codex أو Claude Code أو Gemini أو Cursor أو VS Code أو Devin Desktop أو Zed، أو أي برنامج تاني بيدعم MCP. الأجنت الأساسي يخطّط ويراجع، مستشار مستقل يدّي رأي تاني، والفواعلي ينفّذوا مهام محددة. مثال: Codex أساسي، Claude مستشار، وKimi عامل.

**نسخة الفواعلي الرسمية مجانية وهتفضل دائمًا مجانية**؛ من غير اشتراك للفواعلي أو قفل للمميزات خلف باقات. اشتراكات واستخدام خدمات الذكاء الاصطناعي مستقلة وبتخضع لشروط أصحابها.

### ليه الفواعلي؟ وليه Sudo Interns؟

**الفواعلي** في المصري هم عمال الموقع اللي بيشيلوا الشغل التقيل في البناء. في ورشة الكود، دول المساعدين اللي بيحوّلوا خطة الوكيل الرئيسي لشغل شغّال. شكر لأحمد نجدي، صاحب الفكرة والاسم العربي.

**Sudo Interns** نكتة للمبرمجين. `sudo` أمر في يونكس لتشغيل أوامر بصلاحيات أعلى، وInterns يعني متدربين. تخيّل المتدربين اللي بياخدوا كل التذاكر، ومكافأتهم برومبت كمان. في التطبيق، صلاحياتهم بتتحدد بنطاق الشغل اللي بتوافق عليه.

### إيه الجديد في 1.2.1؟

- **الاشتراك اللي خلص بيرتاح لحد ما يبدأ من جديد.** قبل كده كان بيرجع «جاهز» بعد نص ساعة، وياخد المهمة اللي بعدها ويضيّع فيها كام دقيقة. دلوقتي مع Codex وMiniMax التطبيق بيمشي على أرقامهم هما، وبيوريك يوم وساعة الرجوع، والشغل بيروح للي بعده على طول. ولو بقى فيه استخدام بدري، بيرجع للشغل خلال حوالي 10 دقايق.
- **المهمة اللي خلصت مش بتتعمل مرتين.** لما فواعليه كتير يخلصوا مع بعض، كانت النتيجة اللي سجلها ما لحقش يتحفظ بتترمي، والمهمة تروح لحد تاني. دلوقتي النتيجة بتتسلّم في كل الأحوال.
- **التحديث بيسألك مرة واحدة.** بعد **حدّث دلوقتي** التطبيق بينزّله ويقفل ويفتح لوحده.
- **صفحات أوضح.** زرار **أصلح الآن** مش بيظهر لحد مفيش غير الوقت اللي هيحلّه. المهام اللي اتنقلت لحد تاني ليها فلتر في الشغل. المهمة اللي وقفت في نصها بتتقفل حتى لو صاحبها مشغول باللي بعدها. وأخبار GitHub رجعت تتحدّث.

**نسخة ويندوز ولينكس بقت 1.2.1 هي كمان.** النسخة التجريبية طلعت من 0.7.0 لمستوى الماك: نفس الـ5 أقسام، والفواعليه بيستلموا من بعض، والشغل الطويل، وGemini، ومستشار التصميم، واشتراك GLM وMiniMax، وCursor وVS Code وغيرهم كأساسي، والتعديلات تقدر تشوفها وترجع فيها. بتقولك لما تنزل نسخة جديدة، وإنت بتسطّبها بنفسك. المقارنات وشريط القوائم والإشعارات والجلسات السحابية على الماك بس دلوقتي. ملفات التثبيت مش موقّعة. [إيه اللي شغّال وإيه اللي اتجرّب](Docs/Windows-Linux.md)

### إيه الجديد في 1.2.0؟

دي أول نسخة تنزل للناس من بعد 0.7.1. لو جاي منها، كل اللي تحت لحد 0.8.0 جديد عليك.

- **الشغل الطويل بيكمّل بعد المحادثة.** تقدر تسلّم مئات الأجزاء مرة واحدة. بتتحفظ، وبيخلّصها برنامج مستقل مع كل الفواعليه الفاضيين. قفل المحادثة أو التطبيق مش بيوقفه. ولو كل الاشتراكات خلصت بيستنى ويكمّل لوحده، وبعد إعادة التشغيل بيكمّل أول ما التطبيق أو الأساسي يتفتح. الرئيسية بتوريك وصل لفين وتقدر توقفه مؤقتًا أو تلغيه.
- **أدوات المساعدين بتتحدّث لوحدها.** مرة في اليوم التطبيق بيدوّر على إصدار رسمي أحدث لكل أداة سطّبها هو. الجديد بياخد مكان القديم بين مهمتين، وبس لو شركته موقّعاه وبيشتغل على جهازك. الأدوات اللي سطّبتها بنفسك مش بنلمسها.
- **سجل مش بيكبر للأبد.** المهام والاستشارات والشغل الطويل اللي خلص بيفضلوا 90 يوم على الأقل، وأحدث 5,000 مهمة بتفضل مهما كانت قديمة.
- **بلّغ عن مشكلة.** الإعدادات بتكتبلك تقرير تقراه الأول. مفيهوش مشاريعك ولا ملفاتك ولا مهامك ولا حساباتك ولا مفاتيحك. التطبيق نفسه مش بيبعت حاجة: إنت بتنسخه أو تفتحه على GitHub.
- **شيل التطبيق بنضافة.** الإعدادات بتفصل الفريق عن Claude Code وCodex وGemini والمحررات، وبتشيل التعليمات اللي حطّتها عندهم، وتودّي التطبيق سلة المهملات. إعداداتك ومفاتيحك ما بتتمسحش إلا لو طلبت.
- **شوف المهمة غيّرت إيه، وارجع فيها.** أي مهمة خلصت وغيّرت ملفات بتوريك التعديل سطر بسطر قبل وبعد. زرار واحد بيرجّع الملفات زي ما كانت من غير Git، وتقدر ترجّع التعديل تاني. الملف اللي إنت عدّلته بعد المهمة مش بيتلمس. والنسخ القديمة بتفضل على جهازك 30 يوم.
- **اعرف فاضل كام من اشتراكاتك.** Codex وMiniMax بيوروا المستخدم من كل حد وميعاد ما بيبدأ من جديد، بأرقامهم هما. باقي المزوّدين مش بيدّوا الأرقام دي للتطبيقات بطريقة رسمية، فبنكتب «غير متاح» ونحط لينك حسابك بدل ما نخمّن.
- **اكتب ملاحظاتك على السطور.** دوس على أي سطر اتغيّر واكتب عايز إيه مختلف، وكل ملاحظاتك بتروح مرة واحدة للعامل اللي عمل التعديل.
- **الرئيسية بتقولك محتاجاك في إيه.** خانة واحدة فيها كل اللي مستنيك، من مفتاح ناقص لمهمة وقفت في نصها، وكل واحدة زرارها جنبها. وتحتها الفواعليه والشغل الطويل واللي الفريق عمله في آخر 7 أيام. وزرار **مين هيستلم لو حد وقف؟** بيوريك الترتيب دلوقتي من غير ما يبعت حاجة.
- **أول مهمة بجد.** التجهيز بينتهي بعامل بيعمل صفحة صغيرة في فولدر تدريب، وإنت بتفتحها وتشوف بنفسك إن الفريق شغّال.
- **5 أقسام بدل 12 صفحة.** الرئيسية والفريق والشغل والأدوات والإعدادات، والباقي تبويبات جواهم. الطابور المحلي القديم اتشال، ونتايجه المحفوظة لسه في السجل.

### إيه الجديد في 0.9.0؟

- **مفيش خصم من غير موافقتك.** المساعد اللي بالدفع حسب الاستخدام مش بياخد أي مهمة لحد ما تسمح بده من صفحة **القواعد**، حتى لو الفريق كله كده. والتطبيق بيقولك، ويعرض عليك تحوّل لاشتراكك.
- **Gemini في الفريق.** ينفع يبقى أساسي أو مستشار أو مستشار تصميم أو عامل. بيشتغل على اشتراك Google AI بتاعك من خلال أداة جوجل الرسمية Antigravity (الأمر `agy`)، والتطبيق بيسطّبها ويراجع توقيعها ويسجّل دخولك من المتصفح. ولو معاك مفتاح Gemini API تقدر تضيفه، وده بالدفع حسب الاستخدام.
- **مستشار التصميم.** دور مستقل للشاشات وتجربة المستخدم. الأساسي لازم يسلّمه أي جزء UI/UX، ولو حاول يعدّل ملف واجهة قبل ما يسأله بيقف. ولو المستشار مش جاهز، التطبيق والأساسي بيقولولك بدل ما يتعمل التصميم من غيره في صمت.
- **صفحة فريق جديدة.** كل دور في كارت لوحده، والفواعليه مترقّمين بترتيب استلام الشغل. شايف مين جاهز ومين في راحة، ومين على اشتراك ومين بالدفع. تقدر تختار مين في كل دور وتغيّر الموديل والترتيب من مكانك، ولو مساعد ناقصه حاجة زرارها في كارته.
- **«حوّل للاشتراك» بيحوّل فعلًا.** الزرار بيفتح المساعد على اشتراكه ويطلب مفتاح الاشتراك. مفتاح الدفع بالاستخدام مش بيتنقل للاشتراك، لأن MiniMax وZ.AI بيحاسبوا على حسب نوع المفتاح.
- **الفواعليه بيكتبوا في مشروعك على طول.** الأساسي عارف الفولدر اللي شغّال فيه مسموح ولا لأ. ولو مش مسموح، أول سطر في المحادثة بيقولك وبيقولك تسمح بيه منين.

### إيه الجديد في 0.8.1؟

- **الشغل ما بيقفش عند واحد.** لو فواعلي وصل حده أو فشل أو وقته خلص، بياخد راحة مؤقتة واللي بعده في ترتيبك بيستلم المهمة على طول ومعاها اللي اتعمل منها. وبيرجع لوحده. وقاعدة الدفع بتاعتك هي اللي بتحدد مين ينفع ياخد شغل، وشغل التصميم بيفضل مستني مستشار التصميم.
- **أكتر من فواعلي في نفس الوقت.** الوكيل الأساسي يقدر يقسّم المهمة ويشغّل اتنين أو أكتر مع بعض. كل جزء له ملفاته، ولو واحد وقف جزءه بيروح للباقيين، والنتيجة بترجع مجمّعة. تقدر تخليهم واحد في المرة من صفحة **القواعد**.
- **شايف مين بيعمل إيه.** الرئيسية فيها الفواعليه بالترتيب: مين شغّال وعلى أنهي جزء، ومين في راحة ولحد إمتى، ومين استلم مكانه.
- **التطبيق بيفحص نفسه.** أول ما تفتحه، وأي وقت من **فحص جاهزية النظام**، بيراجع نسخ التطبيق والأدوات الرسمية والربط مع الوكيل الأساسي وتسجيل الدخول وكل مساعد وفولدرات مشاريعك. كل خطوة بتقول إيه الجاهز وإيه الناقص، وجنبها زرار يحلّها.
- **وبينبّهك لو حاجة وقعت.** وهو شغّال بيراقب لو تسجيل دخول انتهى، أو مفتاح ما اتقراش، أو مساعد رجع للدفع بالاستخدام، أو الربط اتقطع، أو مهمة علّقت، أو مساعد بيفشل كذا مرة ورا بعض، أو فيه نسخة جديدة، ومعاه زرار **أصلح الآن**.
- **الاشتراكات بس، لو عايز.** المساعد اللي بالدفع حسب الاستخدام مش بياخد شغل طول ما في الفريق اشتراك أو موديل محلي. واختيار **الاشتراكات بس، من غير تكلفة زيادة** في صفحة **القواعد** بيمنعه خالص، ولو سمحت بيه بيسألك الأول.
- **نسخة واحدة وتحديث آمن.** لما تفتح نسخة أحدث، تقدر تحطها مكان المتسطّبة. القديمة بتروح الـTrash، وإعداداتك ومفاتيحك زي ما هي. والنسخة التانية ما بقتش تاخد الفريق أو المفاتيح.
- **GLM وMiniMax من أول إعداد.** اكتب مفتاح اشتراكك هناك وجرّبه في ساعتها.
- **أسباب مفهومة.** لو عامل وقف أو مفتاح اترفض، التطبيق بيقولك ليه بالعربي. ولو مفيش حد يقدر ياخد المهمة، Claude Code بيعرف إيه الناقص ويقولك.
- **الإعدادات ما بتستناش.** تقدر تحفظ مساعد أو تشيل إذن مشروع ومساعد تاني شغّال.
- **حدود ما بتعطلش الشغل.** MiniMax بيبدأ بـ5000 طلب في اليوم، والموديلات المحلية بـ10000، وباقي خدمات الدفع بالاستخدام بـ500. ولو MiniMax أو مساعد محلي لسه على الـ100 القديمة، بنرفعها مرة واحدة. والحد اللي إنت اخترته بيفضل زي ما هو.

### إيه الجديد في 0.8.0؟

- **Claude Code بيوزّع الشغل بجد.** التطبيق بيضيف hooks في `~/.claude/settings.json`. كل طلب بيوصل ومعاه أمر التوزيع، وأي تعديل مباشر في مشروع موافق عليه بيقف لحد ما Claude يوزّع أو إنت تسمح. التعديلات الصغيرة بتعدّي. تقدر تقفلها من صفحة **القواعد**.
- **وكمان Codex والمحررات اللي بتسمح بكده.** Codex وCursor (بقى اسمه كمان Grok Build) وVS Code مع GitHub Copilot وDevin Desktop (كان Windsurf) بياخدوا نفس القواعد في إعداداتهم. Codex بيشغّلها بعد ما توافق عليها جوّاه مرة واحدة، والتطبيق بيقولك طول ما هو مستني. ولو البرنامج مش بيعرف يسألك من نفسه، الموديل بيسألك في المحادثة وردّك بيفتح له التعديل. Zed وأي برنامج MCP تاني مفيهمش القواعد دي، فبياخدوا تعليمات بس وممكن يتخطّوا الفريق. والتطبيق بيقولك ده قبل ما تختار.
- **أي برنامج بيدعم MCP ينفع يقود الفريق.** اختار **أداة تانية** في الإعداد وانسخ الإعدادات والأمر والتعليمات الجاهزة. ولو البرنامج بيبطّل يستنى بعد دقيقة، الشغل بيكمّل والموديل بيرجع ياخد النتيجة.
- **وبتشوف ده بعينك.** Claude Code بيقولك مين جاهز أول الجلسة، ومين اللي عمل الشغل في الآخر. والرئيسية بتقول متوصل ولا لأ واتوزّع إيه. وكل مهمة فيها الملفات اللي اتغيّرت فعلًا.
- **بيصلّح نفسه.** لما يفتح بيسطّب أي أداة رسمية ناقصة أو تالفة، ويرجّع ملف التشغيل والـhooks. وزرار **صلّح كل حاجة** بيرجّع ربط الوكيل الأساسي كمان. تسجيل الدخول والمفاتيح عليك إنت.
- **اشتراك GLM وMiniMax.** مفتاح الاشتراك بيشتغل من خلال Claude Code، وده من الأدوات اللي الاشتراكات دي بتدعمها، بدل الـAPI المدفوع بالاستخدام.

### إيه الجديد في 0.7.1؟

- **الفريق الأول.** الوكيل الأساسي بقى مطلوب منه يستخدم الفريق قبل ما يغيّر ملفات. ولو سياسة المستشار **مهم**، المحرك بيرفض أول تفويض على المشروع في الجلسة لحد ما يحاول يستشير المستشار. ولو المستشار فشل أو مشغول، الشغل بيكمّل عادي.
- **نسخة تجريبية لـ Windows وLinux.** [ملفات التثبيت](https://github.com/daxowapp/fawaly/releases/tag/desktop-v0.7.0) متاحة. مش موقّعة، فـ Windows SmartScreen هيحذّرك.

### إيه الجديد في 0.7.0؟

- **المهارات.** ثبّت مهارة أو قالب تعليمات لمشروع واحد أو لكل المشاريع المحلية. شوف اللي متسطّب وأي تعارض محتمل قبل التثبيت.
- **أخبار المطوّرين.** اقرأ الخبر من مصدره، احفظه، وجهّز منه طلب عملي تناقشه مع الفريق.
- **OpenRouter.** اربط حسابك من المتصفح أو بمفتاحك، وابحث عن الموديل واختاره من جوّه التطبيق.
- **تجهيز أسهل.** اربط حساباتك، وشوف المساعدين المحفوظين في مكان واحد، وظبّط ترتيب التفويض. التثبيت الجديد بيبدأ بالإنجليزي وتقدر تغيّره للعربي.

التجهيز بيتم من واجهة التطبيق: اختيار الفريق، تجهيز الأدوات الرسمية، تسجيل دخول من متصفح الخدمة، وربط الفريق. المستخدم العادي مش محتاج يكتب أوامر Terminal. تختار فولدر المشروع عشان تسمح للعمال بتعديله، والأساسي لازم يراجع الشغل قبل اعتماده.

النسخة موقّعة وموثّقة من Apple، وتشتغل على macOS 14 أو أحدث. فك الضغط وانقل Sudo Interns لفولدر Applications وافتحه من هناك. [نزّل نسخة الماك](https://github.com/daxowapp/fawaly/releases/tag/v1.2.1).

الرخصة AGPLv3 أو أحدث بتضمن حقوق الاستخدام والتعديل والمشاركة، وبترجع حق الوصول للمصدر لمستخدمي النسخ الموزعة والخدمات المعدّلة حسب شروطها. بنشجّع كل تحسين يرجع هنا للمجتمع؛ إرسال Pull Request مش شرط إجباري في الرخصة، والتعديلات الخاصة مش لازم تتحول تلقائيًا لمشروع عام.

## Help build it

Useful bug reports, accessible Arabic copy, onboarding feedback, security reviews, tests, and small focused fixes all help. Read [CONTRIBUTING.md](CONTRIBUTING.md), [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md), and [SECURITY.md](SECURITY.md). Please remove credentials and private project content from reports.

Original idea and name: **[Ahmed Nagdy — أحمد نجدي](https://nagdy.me/)**. We developed and expanded his idea into a native Mac app; our thanks for the original idea and name. Development and reconstruction: **Daxow and contributors**. This is an independent project, not an official OpenAI, Anthropic, or Moonshot product. Provider names and trademarks belong to their owners. [Third-party notices](THIRD_PARTY_NOTICES.md).
