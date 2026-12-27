import Foundation

/// How much of a subscription is used, in the provider's own numbers. Only a provider with
/// an official way to ask is asked. For the others nothing is shown rather than a guess.
struct PlanLimits: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        /// How long it runs, as five hours or a week. Nil where the provider does not say.
        let minutes: Int?
        /// 0 to 100.
        let used: Int
        let resets: Date?
    }
    var windows: [Window]
    var read = Date()

    /// Codex answers through its own program, and MiniMax through a documented address for
    /// plan keys. The sign-in itself is never read.
    static let readable: Set<EngineAgent> = [.codex, .minimax]

    /// The limits still running. One that has started over since it was read says nothing now.
    func current(_ now: Date = Date()) -> [Window] { windows.filter { $0.resets.map { $0 > now } ?? (now.timeIntervalSince(read) < 3_600) } }

    /// The one that holds the work back, and the last to start over where there are several.
    func usedUp(_ now: Date = Date()) -> Window? {
        current(now).filter { $0.used >= 100 }.max { ($0.resets ?? .distantPast) < ($1.resets ?? .distantPast) }
    }

    // MARK: Codex

    /// The three messages its documented app server needs. Nothing is sent to a model.
    static let codexRequest = [
        #"{"method":"initialize","id":0,"params":{"clientInfo":{"name":"sudo_interns","title":"Sudo Interns","version":"1.0"}}}"#,
        #"{"method":"initialized"}"#,
        #"{"method":"account/rateLimits/read","id":1}"#
    ].joined(separator: "\n") + "\n"

    /// Its reply among the other lines the server writes. Nil until a whole one is there.
    static func codexReply(_ output: String) -> [String: Any]? {
        for line in output.split(separator: "\n") where line.contains("\"id\"") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], object["id"] as? Int == 1 else { continue }
            return object
        }
        return nil
    }

    static func codex(_ output: String, now: Date = Date()) -> PlanLimits? {
        guard let result = codexReply(output)?["result"] as? [String: Any] else { return nil }
        let own = (result["rateLimitsByLimitId"] as? [String: Any])?["codex"] ?? result["rateLimits"]
        guard let limits = own as? [String: Any] else { return nil }
        let windows = ["primary", "secondary"].compactMap { name -> Window? in
            guard let window = limits[name] as? [String: Any], let used = (window["usedPercent"] as? NSNumber)?.doubleValue else { return nil }
            return Window(minutes: (window["windowDurationMins"] as? NSNumber)?.intValue, used: percent(used),
                          resets: (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
        }
        return windows.isEmpty ? nil : PlanLimits(windows: windows, read: now)
    }

    // MARK: MiniMax

    static let minimaxAddress = URL(string: "https://api.minimax.io/backend/account/token_plan/remains_percent")!

    static func minimax(_ data: Data, now: Date = Date()) -> PlanLimits? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["base_resp"] as? [String: Any])?["status_code"] as? Int == 0,
              let plans = object["model_remains"] as? [[String: Any]],
              let plan = plans.first(where: { $0["model_name"] as? String == "general" }) ?? plans.first else { return nil }
        func window(_ name: String, minutes: Int, end: String) -> Window? {
            // 1 is running, 2 is used up, and 3 has no limit.
            let status = (plan["current_\(name)_status"] as? NSNumber)?.intValue
            guard status != 3, let text = plan["current_\(name)_used_percent"] as? String,
                  let used = Double(text.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) else { return nil }
            return Window(minutes: minutes, used: status == 2 ? 100 : percent(used),
                          resets: (plan[end] as? NSNumber).flatMap { $0.doubleValue > 0 ? Date(timeIntervalSince1970: $0.doubleValue / 1_000) : nil })
        }
        let windows = [window("interval", minutes: 300, end: "end_time"), window("weekly", minutes: 10_080, end: "weekly_end_time")].compactMap { $0 }
        return windows.isEmpty ? nil : PlanLimits(windows: windows, read: now)
    }

    /// Any use at all shows as used, and only a plan with nothing left shows as used up.
    private static func percent(_ value: Double) -> Int { value.isFinite ? min(value < 100 ? 99 : 100, max(0, Int(min(value, 100).rounded(.up)))) : 0 }
}

