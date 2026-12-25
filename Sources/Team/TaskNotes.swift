import Foundation

/// What the user wrote on one line of a worker's changes.
struct TaskNote: Equatable, Identifiable, Sendable {
    let path: String
    let line: FileDiff.Line
    var text: String
    var id: String { "\(path):\(line.old ?? 0):\(line.new ?? 0)" }

    static func brief(_ notes: [TaskNote], on title: String) -> String {
        let list = notes.map { note in
            let place = note.line.new.map { "line \($0)" } ?? "a line that was removed (it was line \(note.line.old ?? 0))"
            return "- \(note.path), \(place)\n  The line: \(note.line.text.prefix(300))\n  The user's note: \(note.text)"
        }
        return "The user reviewed the changes of the earlier task \"\(title)\" in this project and wrote these notes. Read the files as they are now and act on every note. Change nothing the notes do not ask for. Then say in a line or two for each note what you did.\n\n" + list.joined(separator: "\n")
    }
}

extension EngineBridge {
    /// Gives the user's notes to the worker who wrote the changes, or to the next one when
    /// that worker cannot take a task now. The user asked for it, so no advisor is needed first.
    func delegate(_ notes: [TaskNote], on job: TeamJob, project: String) async throws -> Result {
        let brief = TaskNote.brief(notes, on: job.title), title = String(("Notes: " + job.title).prefix(120))
        let provider = (try? select(job.worker.providerID, kind: job.kind)).map { $0.providerID }
        return try await delegate(brief: brief, cwd: project, provider: provider, timeout: nil, kind: job.kind, title: title, byUser: true)
    }
}
