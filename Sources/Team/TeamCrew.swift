import Foundation

/// What one member of the team is doing now, for the user to see at a glance.
struct CrewMember: Identifiable, Equatable, Sendable {
    enum Doing: Equatable, Sendable {
        case working(TeamJob)
        case ready
        /// Just added, and its check has not come back yet.
        case checking
        /// Its last task failed. It is asked after the others for a while.
        case waitingTurn(Cooldown)
        /// It reached a limit and gets no work until this ends.
        case resting(Cooldown)
        case needsUser(TeamIssue)
        /// It bills per use, and the user chose subscriptions only.
        case setAside
    }
    let agent: EngineAgent
    /// Its place in the user's order. Nil for the design advisor.
    let place: Int?
    let doing: Doing
    /// Who took its last task over, while it rests.
    var replacedBy: EngineAgent?
    var id: EngineAgent { agent }

    /// The workers in the user's order, then the design advisor. The jobs come newest first.
    static func crew(_ team: TeamSettings, policy: DelegationPolicy?, jobs: [TeamJob], cooldowns: [EngineAgent: Cooldown], issues: [TeamIssue], aside: Set<EngineAgent> = [], now: Date = Date()) -> [CrewMember] {
        let ordered = (policy ?? DelegationPolicy()).workers(kind: nil, team: team)
        let everyone = ordered + (team.designer.map { ordered.contains($0) ? [] : [$0] } ?? [])
        return everyone.map { agent in
            member(agent, place: ordered.firstIndex(of: agent).map { $0 + 1 }, jobs: jobs, cooldowns: cooldowns, issues: issues, aside: aside, now: now)
        }
    }

    static func member(_ agent: EngineAgent, place: Int?, jobs: [TeamJob], cooldowns: [EngineAgent: Cooldown], issues: [TeamIssue], aside: Set<EngineAgent> = [], now: Date = Date()) -> CrewMember {
        if let job = jobs.first(where: { $0.worker == agent && $0.status == "running" }) { return CrewMember(agent: agent, place: place, doing: .working(job)) }
        // The rest has its own line here, with its end.
        if let issue = issues.first(where: { $0.agent == agent && $0.stopsItsAgent }) { return CrewMember(agent: agent, place: place, doing: .needsUser(issue)) }
        if aside.contains(agent) { return CrewMember(agent: agent, place: place, doing: .setAside) }
        guard let cooldown = cooldowns[agent], cooldown.until > now else { return CrewMember(agent: agent, place: place, doing: .ready) }
        let heir = jobs.first { $0.worker == agent && $0.handedTo != nil && ($0.finished ?? $0.started) >= cooldown.since.addingTimeInterval(-60) }?.handedTo
        return CrewMember(agent: agent, place: place, doing: cooldown.refused ? .resting(cooldown) : .waitingTurn(cooldown), replacedBy: heir)
    }

    /// Ready means that its connection was seen to work, on every page alike.
    func seen(connected: [EngineAgent]) -> CrewMember {
        doing == .ready && !connected.contains(agent) ? CrewMember(agent: agent, place: place, doing: .checking) : self
    }

    /// `named` is for a place that already shows the assistant's name.
    func text(arabic: Bool, named: Bool = false) -> String {
        func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
        func time(_ date: Date) -> String { WorkshopCopy.moment(date, arabic: arabic) }
        let heir = replacedBy.map { text(" شغله راح لـ\($0.label).", " \($0.label) took its work over.") } ?? ""
        switch doing {
        case .working(let job): return job.title
        case .ready: return text("جاهز ومستني شغل.", "Ready for work.")
        case .checking: return text("بنتأكد إنه متوصل.", "Checking its connection.")
        case .waitingTurn(let rest): return text("آخر مهمة ما كملتش معاه، فهيتسأل بعد الباقيين لحد \(time(rest.until)).", "Its last task did not finish, so it is asked after the others until \(time(rest.until)).") + heir
        case .resting(let rest):
            return (rest.stated == true
                ? text("حد الاشتراك خلص. هيبدأ من جديد \(time(rest.until)).", "Its plan is used up. It starts over \(time(rest.until)).")
                : rest.reason == .plan
                ? text("حد الاشتراك خلص دلوقتي. هنجرّبه تاني \(time(rest.until)).", "Its plan has no use left for now. It is tried again at \(time(rest.until)).")
                : text("وصله طلبات كتير في وقت قليل. هيرجع \(time(rest.until)).", "It had too many requests in a short time. It is back at \(time(rest.until)).")) + heir
        case .needsUser(let issue):
            let said = issue.text(arabic: arabic)
            guard named, let name = said.range(of: agent.label + " "), said[..<name.lowerBound].allSatisfy({ !$0.isLetter }) else { return said }
            return said[name.upperBound...].prefix(1).uppercased() + said[name.upperBound...].dropFirst()
        case .setAside: return text("بيتحاسب بالاستخدام، وإنت مختار الاشتراكات بس، فمش بياخد شغل.", "It bills per use and you chose subscriptions only, so it gets no work.")
        }
    }

    func label(arabic: Bool) -> String {
        switch doing {
        case .working: WorkshopCopy.text("شغّال", "Working", arabic: arabic)
        case .ready: WorkshopCopy.text("جاهز", "Ready", arabic: arabic)
        case .checking: WorkshopCopy.text("بنتأكد منه…", "Checking…", arabic: arabic)
        case .waitingTurn: WorkshopCopy.text("بعد الباقيين", "After the others", arabic: arabic)
        case .resting: WorkshopCopy.text("في راحة", "Resting", arabic: arabic)
        case .needsUser: WorkshopCopy.text("محتاجك", "Needs you", arabic: arabic)
        case .setAside: WorkshopCopy.text("متوقف باختيارك", "Off by your choice", arabic: arabic)
        }
    }
}

extension TeamJob {
    /// Where this task belongs: its part of a split request, and whose place its worker took.
    func note(arabic: Bool) -> String? {
        let notes = [
            part.map { WorkshopCopy.text("جزء \($0.number) من \($0.of)", "Part \($0.number) of \($0.of)", arabic: arabic) },
            takenFrom.map { WorkshopCopy.text("استلمها مكان \($0.label)", "Took over from \($0.label)", arabic: arabic) },
            handedTo.map { WorkshopCopy.text("اتنقلت لـ\($0.label)", "Handed to \($0.label)", arabic: arabic) }
        ].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }
}