/// Asks the providers. A failed read is no news about the assistant, so it only leaves the last numbers.
struct PlanLimitsReader: Sendable {
    let configuration: EngineConfiguration
    var execute: @Sendable (LoginCommand, TimeInterval) async throws -> LoginReply = { try await LoginProcess.run($0, timeout: $1) }
    var transport: @Sendable (URLRequest) async throws -> (Data, Int) = { try await APIHTTP.send($0) }
    var credential: @Sendable (APIAssistant) throws -> String = { try APIAssistantKeychain.read($0) }

    func read(_ agent: EngineAgent) async -> PlanLimits? {
        switch agent {
        case .codex:
            // Its own task may be renewing the sign-in now, and two at once can end it.
            guard configuration.isReady(.codex), !configuration.isWorking(.codex), var command = try? NativeSignIn(configuration: configuration).command(.codex, login: false) else { return nil }
            command.arguments = ["app-server", "-c", "cli_auth_credentials_store=\"file\""]
            command.input = PlanLimits.codexRequest
            command.finished = { PlanLimits.codexReply($0) != nil }
            guard let reply = try? await execute(command, 20) else { return nil }
            return PlanLimits.codex(reply.output)
        case .minimax:
            guard let assistant = try? APIAssistantStore(root: configuration.root).load(.minimax), assistant.enabled, assistant.usesPlan,
                  let key = try? credential(assistant), !key.isEmpty else { return nil }
            return await read(.minimax, key: key)
        default: return nil
        }
    }

    /// With a plan key that may not be saved yet.
    func read(_ agent: EngineAgent, key: String) async -> PlanLimits? {
        guard agent == .minimax else { return nil }
        var request = URLRequest(url: PlanLimits.minimaxAddress, timeoutInterval: 20)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        guard let (data, status) = try? await transport(request), status == 200 else { return nil }
        return PlanLimits.minimax(data)
    }
}

extension PlanLimits.Window {
    /// "5-hour limit", or its length where it is another one.
    func name(arabic: Bool) -> String {
        func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
        switch minutes {
        case 10_080: return text("حد الأسبوع", "Weekly limit")
        case 1_440: return text("حد اليوم", "Daily limit")
        case let minutes? where minutes > 0 && minutes % 1_440 == 0: return text("حد \(minutes / 1_440) يوم", "\(minutes / 1_440)-day limit")
        case let minutes? where minutes > 0 && minutes % 60 == 0: return text("حد \(minutes / 60) ساعات", "\(minutes / 60)-hour limit")
        default: return text("حد الاشتراك", "Plan limit")
        }
    }

    /// Without its day only while the time cannot be mistaken for another day's.
    func renewal(arabic: Bool, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let resets else { return nil }
        let time = WorkshopCopy.clock(resets, arabic: arabic)
        if calendar.isDate(resets, inSameDayAs: now) { return WorkshopCopy.text("بيبدأ من جديد \(time)", "starts over at \(time)", arabic: arabic) }
        let day = WorkshopCopy.day(resets, arabic: arabic)
        return WorkshopCopy.text("بيبدأ من جديد \(day)، \(time)", "starts over \(day), \(time)", arabic: arabic)
    }
}

extension PlanLimits {
    /// After a connection test that the plan's limit refused. The service knew the key, so
    /// it is saved, and what is missing is only time.
    static func savedNote(_ limits: PlanLimits?, arabic: Bool, now: Date = Date()) -> String {
        let window = limits?.usedUp(now)
        let reason = window.map { window in
            let name = window.name(arabic: arabic), renewal = window.renewal(arabic: arabic, now: now)
            return WorkshopCopy.text("\(name) خلص", "The \(name.prefix(1).lowercased() + name.dropFirst()) is used up", arabic: arabic)
                + (renewal.map { WorkshopCopy.text(" و\($0)", " and \($0)", arabic: arabic) } ?? "") + "."
        } ?? WorkshopCopy.text("حد اشتراكك خلص، والخدمة ما قالتش هيرجع إمتى.", "Your plan's limit is used up, and the service did not say when it starts over.", arabic: arabic)
        return WorkshopCopy.text("المفتاح سليم والإعدادات اتحفظت. ", "The key works and your settings are saved. ", arabic: arabic) + reason
            + WorkshopCopy.text(" لحد وقتها الشغل بيروح لباقي الفريق.", " Until then, work goes to the rest of the team.", arabic: arabic)
    }

    /// One line for the team card.
    func line(arabic: Bool, now: Date = Date()) -> String? {
        let parts = current(now).map { WorkshopCopy.text("\($0.name(arabic: true)): مستخدم \($0.used)%", "\($0.name(arabic: false)): \($0.used)% used", arabic: arabic) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
