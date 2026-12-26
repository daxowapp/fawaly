import Foundation

/// Friendly workshop copy. Action labels, permissions and billing facts stay explicit.
enum WorkshopCopy {
    static let englishName = "Sudo Interns"
    static let tagline = "Overprompted. Underpaid."
    static func integrationName(arabic: Bool) -> String { arabic ? "الفواعلي (Fawaly)" : "Sudo Interns (Fawaly)" }
    static func brand(_ text: String) -> String { text.replacingOccurrences(of: "Fawaly", with: englishName) }
    static func text(_ arabicText: String, _ englishText: String, arabic: Bool) -> String {
        if let copy = voice[englishText] { return arabic ? ordered(copy.ar) : brand(copy.en) }
        return arabic ? ordered(arabicText) : brand(englishText)
    }
    /// Dates follow the workshop's language, not the Mac's. Mixed, they come out scrambled.
    static func time(_ date: Date, arabic: Bool, year: Bool = true) -> String {
        let english = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en_US")
        let style = Date.FormatStyle(locale: arabic ? Locale(identifier: "ar_EG@numbers=latn") : english).day().month().hour().minute()
        return date.formatted(year ? style.year() : style)
    }
    static func clock(_ date: Date, arabic: Bool) -> String {
        let english = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en_US")
        return date.formatted(Date.FormatStyle(locale: arabic ? Locale(identifier: "ar_EG@numbers=latn") : english).hour().minute())
    }
    /// With its day unless that is today, so that next week's time is not read as tonight's.
    static func moment(_ date: Date, arabic: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now) ? clock(date, arabic: arabic) : day(date, arabic: arabic) + (arabic ? "، " : ", ") + clock(date, arabic: arabic)
    }
    /// Arabic counts one, two, a few and many in different words.
    static func files(_ count: Int, arabic: Bool) -> String {
        guard arabic else { return "\(count) file\(count == 1 ? "" : "s")" }
        return switch count { case 1: "ملف واحد"; case 2: "ملفين"; case _ where (3...10).contains(count % 100): "\(count) ملفات"; default: "\(count) ملف" }
    }
    static func day(_ date: Date, arabic: Bool) -> String {
        date.formatted(Date.FormatStyle(locale: Locale(identifier: arabic ? "ar_EG@numbers=latn" : "en_US")).weekday(.wide).day().month(.wide))
    }
    /// The engine words its errors in English, because agents read them too. The ones a
    /// user meets while a task runs are shown in the workshop's language.
    static func problem(_ error: Error, arabic: Bool) -> String { report(error.localizedDescription, arabic: arabic) }

    /// The same for an error saved as a task's result. What a service itself said stays
    /// in its own words.
    static func report(_ message: String, arabic: Bool) -> String {
        guard arabic else { return message }
        if let known = errors[message] ?? refused(message) { return ordered(known) }
        if message.hasSuffix(partialEdits.en), let known = errors[String(message.dropLast(partialEdits.en.count))] { return ordered(known) + partialEdits.ar }
        if PlanLimit.names(message), message.hasPrefix(WorkerProcess.stoppedPrefix) {
            return ordered("حد الاشتراك خلص عند العامل ده لحد ما يتجدّد. دخوله سليم. ده اللي قاله: ") + message.dropFirst(WorkerProcess.stoppedPrefix.count).replacingOccurrences(of: partialEdits.en, with: "")
        }
        for (english, translated) in stopped where message.hasPrefix(english) {
            return ordered(translated) + message.dropFirst(english.count).replacingOccurrences(of: partialEdits.en, with: partialEdits.ar)
        }
        return message
    }
    /// The part of a saved error that the app wrote, or nil. What follows it can quote a
    /// service or a project, so it is left out.
    static func own(_ message: String) -> String? {
        let message = message.hasSuffix(partialEdits.en) ? String(message.dropLast(partialEdits.en.count)) : message
        if errors[message] != nil { return message }
        return stopped.map(\.0).first(where: message.hasPrefix).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ": ")) }
    }
    private static let partialEdits = (ar: " راجع المشروع، ممكن يكون فيه تعديلات ما كملتش.", en: " Review the workspace for partial edits.")
    private static let stopped = [
        (WorkerProcess.stoppedPrefix, "العامل اتوقف. ده اللي قاله: "),
        ("The worker exited before returning a result. Check its isolated sign-in and CLI version.", "العامل اتوقف قبل ما يرجّع نتيجة. راجع تسجيل دخوله من صفحة الحسابات."),
        ("The worker exceeded its time limit.", "العامل عدّى الوقت المسموح للمهمة. تقدر تزوّده من صفحة القواعد."),
        ("The worker rejected its isolated sign-in. Reconnect it in Services.", "تسجيل دخول العامل اترفض. اربطه تاني من صفحة الحسابات."),
        ("Stopped by the user. Review any partial changes before continuing.", "إنت وقّفت المهمة. راجع أي تعديلات ما كملتش.")
    ]
    /// A smile where nothing has to be understood or decided. Instructions, buttons and
    /// states are always said plainly.
    private static let voice: [String: (ar: String, en: String)] = [
        "Welcome to Fawaly": ("أهلًا بيك في الفواعلي. الخوذ جاهزة!", "Welcome to Sudo Interns. Hard hats on."),
        "No results match this search": ("البحث رجع فاضي. حتى الصبي دوّر تحت الترابيزة.", "No matches. We checked under the workbench too."),
        "No headlines to show": ("الجرنال فاضي هنا. المطبعة مش في إضراب.", "No headlines here. The printing press is fine.")
    ]
}
