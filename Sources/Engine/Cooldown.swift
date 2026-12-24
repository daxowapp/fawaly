import Foundation

/// How services say that a subscription has no use left for now.
enum PlanLimit {
    /// Whether a service's failure means the plan is used up, not that something broke.
    static func names(_ message: String) -> Bool {
        ["usage limit", "hour limit", "weekly limit", "hit your limit", "limit will reset", "quota will reset", "quota exceeded", "exceeded your current quota", "quota reached", "quota limit"]
            .contains { message.localizedCaseInsensitiveContains($0) }
    }
}

/// A rest an assistant takes after it could not finish a task, so the work goes to the
/// others at once. It ends by itself, or earlier when a request succeeds.
struct Cooldown: Codable, Equatable, Sendable {
    enum Reason: String, Codable, Sendable {
        /// The subscription has no use left for now.
        case plan
        /// Too many requests in a short time.
        case rate
        /// The task failed or ran out of time.
        case failure
    }
    var reason: Reason
    var since = Date()
    var until: Date

    /// Where the service gives no time. A plan is tried again this often until it answers.
    private static func usual(_ reason: Reason) -> TimeInterval { switch reason { case .plan: 1_800; case .rate, .failure: 300 } }
    /// A misread time must not keep an assistant away for days.
    private static let longest: TimeInterval = 6 * 3_600

    init(reason: Reason, since: Date = Date(), until: Date? = nil) {
        self.reason = reason; self.since = since
        self.until = until.map { min(max($0, since.addingTimeInterval(60)), since.addingTimeInterval(Self.longest)) } ?? since.addingTimeInterval(Self.usual(reason))
    }

    /// A service that refused for now gets no work. One that failed still does, after the others.
    var refused: Bool { reason != .failure }

    static func after(_ message: String, subscription: Bool, now: Date = Date()) -> Cooldown {
        if subscription, PlanLimit.names(message) { return Cooldown(reason: .plan, since: now, until: renewal(message, now: now)) }
        let busy = ["429", "rate limit", "rate_limit", "too many requests", "overloaded", "resource_exhausted"].contains { message.localizedCaseInsensitiveContains($0) }
        return busy ? Cooldown(reason: .rate, since: now, until: renewal(message, now: now)) : Cooldown(reason: .failure, since: now)
    }

    /// When the service said it will answer again, if it said so in a form that is known.
    static func renewal(_ message: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        func parts(_ pattern: String) -> [String]? {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = expression.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)) else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: message).map { String(message[$0]) } ?? "" }
        }
        if let stamp = parts(#"limit reached\|(\d{10})"#)?.first.flatMap(TimeInterval.init) { return Date(timeIntervalSince1970: stamp) }
        if let wait = parts(#"(?:again|resets?|retry|available)\s+(?:in|after)\s+(\d+)\s*(h|m|s)[a-z]*(?:[\s,]+(?:and\s+)?(\d+)\s*m)?"#), let amount = TimeInterval(wait[0]) {
            let unit: TimeInterval = switch wait[1].lowercased() { case "h": 3_600; case "m": 60; default: 1 }
            return now.addingTimeInterval(amount * unit + (TimeInterval(wait[2]) ?? 0) * 60)
        }
        if let clock = parts(#"resets?\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)"#), let hour = Int(clock[0]), (1...12).contains(hour) {
            let time = DateComponents(hour: hour % 12 + (clock[2].lowercased() == "pm" ? 12 : 0), minute: Int(clock[1]) ?? 0)
            return calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTime)
        }
        return nil
    }
}

extension EngineConfiguration {
    private func cooldownFile(_ agent: EngineAgent) -> URL { root.appendingPathComponent("cooldowns/" + agent.rawValue + ".json") }

    /// The last one, over or not, until a request succeeds.
    func lastCooldown(_ agent: EngineAgent) -> Cooldown? {
        (try? Data(contentsOf: cooldownFile(agent))).flatMap { try? JSONDecoder().decode(Cooldown.self, from: $0) }
    }

    /// Set while work should go to another assistant.
    func cooldown(_ agent: EngineAgent, now: Date = Date()) -> Cooldown? {
        lastCooldown(agent).flatMap { $0.until > now && $0.since <= now.addingTimeInterval(1) ? $0 : nil }
    }

    /// Runs one request and remembers whether the assistant could answer it.
    func notingCooldown<T>(_ agent: EngineAgent, _ request: () async throws -> T) async throws -> T {
        let file = cooldownFile(agent)
        do {
            let answer = try await request()
            try? FileManager.default.removeItem(at: file)
            return answer
        } catch {
            // Neither the user's own stop nor a task that never started says anything about the assistant.
            if error is WorkerStopped || error is CancellationError || (error as? FawalyError)?.isBusy == true { throw error }
            // Without this record the assistant is only tried once more than needed.
            try? Paths.ensurePrivateDirectory(file.deletingLastPathComponent())
            try? JSONEncoder().encode(Cooldown.after(error.localizedDescription, subscription: billingLabel(agent) == "subscription")).write(to: file, options: .atomic)
            throw error
        }
    }
}
