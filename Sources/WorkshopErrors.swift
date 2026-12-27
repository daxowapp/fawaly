import Foundation

/// Arabic for the errors a user can meet in the app. Errors only an agent or a file
/// check sees stay in English, and so does what a service itself said.
extension WorkshopCopy {
    static let errors: [String: String] = [
        // Installing and opening the app
        "This is a second copy of the app. Quit it and open the installed one.": "دي نسخة تانية من التطبيق. اقفلها وافتح المتسطّبة.",
        "The other copy of the app is still open. Close any window it is showing, then quit it.": "النسخة القديمة من التطبيق لسه مفتوحة. اقفل أي نافذة ظاهرة فيها وبعدين اقفلها هي، والجديدة هتاخد مكانها.",
        "The app could not be verified. Download it again.": "ما قدرناش نتأكد إن نسخة التطبيق سليمة. نزّلها تاني.",
        "Another app uses this name in Applications. Move it first.": "فيه تطبيق تاني بنفس الاسم في فولدر Applications. انقله من هناك الأول.",
        "Move Fawaly to Applications and open it there before connecting your team.": "انقل التطبيق لفولدر Applications وافتحه من هناك، وبعدها وصّل الفريق.",
        "The Fawaly application could not be located.": "ما لقيناش مكان التطبيق على الماك. افتحه من فولدر Applications.",
        "Finish active work before updating Sudo Interns.": "استنى لحد ما الشغل اللي شغّال يخلص، وبعدها حدّث التطبيق.",
        "The local work log could not be opened.": "سجل الشغل المحلي ما اتفتحش.",
        "Your settings were saved by a newer version of the app. Update the app to open them.": "إعداداتك محفوظة بنسخة أحدث من التطبيق. حدّث التطبيق عشان تفتحها.",
        "Long work could not be saved or loaded.": "ما قدرناش نحفظ الشغل الطويل أو نقراه. جرّب تاني.",
        "Long work was paused, but a part of it is still under way. Try again when it finishes.": "وقّفنا الشغل الطويل، بس فيه جزء منه لسه بيخلص. جرّب تاني لما يخلص.",
        "The saved keys could not be removed from Keychain. Remove them in Keychain Access.": "ما قدرناش نمسح المفاتيح من Keychain. امسحها بنفسك من تطبيق Keychain Access.",
        "This task can no longer be taken back.": "المهمة دي ما بقاش ينفع نرجع فيها.",
        "Some of these files changed after this task.": "فيه ملفات من دي اتغيّرت بعد المهمة دي.",
        "A project file could not be put back. Everything is as it was.": "فيه ملف ما قدرناش نرجّعه، فسيبنا كل حاجة زي ما كانت.",
        "The project folder could not be read.": "فولدر المشروع ما اتقراش. اتأكد إنه لسه مكانه.",
        "The saved project versions are being tidied. Retry in a moment.": "بنرتّب النسخ المحفوظة دلوقتي. جرّب تاني بعد لحظة.",
        "This long work is no longer saved.": "الشغل الطويل ده ما بقاش محفوظ.",
        // Busy
        "The worker answered but did not make the page. Try again.": "العامل ردّ بس ما عملش الصفحة. جرّب تاني.",
        "A task is running, and this change affects the whole team. Wait for it to finish, or stop it from the Work page, then try again.": "فيه مهمة شغّالة دلوقتي، والتغيير ده بيأثر على الفريق كله. استنى لحد ما تخلص، أو وقّفها من صفحة الشغل، وبعدها جرّب تاني.",
        "This project is already in use by another task. Retry when it finishes.": "فيه مهمة تانية شغّالة في المشروع ده دلوقتي. استنى لما تخلص وجرّب تاني.",
        "This assistant is already in use. Retry when its current task finishes.": "المساعد ده شغّال في مهمة دلوقتي. استنى لحد ما يخلص، أو وقّفها من صفحة الشغل.",
        "Fawaly is changing its configuration. Retry after setup finishes.": "الفواعلي بيغيّر إعداداته دلوقتي. جرّب تاني بعد لحظة.",
        "A comparison is still active. Wait for it to finish.": "فيه مقارنة لسه شغّالة. استنى لحد ما تخلص.",
        // Preparing the tools
        "The service folder could not be prepared.": "فولدر الخدمة ما اتجهّزش. راجع المساحة الفاضية على الماك وجرّب تاني.",
        "The official service download could not be verified.": "ما قدرناش نتأكد إن الملف اللي نزل هو الرسمي. جرّب تاني.",
        "The download did not pass its integrity check. Please retry.": "الملف اللي نزل مش سليم. جرّب تاني.",
        "The downloaded service could not be verified or prepared.": "الملف نزل، بس ما قدرناش نتأكد منه أو نجهّزه. جرّب تاني.",
        "The downloaded service is not a regular executable.": "الملف اللي نزل مش برنامج سليم. جرّب تاني.",
        "The official download service is unavailable. Please retry.": "موقع التنزيل الرسمي مش بيرد. راجع الإنترنت وجرّب تاني.",
        "The official service manifest is incomplete.": "بيانات التنزيل الرسمية ناقصة. جرّب تاني بعد شوية.",
        "The official Claude Code version could not be read.": "ما قدرناش نعرف آخر نسخة رسمية من Claude Code. جرّب تاني.",
        "Claude Code is unavailable for this Mac.": "مفيش نسخة من Claude Code للماك ده.",
        "The service could not be located after preparation.": "التجهيز خلص بس البرنامج مش موجود. جرّب تاني.",
        // Signing in
        "This service needs to be prepared first.": "الخدمة دي محتاجة تتجهّز الأول.",
        "Sign-in was not completed. You can retry from this screen.": "تسجيل الدخول ما كملش. تقدر تجرّب تاني من هنا.",
        "The service has not confirmed your sign-in yet.": "الخدمة لسه ما أكدتش تسجيل دخولك. استنى لحظة وجرّب تاني.",
        "Sign-in has not been confirmed. Please retry.": "تسجيل الدخول ما اتأكدش. جرّب تاني.",
        "Sign-in timed out. Please try again.": "وقت تسجيل الدخول خلص. جرّب تاني.",
        "The sign-in process could not be started or monitored.": "تسجيل الدخول ما بدأش. جرّب تاني.",
        "Sign-out could not be completed. Please retry.": "تسجيل الخروج ما كملش. جرّب تاني.",
        "The service sign-in folder could not be prepared.": "فولدر تسجيل الدخول ما اتجهّزش. جرّب تاني.",
        "Prepare your primary agent first.": "جهّز الأجنت الأساسي الأول.",
        "Prepare your primary agent in Fawaly setup first.": "جهّز الأجنت الأساسي من إعداد الفواعلي الأول.",
        "The primary agent’s session could not be opened.": "جلسة الأجنت الأساسي ما اتفتحتش.",
        "Secure sign-in could not be prepared.": "تسجيل الدخول الآمن ما اتجهّزش. جرّب تاني.",
        "Invalid sign-in callback. No account was connected.": "رد تسجيل الدخول مش سليم. مفيش حساب اتربط.",
        "Open your browser to connect OpenRouter.": "افتح المتصفح عشان تربط OpenRouter.",
        "The local sign-in callback could not start.": "تسجيل الدخول ما قدرش يستقبل رد المتصفح. جرّب تاني.",
        "OpenRouter sign-in timed out. Try again.": "وقت تسجيل الدخول في OpenRouter خلص. جرّب تاني.",
        "OpenRouter authorization could not be completed. Try again or use an API key.": "الربط بـOpenRouter ما كملش. جرّب تاني أو استخدم مفتاح API.",
        // Connecting the team
        "Connection cancelled. You can retry.": "إنت لغيت الربط. تقدر تجرّب تاني.",
        "The team launcher was changed outside Fawaly. Review it before reconnecting.": "ملف تشغيل الفريق اتعدّل من برّه الفواعلي. راجعه قبل ما تربط تاني.",
        "A different Fawaly team connection already exists. Open your agent’s MCP settings to review it before reconnecting.": "فيه ربط تاني باسم الفواعلي موجود من قبل. راجعه في إعدادات MCP عند الأجنت قبل ما تربط تاني.",
        "The previous team connection could not be migrated. Please retry.": "الربط القديم ما اتنقلش. جرّب تاني.",
        "The team connection could not be saved in your primary agent. Please retry.": "ربط الفريق ما اتحفظش عند الأجنت الأساسي. جرّب تاني.",
        "The primary agent has not confirmed its team settings. Please retry.": "الأجنت الأساسي ما أكدش إعدادات الفريق. جرّب تاني.",
        "The team connection was saved, but its engine check failed. Please retry.": "الربط اتحفظ، بس فحص تشغيله فشل. جرّب تاني.",
        "Claude Code's settings file could not be read, so it was left as it is. Fix ~/.claude/settings.json and retry.": "ملف إعدادات Claude Code ما اتقراش، فسبناه زي ما هو. صلّح \u{2066}~/.claude/settings.json\u{2069} وجرّب تاني.",
        "Gemini's settings could not be read, so they were left as they are. Fix the files in ~/.gemini/config and retry.": "إعدادات Gemini ما اتقرتش، فسبناها زي ما هي. صلّح الملفات اللي في \u{2066}~/.gemini/config\u{2069} وجرّب تاني.",
        "Claude Desktop settings could not be read safely.": "إعدادات Claude Desktop ما اتقرتش.",
        "Claude Desktop has invalid MCP settings. Review them before reconnecting.": "إعدادات MCP في Claude Desktop فيها غلط. راجعها قبل ما تربط تاني.",
        "Claude Desktop has an invalid Fawaly connection.": "ربط الفواعلي في Claude Desktop مش سليم.",
        "Claude Desktop has a different Fawaly connection that overrides the Code tab. Review that named connection in Claude’s settings before reconnecting; other connections were preserved.": "في Claude Desktop ربط تاني باسم الفواعلي بيغطّي على ربط صفحة Code. راجعه في إعدادات Claude قبل ما تربط تاني. باقي الربط زي ما هو.",
        "Codex settings could not be read. Check your agent’s settings and retry.": "إعدادات Codex ما اتقرتش. راجعها وجرّب تاني.",
        "Codex could not save the team’s task duration. Please retry setup.": "مدة المهام ما اتحفظتش عند Codex. جرّب الإعداد تاني.",
        "Codex did not finish saving the team’s task duration. Please retry setup.": "Codex ما كملش حفظ مدة المهام. جرّب الإعداد تاني.",
        "Choose a different agent for each team role.": "اختار أجنت مختلف لكل دور في الفريق.",
        // Keys and services
        "No key is saved for this service. Enter it on the Accounts page.": "مفيش مفتاح محفوظ للخدمة دي. اكتبه من صفحة الحسابات.",
        // As earlier versions said it, in tasks that are still in the history.
        "No key is saved for this service. Enter it in Assistants & plans.": "مفيش مفتاح محفوظ للخدمة دي. اكتبه من صفحة الحسابات.",
        "Keychain access is unavailable. In Fawaly, open Accounts, manage this service, and choose Save & test to approve access or enter its key again. No provider request was sent.": "الماك مش سامح نقرا المفتاح المحفوظ. من صفحة الحسابات افتح الخدمة واضغط حفظ واختبار عشان توافق، أو اكتب المفتاح تاني. ما اتبعتش أي طلب.",
        "Background Keychain access could not be prepared. Open Fawaly and retry from the account editor.": "الماك ما سمحش نستخدم المفتاح في الخلفية. افتح إعدادات الخدمة واحفظ المفتاح تاني.",
        "This is your pay-per-use key. Enter the key from your MiniMax subscription page.": "ده مفتاح الدفع بالاستخدام نفسه. حط المفتاح اللي في صفحة اشتراكك في MiniMax.",
        "The sign-in check did not finish. Check again.": "فحص تسجيل الدخول ما كملش. افحص تاني.",
        "Enter a valid service key.": "المفتاح اللي كتبته مش سليم. انسخه تاني كامل.",
        "Enter this service's key first.": "اكتب مفتاح الخدمة الأول.",
        "Add this service’s key in Fawaly.": "ضيف مفتاح الخدمة دي في الفواعلي.",
        "The service key is invalid.": "مفتاح الخدمة مش سليم.",
        "The service key could not be saved in Keychain.": "المفتاح ما اتحفظش في Keychain. جرّب تاني ووافق على طلب الماك.",
        "The service key could not be updated in Keychain.": "المفتاح الجديد ما اتحفظش في Keychain. جرّب تاني ووافق على طلب الماك.",
        "The service key could not be removed from Keychain.": "المفتاح ما اتمسحش من Keychain. جرّب تاني.",
        "This service has no subscription plan the app can use.": "الخدمة دي مفيهاش اشتراك التطبيق يقدر يستخدمه.",
        "Enter a service URL.": "اكتب رابط الخدمة.",
        "Choose a valid HTTPS service endpoint, model and request limits. HTTP is allowed only on this Mac.": "راجع رابط الخدمة والموديل وحدود الطلبات. الرابط لازم يبدأ بـhttps، وhttp مسموح للسيرفر المحلي بس.",
        "Local assistants must use a loopback address on this Mac.": "المساعد المحلي لازم يستخدم عنوان على الماك نفسه، زي localhost.",
        "This provider must use its official API host. Choose a custom service for another host.": "الخدمة دي لازم تستخدم رابطها الرسمي. لو عندك رابط تاني، اختار خدمة مخصصة.",
        "A subscription must use the provider's official plan address.": "الاشتراك لازم يستخدم الرابط الرسمي بتاعه.",
        "OpenRouter must use its official chat endpoint.": "OpenRouter لازم يستخدم الرابط الرسمي بتاعه.",
        "Invalid assistant configuration file.": "ملف إعدادات المساعدين مش سليم.",
        "Duplicate assistant configuration.": "المساعد ده متسجّل مرتين في الإعدادات.",
        "The provider model list is unavailable. Keep the configured model.": "قائمة الموديلات مش متاحة دلوقتي. كمّل بالموديل المكتوب.",
        "This assistant reached your local daily API-request cap. Change the cap in Fawaly or wait until the next UTC day. No fallback was sent.": "المساعد وصل حد الطلبات اليومي اللي إنت حاطه. زوّده من إعداداته أو استنى لبكرة. ما اتبعتش طلب بديل.",
        "The service returned an invalid HTTP response.": "رد الخدمة مش مفهوم. جرّب تاني.",
        "The service returned invalid JSON.": "رد الخدمة مش مفهوم. جرّب تاني.",
        "The service response exceeded 2 MB.": "رد الخدمة أكبر من المسموح.",
        "No assistant response was returned.": "الخدمة ما رجّعتش أي رد.",
        "No assistant content was returned.": "الخدمة ما رجّعتش أي رد.",
        "No usable final response was returned.": "الخدمة ما رجّعتش رد ينفع نستخدمه.",
        "The API worker reached its time limit. Review any partial edits.": "العامل عدّى الوقت المسموح للمهمة. راجع أي تعديلات ما كملتش.",
        "The API worker reached its round limit. Review partial edits before continuing.": "العامل خلّص عدد الجولات المسموح. راجع أي تعديلات ما كملتش قبل ما تكمّل.",
        "The worker conversation reached its size limit.": "المحادثة مع العامل وصلت أقصى حجم. قسّم المهمة لأجزاء أصغر.",
        "The service reached its reply limit before finishing. Any earlier edits need review. Shorten or split the task, or raise this assistant's reply limit in Fawaly if its model allows more.": "رد الخدمة وصل حده قبل ما يخلص. راجع أي تعديلات اتعملت، وقسّم المهمة أو زوّد حد الرد من إعدادات المساعد لو الموديل بيسمح.",
        // Starting workers
        "The worker was closed before it finished.": "برنامج العامل اتقفل قبل ما يخلّص.",
        "Open Fawaly Services and connect Kimi.": "اربط Kimi من صفحة الحسابات.",
        "Open Fawaly Services and connect Claude Code.": "اربط Claude Code من صفحة الحسابات.",
        "Open Fawaly Services and connect Codex.": "اربط Codex من صفحة الحسابات.",
        "Connect this assistant in Fawaly first.": "اربط المساعد ده في الفواعلي الأول.",
        "Fawaly could not start the worker process.": "العامل ما بدأش. جرّب تاني.",
        "Fawaly lost the worker process.": "الاتصال بالعامل اتقطع. راجع المشروع قبل ما تجرّب تاني.",
        "The worker exceeded its output limit.": "رد العامل أكبر من المسموح. قسّم المهمة لأجزاء أصغر.",
        "The worker sandbox could not start. The request was stopped.": "بيئة العامل المعزولة ما بدأتش، فالطلب اتوقف.",
        "This task is already finished or belongs to a different primary.": "المهمة دي خلصت خلاص أو تبع أجنت أساسي تاني.",
        "Team activity could not be saved or loaded.": "سجل شغل الفريق ما اتحفظش أو ما اتقراش.",
        "Fawaly could not read its Claude Code token from Keychain.": "الماك مش سامح نقرا دخول Claude Code المحفوظ.",
        "Workspace access is off. Choose and approve this project folder from the Fawaly home screen first.": "الوصول للمشاريع مقفول. اختار فولدر المشروع ووافق عليه من الصفحة الرئيسية الأول.",
        "Choose a specific, existing project folder.": "اختار فولدر مشروع محدد وموجود.",
        "The project folder is unavailable.": "فولدر المشروع مش موجود.",
        "The list of approved projects could not be opened.": "قائمة المشاريع الموافق عليها ما اتفتحتش.",
        // Settings
        "Invalid worker model identifier.": "اسم الموديل مش سليم.",
        "Choose valid advisor rounds and timeout.": "راجع عدد جولات المستشار ووقته.",
        "An access key must be on one line.": "المفتاح لازم يكون في سطر واحد.",
        "Enter a full HTTPS chat-completions endpoint without a query or credentials.": "اكتب رابط https كامل للخدمة، من غير بيانات دخول جواه.",
        "Enter a model ID of at most 128 bytes.": "اكتب اسم موديل أقصر.",
        "Choose a timeout from 1 to 3600 seconds and an order of assigned workers.": "اختار وقت من ثانية لحد ساعة، وترتيب للفواعلي اللي في فريقك.",
        "Gemini's model list could not be read.": "قائمة موديلات Gemini ما اتقرتش. اتأكد إنك مسجّل دخولك.",
        "Kimi’s saved model list could not be read.": "قائمة موديلات Kimi المحفوظة ما اتقرتش.",
        "The settings file is too large.": "ملف الإعدادات أكبر من المسموح.",
        "The settings backup is invalid or uses a newer format.": "نسخة الإعدادات مش سليمة أو من إصدار أحدث.",
        "Invalid preferences backup.": "نسخة الإعدادات مش سليمة.",
        "Choose a real preferences folder.": "اختار فولدر حقيقي للمزامنة.",
        "The preferences sync document could not be read.": "ملف المزامنة ما اتقراش.",
        "The preferences sync document could not be opened safely.": "ملف المزامنة ما اتفتحش.",
        "Preferences changed on another Mac. Review the incoming revision before sharing yours.": "الإعدادات اتغيّرت على ماك تاني. راجع النسخة الجاية قبل ما تشارك بتاعتك.",
        "The shared revision was removed. Choose the sync folder again to share your preferences.": "النسخة المشتركة اتمسحت. اختار فولدر المزامنة تاني.",
        "iCloud has conflicting preference versions. Resolve the document conflict before syncing.": "iCloud فيه نسختين مختلفتين من الإعدادات. اختار واحدة منهم قبل المزامنة.",
        // Comparisons
        "Choose two different assistants.": "اختار مساعدين مختلفين.",
        "Choose the Git repository’s root folder.": "اختار الفولدر الرئيسي لمشروع Git.",
        "Commit the project before comparing assistants.": "اعمل commit للمشروع قبل المقارنة.",
        "Describe the comparison task in no more than 30 KB.": "اكتب مهمة المقارنة بشكل أقصر.",
        "The committed project is too large for a comparison snapshot (128 MB maximum).": "المشروع أكبر من المسموح للمقارنة (128 ميجا).",
        "Choose a finished result and describe what you reviewed before choosing a winner.": "اختار نتيجة خلصت، واكتب راجعت إيه قبل ما تختار الأفضل.",
        "This comparison has already finished.": "المقارنة دي خلصت خلاص.",
        // Skills
        "A skill download did not match its pinned checksum. Nothing was installed.": "ملف المهارة اللي نزل مش مطابق للأصلي. ما اتسطّبش حاجة.",
        "This package is already installed. Existing files were preserved.": "المهارة دي متسطّبة بالفعل. ملفاتك زي ما هي.",
        "This project already has a skill with the same name, possibly in another folder. It was preserved.": "المشروع فيه مهارة بنفس الاسم. سبناها زي ما هي.",
        "An existing instruction section differs. Review it before installing.": "فيه تعليمات موجودة مختلفة عن اللي هنضيفها. راجعها قبل التثبيت.",
        "The installation scope changed. Review the destination again.": "مكان التثبيت اتغيّر. راجعه تاني."
    ]

