import Foundation
import SQLite3

public enum LibraryDecision: String, Sendable {
    case draft, confirmed, skipped
}

public enum LibraryStep: String, CaseIterable, Sendable {
    case prepare, diarize, words, echo, voices
}

public struct LibraryStepState: Equatable, Sendable {
    public enum Status: String, Sendable {
        case waiting, running, succeeded, failed
    }

    public let step: LibraryStep
    public let status: Status
    public let failure: String?
    public let model: String?
    public let revision: String?
}

public struct LibraryPipelineState: Equatable, Sendable {
    public let decision: LibraryDecision
    public let context: LibraryCallContext
    public let steps: [LibraryStepState]
}

public struct LibraryStepJob: Equatable, Sendable {
    public let call: UUID
    public let step: LibraryStep
    public let lease: UUID
}

extension CallLibrary {
    func createPipelineTables() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS call_processing (
                call_id TEXT PRIMARY KEY NOT NULL REFERENCES calls(id),
                decision TEXT NOT NULL,
                draft BLOB NOT NULL,
                confirmed BLOB
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS call_stages (
                call_id TEXT NOT NULL REFERENCES calls(id),
                step TEXT NOT NULL,
                status TEXT NOT NULL,
                lease TEXT NOT NULL,
                model TEXT,
                model_revision TEXT,
                failure TEXT,
                PRIMARY KEY(call_id, step)
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS stage_results (
                id TEXT PRIMARY KEY NOT NULL,
                call_id TEXT NOT NULL REFERENCES calls(id),
                step TEXT NOT NULL,
                model TEXT,
                model_revision TEXT,
                result BLOB NOT NULL
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS call_versions (
                id TEXT PRIMARY KEY NOT NULL,
                call_id TEXT NOT NULL REFERENCES calls(id),
                created_at REAL NOT NULL,
                word_run TEXT NOT NULL REFERENCES stage_results(id),
                diar_run TEXT REFERENCES stage_results(id),
                context BLOB NOT NULL,
                transcript BLOB NOT NULL
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS active_versions (
                call_id TEXT PRIMARY KEY NOT NULL REFERENCES calls(id),
                version_id TEXT NOT NULL REFERENCES call_versions(id)
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS version_echo_runs (
                version_id TEXT PRIMARY KEY NOT NULL REFERENCES call_versions(id),
                echo_run TEXT NOT NULL REFERENCES stage_results(id)
            ) STRICT
            """)
        try database.execute("""
            INSERT INTO call_processing(call_id, decision, draft)
            SELECT calls.id, 'draft', ? FROM calls WHERE NOT EXISTS (
                SELECT 1 FROM call_processing WHERE call_processing.call_id = calls.id
            )
            """, [try encoded(LibraryCallContext())])
        try createActivationTables()
    }

    public func pipeline(for id: UUID) throws -> LibraryPipelineState? {
        let input = try database.rows("SELECT decision, draft FROM call_processing WHERE call_id = ?", [.text(id.uuidString)]) { row in
            guard let decision = LibraryDatabase.text(row, 0).flatMap(LibraryDecision.init(rawValue:)) else {
                throw LibraryDatabase.Failure(detail: "Unknown call processing decision")
            }
            return (decision, try decodeColumn(LibraryCallContext.self, row, 1))
        }.first
        guard let (decision, context) = input else { return nil }
        let states = try database.rows("""
            SELECT step, status, failure, model, model_revision FROM call_stages WHERE call_id = ?
            """, [.text(id.uuidString)]) { row -> LibraryStepState in
            guard let step = LibraryDatabase.text(row, 0).flatMap(LibraryStep.init(rawValue:)),
                  let status = LibraryDatabase.text(row, 1).flatMap(LibraryStepState.Status.init(rawValue:)) else {
                throw LibraryDatabase.Failure(detail: "Unknown call processing stage")
            }
            return LibraryStepState(step: step, status: status, failure: LibraryDatabase.text(row, 2),
                                    model: LibraryDatabase.text(row, 3), revision: LibraryDatabase.text(row, 4))
        }
        return LibraryPipelineState(decision: decision, context: context, steps: states)
    }

    public func callsAwaitingConfirmation() throws -> [UUID] {
        try database.rows("""
            SELECT p.call_id FROM call_processing p JOIN calls c ON c.id = p.call_id
            WHERE p.decision = 'draft' ORDER BY c.started_at, c.id
            """) { row in
            LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:))
        }.compactMap { $0 }
    }

    public func saveDraft(_ context: LibraryCallContext, for id: UUID) throws {
        try database.execute("UPDATE call_processing SET draft = ? WHERE call_id = ? AND decision = 'draft'",
                             [try encoded(context), .text(id.uuidString)])
    }

    @discardableResult
    public func confirm(_ context: LibraryCallContext, for id: UUID) throws -> Bool {
        try database.transaction {
            let project = try projects().first { $0.id == context.project }
            let snapshot = LibraryRecognitionContext(call: context, project: project, common: try vocabulary())
            let changed = try database.execute("""
                UPDATE call_processing SET decision = 'confirmed', draft = ?, confirmed = ?
                WHERE call_id = ? AND decision = 'draft'
                """, [try encoded(context), try encoded(snapshot), .text(id.uuidString)]) == 1
            if changed { try storeActivation(for: id) }
            return changed
        }
    }

    @discardableResult
    public func skip(_ id: UUID) throws -> Bool {
        try database.transaction {
            let changed = try database.execute("""
                UPDATE call_processing SET decision = 'skipped', draft = ?, confirmed = NULL
                WHERE call_id = ? AND decision = 'draft'
                """, [try encoded(LibraryCallContext()), .text(id.uuidString)])
            guard changed == 1 else { return false }
            try database.execute("DELETE FROM call_stages WHERE call_id = ?", [.text(id.uuidString)])
            try database.execute("DELETE FROM stage_results WHERE call_id = ?", [.text(id.uuidString)])
            return true
        }
    }

    public func recognitionContext(for id: UUID) throws -> LibraryRecognitionContext? {
        try database.rows("SELECT confirmed FROM call_processing WHERE call_id = ? AND decision = 'confirmed'",
                          [.text(id.uuidString)]) { row in
            try decodeColumn(LibraryRecognitionContext.self, row, 0)
        }.first
    }

    public func resumeInterruptedJobs() throws {
        // No running attempts from the previous app instance can publish against a new lease.
        try database.execute("UPDATE call_stages SET status = 'waiting' WHERE status = 'running'")
    }

    public func claimNextStep() throws -> LibraryStepJob? {
        try database.transaction {
            let waiting = try database.rows("""
                SELECT p.call_id, s.step, s.status
                FROM call_processing p JOIN calls c ON c.id = p.call_id
                LEFT JOIN call_stages s ON s.call_id = p.call_id
                WHERE p.decision = 'confirmed' ORDER BY c.started_at, p.call_id
                """) { row in
                (LibraryDatabase.text(row, 0), LibraryDatabase.text(row, 1), LibraryDatabase.text(row, 2))
            }
            var statuses: [String: [String: String]] = [:]
            var queue: [String] = []
            for (id, step, status) in waiting {
                guard let id else { continue }
                if statuses[id] == nil {
                    queue.append(id)
                    statuses[id] = [:]
                }
                if let step, let status { statuses[id]?[step] = status }
            }
            for item in queue {
                guard let id = UUID(uuidString: item), let states = statuses[item] else { continue }
                let ready: (LibraryStep) -> Bool = { step in
                    states[step.rawValue].map { $0 == "waiting" } ?? true
                }
                let next: LibraryStep
                if ready(.prepare) {
                    next = .prepare
                } else if states["prepare"] != "succeeded" {
                    continue
                } else if ready(.diarize) {
                    next = .diarize
                } else if ready(.words) {
                    next = .words
                } else if states["words"] == "succeeded" && ready(.echo) {
                    next = .echo
                } else if states["diarize"] == "succeeded", states["echo"] == "succeeded",
                          ready(.voices), try canApplyVoiceStage(to: id) {
                    next = .voices
                } else {
                    continue
                }
                let lease = UUID()
                try database.execute("""
                    INSERT INTO call_stages (call_id, step, status, lease) VALUES (?, ?, 'running', ?)
                    ON CONFLICT (call_id, step) DO UPDATE SET status = excluded.status, lease = excluded.lease
                    """, [.text(item), .text(next.rawValue), .text(lease.uuidString)])
                return LibraryStepJob(call: id, step: next, lease: lease)
            }
            return nil
        }
    }

    @discardableResult
    public func finish(_ job: LibraryStepJob, result: SpeechResult?, model: String?, revision: String?,
                       failure: String? = nil, voiceRevision: UUID? = nil,
                       samples: [String: [LibraryVoiceClip]] = [:]) throws -> Bool {
        guard (failure == nil) == (result != nil) else {
            throw LibraryDatabase.Failure(detail: "A completed stage needs a result or an error")
        }
        return try database.transaction {
            let values: [LibraryDatabase.Value] = [
                .text(failure == nil ? "succeeded" : "failed"), model.map { .text($0) } ?? .null,
                revision.map { .text($0) } ?? .null, failure.map { .text($0) } ?? .null,
                .text(job.call.uuidString), .text(job.step.rawValue), .text(job.lease.uuidString),
            ]
            let changed = try database.execute("""
                UPDATE call_stages SET status = ?, model = ?, model_revision = ?, failure = ?
                WHERE call_id = ? AND step = ? AND lease = ? AND status = 'running'
                """, values)
            guard changed == 1 else { return false }
            if let result {
                try database.execute("""
                    INSERT INTO stage_results (id, call_id, step, model, model_revision, result) VALUES (?, ?, ?, ?, ?, ?)
                    """, [.text(job.lease.uuidString), .text(job.call.uuidString), .text(job.step.rawValue),
                          model.map { .text($0) } ?? .null, revision.map { .text($0) } ?? .null, try encoded(result)])
            }
            if job.step == .echo || (job.step == .diarize && result != nil) {
                try publishTranscript(for: job.call)
            }
            if job.step == .voices, let fingerprints = result?.fingerprints, try canApplyVoiceStage(to: job.call),
               let voiceRevision, try transcript(for: job.call)?.revision == voiceRevision {
                try registerVoices(fingerprints, clips: samples, in: job.call)
            }
            try updateAudioReadiness(for: job.call, now: clock())
            return true
        }
    }

    public func retry(_ step: LibraryStep, for id: UUID) throws {
        try database.transaction {
            if try database.execute("""
                UPDATE call_stages SET status = 'waiting', failure = NULL
                WHERE call_id = ? AND step = ? AND status = 'failed'
                """, [.text(id.uuidString), .text(step.rawValue)]) == 1 {
                try storeActivation(for: id, voicesOnly: step == .voices)
            }
        }
    }

    public func transcript(for id: UUID) throws -> LibraryTranscript? {
        try database.rows("""
            SELECT v.transcript FROM call_versions v JOIN active_versions a ON a.version_id = v.id
            WHERE a.call_id = ?
            """, [.text(id.uuidString)]) { row in
            try decodeColumn(LibraryTranscript.self, row, 0)
        }.first
    }

    public func stageResult(_ step: LibraryStep, for id: UUID) throws -> SpeechResult? {
        try successfulRun(step, for: id)?.result
    }

    func reuseStage(_ step: LibraryStep, run: UUID, for call: UUID) throws {
        try database.execute("""
            INSERT INTO call_stages (call_id, step, status, lease, model, model_revision)
            SELECT call_id, step, 'succeeded', id, model, model_revision FROM stage_results
            WHERE id = ? AND call_id = ? AND step = ?
            ON CONFLICT (call_id, step) DO UPDATE SET status = excluded.status, lease = excluded.lease,
                model = excluded.model, model_revision = excluded.model_revision, failure = NULL
            """, [.text(run.uuidString), .text(call.uuidString), .text(step.rawValue)])
    }

    func productRun(_ step: LibraryStep, for id: UUID) throws -> UUID? {
        try database.rows("""
            SELECT s.lease FROM call_stages s JOIN stage_results r ON r.id = s.lease
            WHERE s.call_id = ? AND s.step = ? AND s.status = 'succeeded'
            """, [.text(id.uuidString), .text(step.rawValue)]) { row in
            LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:))
        }.first ?? nil
    }

    private func successfulRun(_ step: LibraryStep, for id: UUID) throws -> (id: String, result: SpeechResult)? {
        try database.rows("""
            SELECT s.lease, r.result FROM call_stages s JOIN stage_results r ON r.id = s.lease
            WHERE s.call_id = ? AND s.step = ? AND s.status = 'succeeded'
            """, [.text(id.uuidString), .text(step.rawValue)]) { row in
            guard let lease = LibraryDatabase.text(row, 0) else {
                throw LibraryDatabase.Failure(detail: "Stage result is missing its run ID")
            }
            return (lease, try decodeColumn(SpeechResult.self, row, 1))
        }.first
    }

    private func publishTranscript(for id: UUID) throws {
        guard let context = try recognitionContext(for: id), let words = try successfulRun(.words, for: id) else { return }
        let state = try pipeline(for: id)
        guard let echo = state?.steps.first(where: { $0.step == .echo }),
              echo.status == .succeeded || echo.status == .failed else { return }
        let diarization = try successfulRun(.diarize, for: id)
        let intent = try activation(for: id)
        let previous = try versions(of: id).first { $0.id == intent?.base }
        let prepared = try previous.flatMap { try self.transcript(version: $0.id, of: id) }
        let selected = try self.transcript(for: id)
        let allSourcesAvailable = try hasAudioForReprocess(id)
        let partial = diarization == nil || echo.status == .failed || !allSourcesAvailable
        if partial, selected?.partial == false { return }
        let echoRun = try successfulRun(.echo, for: id)
        var transcript = LibraryTranscript(raw: words.result.words, intervals: diarization?.result.intervals ?? [],
                                           replacements: context.common.replacements + (context.project?.vocabulary.replacements ?? []),
                                           partial: partial, embeddings: diarization?.result.embeddings ?? [:],
                                           replies: diarization?.result.replyEmbeddings ?? [:])
        transcript.applyEcho(echoRun?.result.echoEvidence ?? [])
        transcript.stabilizeSpeakers(previous: prepared, sameDiarization: previous?.diarization?.run.uuidString == diarization?.id)
        var carried: [LibraryCorrection] = []
        if intent?.current == true, let previous {
            let pending = prepared?.pendingCorrections.map(\.correction) ?? []
            carried = try transcript.carry(corrections(for: previous.id) + pending)
        }
        let version = UUID()
        try database.execute("""
            INSERT INTO call_versions (id, call_id, created_at, word_run, diar_run, context, transcript)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, [.text(version.uuidString), .text(id.uuidString), .real(Date().timeIntervalSince1970), .text(words.id),
                  diarization.map { .text($0.id) } ?? .null, try encoded(context), try encoded(transcript)])
        if let echoRun {
            try database.execute("INSERT INTO version_echo_runs (version_id, echo_run) VALUES (?, ?)",
                                 [.text(version.uuidString), .text(echoRun.id)])
        }
        try copyCorrections(carried, into: version)
        if intent?.current == true { try applyActivation(version, to: id) }
    }
}