    private static let refusal = [
        ("The service rejected the key. Check it on the Accounts page.", "الخدمة رفضت المفتاح. راجعه من صفحة الحسابات."),
        ("The service rejected the key. Check it in Assistants & plans.", "الخدمة رفضت المفتاح. راجعه من صفحة الحسابات."),
        ("The account has no balance left.", "رصيد الحساب خلص."),
        ("The service does not know this address or model.", "الخدمة مش عارفة الرابط أو الموديل ده."),
        ("The account reached a limit at the service, or its balance ran out.", "الحساب وصل حد عند الخدمة، أو رصيده خلص."),
        ("The service has a problem on its side. Try again later.", "فيه مشكلة عند الخدمة نفسها. جرّب بعد شوية."),
        ("Check the key, model or provider limits.", "راجع المفتاح أو الموديل أو حدود الخدمة."),
        (" It said: ", " وده ردها: ")
    ]

    /// What an API assistant reports when its service answers with an error.
    static func refused(_ message: String) -> String? {
        guard message.range(of: #"^[^\n]{1,40} returned HTTP \d{3}\. "#, options: .regularExpression) != nil else { return nil }
        return refusal.reduce(message.replacingOccurrences(of: #" returned HTTP (\d{3})\."#, with: " رفضت الطلب (HTTP $1).", options: .regularExpression)) { text, pair in
            guard let range = text.range(of: pair.0) else { return text }
            return text.replacingCharacters(in: range, with: pair.1)
        }
    }

    /// An Arabic sentence that opens with a Latin name is otherwise laid out left to right.
    static func ordered(_ text: String) -> String {
        guard let first = text.unicodeScalars.first(where: \.properties.isAlphabetic), !arabicLetters.contains(first.value),
              text.unicodeScalars.contains(where: { arabicLetters.contains($0.value) }) else { return text }
        return "\u{200F}" + text
    }
    /// Facts on one line. In Arabic each keeps its own direction, so a Latin name or a
    /// number does not pull its neighbours out of order.
    static func line(_ facts: [String], arabic: Bool) -> String {
        arabic ? "\u{200F}" + facts.map { "\u{2068}" + $0 + "\u{2069}" }.joined(separator: " · ") : facts.joined(separator: " · ")
    }
    /// Names inside a sentence, in the order they were given.
    static func names(_ names: [String], arabic: Bool) -> String {
        arabic ? names.map { "\u{2068}" + $0 + "\u{2069}" }.joined(separator: "، ") : names.joined(separator: ", ")
    }
    /// Something the user looks for or types as it stands: never broken over two lines,
    /// and never mixed up with the sentence around it.
    static func whole(_ word: String) -> String {
        "\u{2066}" + word.replacingOccurrences(of: "/", with: "/\u{2060}").replacingOccurrences(of: "-", with: "-\u{2060}") + "\u{2069}"
    }
    static func number(_ count: Int) -> String { count.formatted(.number.locale(Locale(identifier: "en_US"))) }
    private static let arabicLetters = UInt32(0x0600)...0x06FF
}
