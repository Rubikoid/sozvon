import Foundation
import SQLite3

public struct LibraryVoice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String?
    public let mergedInto: UUID?
}

public struct LibraryVoiceLink: Equatable, Sendable {
    public let call: UUID
    public let speaker: String
    public let voice: UUID
    public let confirmed: Bool
}

/// Call-local speaker IDs, not display names: namesakes can have different recognition states.
public struct TranscriptVoices: Equatable, Sendable {
    public var names: [String: String] = [:]
    public var confirmed: Set<String> = []
    public var saved: Set<String> = []
    public var suggested: Set<String> = []

    public init() {}
}

public enum LibrarySpeakerChoice: Equatable, Sendable {
    case existing(UUID, name: String?)
    case new(String)
    case unknown
}

public struct LibrarySpeakerIdentity: Sendable {
    public let call: UUID
    public let speaker: String
    public let revision: UUID
    public let voice: UUID?
    public var confirmed: Bool { link?.confirmed == true }
    public let suggestions: [UUID]
    fileprivate let link: LibraryVoiceLink?
    fileprivate let excluded: Bool
}

public struct LibraryVoicePrint: Codable, Equatable, Sendable {
    public let model: String
    public let values: [Double]
    public let seconds: Double

    public init(model: String, values: [Double], seconds: Double) {
        self.model = model
        self.values = values
        self.seconds = seconds
    }
}

public struct LibraryVoiceClip: Codable, Equatable, Sendable {
    public let source: AudioSource
    public let start: Double
    public let end: Double
    public let file: URL

    public init(source: AudioSource, start: Double, end: Double, file: URL) {
        self.source = source
        self.start = start
        self.end = end
        self.file = file
    }
}

public struct LibraryVoiceSample: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let voice: UUID
    public let call: UUID
    public let clips: [LibraryVoiceClip]
    public let fingerprint: LibraryVoicePrint

    public init(id: UUID = UUID(), voice: UUID, call: UUID, clips: [LibraryVoiceClip], fingerprint: LibraryVoicePrint) {
        self.id = id
        self.voice = voice
        self.call = call
        self.clips = clips
        self.fingerprint = fingerprint
    }
}

public struct VoiceSpeechSpan: Codable, Equatable, Sendable {
    public let source: AudioSource
    public let start: Double
    public let end: Double
}

extension LibraryTranscript {
    /// Only attributed and non-overlapping speech, longest first, at most 20 seconds.
    public func sampleSpans(for speaker: String) -> [VoiceSpeechSpan] {
        let own = intervals.filter { $0.label == speaker }
        let clean = own.flatMap { span -> [VoiceSpeechSpan] in
            let blockedIntervals = intervals.filter { $0.source == span.source && $0.label != speaker }
                .map { ($0.start, $0.end) }
            let blockedWords = words.filter {
                $0.speech.source == span.source && ($0.speaker != speaker || ($0.echo != nil && $0.echo != .independent))
            }.map { ($0.speech.start, $0.speech.end) }
            var pieces = [(span.start, span.end)]
            for (from, to) in blockedIntervals + blockedWords where from < span.end && to > span.start {
                pieces = pieces.flatMap { lo, hi in
                    if from >= hi || to <= lo { return [(lo, hi)] }
                    return [(lo, min(from, hi)), (max(lo, to), hi)].filter { $0.1 - $0.0 >= 0.5 }
                }
            }
            return pieces.map { VoiceSpeechSpan(source: span.source, start: $0.0, end: $0.1) }
        }.sorted { $0.end - $0.start > $1.end - $1.start }
        var remaining = 20.0
        var result: [VoiceSpeechSpan] = []
        for span in clean {
            let length = min(remaining, span.end - span.start)
            if length >= 0.5 {
                result.append(VoiceSpeechSpan(source: span.source, start: span.start, end: span.start + length))
                remaining -= length
            }
            if remaining < 0.5 { break }
        }
        return result
    }
}

extension CallLibrary {
    func createVoiceTables() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS voice_ids (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT,
                merged_into TEXT REFERENCES voice_ids(id)
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS voice_links (
                call_id TEXT NOT NULL REFERENCES calls(id),
                speaker TEXT NOT NULL,
                voice_id TEXT NOT NULL REFERENCES voice_ids(id),
                confirmed INTEGER NOT NULL,
                PRIMARY KEY(call_id, speaker)
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS voice_samples (
                id TEXT PRIMARY KEY NOT NULL,
                voice_id TEXT NOT NULL REFERENCES voice_ids(id),
                payload BLOB NOT NULL
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS call_fingerprints (
                call_id TEXT NOT NULL REFERENCES calls(id),
                speaker TEXT NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY(call_id, speaker)
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS voice_proposals (
                call_id TEXT NOT NULL REFERENCES calls(id),
                speaker TEXT NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY(call_id, speaker)
            ) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS voice_link_exclusions (
                call_id TEXT NOT NULL REFERENCES calls(id),
                speaker TEXT NOT NULL,
                PRIMARY KEY(call_id, speaker)
            ) STRICT
            """)
    }

    public func voices() throws -> [LibraryVoice] {
        try database.rows("SELECT id, name, merged_into FROM voice_ids ORDER BY name, id") { row in
            guard let id = LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:)) else {
                throw LibraryDatabase.Failure(detail: "Invalid voice ID")
            }
            return LibraryVoice(id: id, name: LibraryDatabase.text(row, 1),
                                mergedInto: LibraryDatabase.text(row, 2).flatMap(UUID.init(uuidString:)))
        }
    }

    public func createVoice(name: String? = nil) throws -> UUID {
        let id = UUID()
        try database.execute("INSERT INTO voice_ids (id, name) VALUES (?, ?)",
                             [.text(id.uuidString), Self.voiceName(name)])
        return id
    }

    public func renameVoice(_ id: UUID, name: String?) throws {
        try database.execute("UPDATE voice_ids SET name = ? WHERE id = ? AND merged_into IS NULL",
                             [Self.voiceName(name), .text(id.uuidString)])
    }

    public func setVoice(_ voice: UUID?, for speaker: String, in call: UUID) throws {
        try database.transaction {
            try writeVoiceLink(voice.map { try canonicalVoice($0) }, for: speaker, in: call)
        }
    }

    public func speakerIdentity(for speaker: String, in call: UUID) throws -> LibrarySpeakerIdentity {
        let transcript = try speakerTranscript(for: speaker, in: call)
        let link = try voiceLinks(in: call).first { $0.speaker == speaker }
        let voice = try link.map { try canonicalVoice($0.voice) }
        var seen = Set<UUID>()
        let suggestions = try suggestedVoices(for: speaker, in: call).map { try canonicalVoice($0) }
            .filter { seen.insert($0).inserted }
        return LibrarySpeakerIdentity(call: call, speaker: speaker, revision: transcript.revision, voice: voice,
                                      suggestions: suggestions, link: link, excluded: try excluded(speaker, in: call))
    }

    /// A name change and the call link commit together. A stale view must not rename another person or replace a newer link.
    public func identifySpeaker(_ choice: LibrarySpeakerChoice, from original: LibrarySpeakerIdentity) throws -> UUID? {
        try database.transaction {
            let call = original.call
            let speaker = original.speaker
            _ = try speakerTranscript(for: speaker, in: call, at: original.revision)
            let link = try voiceLinks(in: call).first { $0.speaker == speaker }
            guard link == original.link, try link.map({ try canonicalVoice($0.voice) }) == original.voice,
                  try excluded(speaker, in: call) == original.excluded else { throw Self.staleSpeakerIdentity }
            let voice: UUID?
            switch choice {
            case .existing(let id, let name):
                guard let existing = try voices().first(where: { $0.id == id && $0.mergedInto == nil }) else {
                    throw Self.staleSpeakerIdentity
                }
                if case .text(let name) = Self.voiceName(name) {
                    guard existing.name == nil else { throw Self.staleSpeakerIdentity }
                    try renameVoice(id, name: name)
                }
                voice = id
            case .new(let name):
                guard case .text(let name) = Self.voiceName(name) else {
                    throw LibraryDatabase.Failure(detail: L("Введите имя нового человека."))
                }
                voice = try createVoice(name: name)
            case .unknown:
                voice = nil
            }
            try writeVoiceLink(voice, for: speaker, in: call)
            return voice
        }
    }

    private func speakerTranscript(for speaker: String, in call: UUID, at revision: UUID? = nil) throws -> LibraryTranscript {
        guard let transcript = try transcript(for: call), transcript.speakers.contains(speaker),
              revision == nil || revision == transcript.revision else {
            throw LibraryDatabase.Failure(detail: L("Расшифровка изменилась. Откройте текущую редакцию."))
        }
        return transcript
    }

    @discardableResult
    public func checkVoiceSampleTarget(_ voice: UUID, for speaker: String, in call: UUID, at revision: UUID) throws -> LibraryTranscript {
        let transcript = try speakerTranscript(for: speaker, in: call, at: revision)
        guard let link = try voiceLinks(in: call).first(where: { $0.speaker == speaker }), link.confirmed,
              try canonicalVoice(link.voice) == voice, try canonicalVoice(voice) == voice else {
            throw Self.staleSpeakerIdentity
        }
        return transcript
    }

    public func addVoiceSample(_ sample: LibraryVoiceSample, for speaker: String, at revision: UUID) throws {
        try database.transaction {
            try checkVoiceSampleTarget(sample.voice, for: speaker, in: sample.call, at: revision)
            try addVoiceSample(sample)
        }
    }

    private static var staleSpeakerIdentity: LibraryDatabase.Failure {
        .init(detail: L("Связь или имя изменились. Закройте панель и откройте её снова."))
    }

    private func writeVoiceLink(_ voice: UUID?, for speaker: String, in call: UUID) throws {
        let key: [LibraryDatabase.Value] = [.text(call.uuidString), .text(speaker)]
        if let voice {
            try upsertLink(voice, for: speaker, in: call, confirmed: true)
            try database.execute("DELETE FROM voice_link_exclusions WHERE call_id = ? AND speaker = ?", key)
        } else {
            try database.execute("DELETE FROM voice_links WHERE call_id = ? AND speaker = ?", key)
            try database.execute("INSERT INTO voice_link_exclusions (call_id, speaker) VALUES (?, ?) ON CONFLICT DO NOTHING", key)
        }
        try database.execute("DELETE FROM voice_proposals WHERE call_id = ? AND speaker = ?", key)
        try invalidateActivation(of: call)
    }

    public func needsAutomaticSample(_ fingerprint: LibraryVoicePrint, for speaker: String, in call: UUID) throws -> Bool {
        guard fingerprint.seconds >= 9.95, try !excluded(speaker, in: call),
              try !voiceLinks(in: call).contains(where: { $0.speaker == speaker }) else { return false }
        return try matchFingerprint(fingerprint).plausible.isEmpty
    }

    /// Called inside the stage result transaction; the caller still verifies the source revision.
    func registerVoices(_ prints: [String: LibraryVoicePrint], clips: [String: [LibraryVoiceClip]], in call: UUID) throws {
        for (speaker, fingerprint) in prints.sorted(by: { $0.key < $1.key }) {
            try saveFingerprint(fingerprint, for: speaker, in: call)
            guard try !excluded(speaker, in: call), try !voiceLinks(in: call).contains(where: { $0.speaker == speaker }) else { continue }
            let matches = try matchFingerprint(fingerprint)
            if let certain = matches.certain {
                if try overlappingVoice(certain, for: speaker, in: call) {
                    try storeVoiceSuggestions([certain], for: speaker, in: call)
                } else {
                    try upsertLink(certain, for: speaker, in: call, confirmed: false)
                }
            } else if matches.plausible.isEmpty,
                      let sampleClips = clips[speaker], !sampleClips.isEmpty,
                      try needsAutomaticSample(fingerprint, for: speaker, in: call) {
                let voice = try createVoice()
                try addVoiceSample(LibraryVoiceSample(voice: voice, call: call, clips: sampleClips, fingerprint: fingerprint))
                try upsertLink(voice, for: speaker, in: call, confirmed: false)
            } else if !matches.plausible.isEmpty {
                try storeVoiceSuggestions(matches.plausible, for: speaker, in: call)
            }
        }
        try combineMatchedGroups(in: call)
    }

    private func combineMatchedGroups(in call: UUID) throws {
        guard let version = try versions(of: call).first(where: \.active),
              var text = try transcript(for: call) else { return }
        let links = try voiceLinks(in: call).filter { !$0.confirmed && text.speakers.contains($0.speaker) }
        var byVoice: [UUID: [String]] = [:]
        for link in links {
            byVoice[try canonicalVoice(link.voice), default: []].append(link.speaker)
        }
        var aliases: [String: String] = [:]
        for group in byVoice.values where group.count > 1 {
            let sorted = text.speakers.filter { group.contains($0) }
            let turns = text.intervals.filter { group.contains($0.label) }
            let overlap = turns.contains { a in
                turns.contains { b in a.label != b.label && a.start < b.end && b.start < a.end }
            }
            if !overlap, let first = sorted.first {
                for speaker in sorted.dropFirst() { aliases[speaker] = first }
            }
        }
        guard !aliases.isEmpty else { return }
        try database.execute("INSERT INTO transcript_revisions (id, version_id, transcript) VALUES (?, ?, ?)",
                             [.text(text.revision.uuidString), .text(version.id.uuidString), try encoded(text)])
        text.revision = UUID()
        text.mergeSpeakers(aliases)
        try database.execute("UPDATE call_versions SET transcript = ? WHERE id = ?", [try encoded(text), .text(version.id.uuidString)])
    }

    public func voiceLinks(in call: UUID? = nil) throws -> [LibraryVoiceLink] {
        let base = "SELECT call_id, speaker, voice_id, confirmed FROM voice_links"
        return try database.rows(base + (call == nil ? "" : " WHERE call_id = ?"),
                                 call.map { [.text($0.uuidString)] } ?? []) { row in
            guard let callID = LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:)),
                  let speaker = LibraryDatabase.text(row, 1),
                  let voice = LibraryDatabase.text(row, 2).flatMap(UUID.init(uuidString:)) else {
                throw LibraryDatabase.Failure(detail: "Invalid call voice link")
            }
            return LibraryVoiceLink(call: callID, speaker: speaker, voice: voice, confirmed: sqlite3_column_int(row, 3) != 0)
        }
    }

    public func canonicalVoice(_ id: UUID) throws -> UUID {
        try Self.canonical(id, using: Dictionary(uniqueKeysWithValues: voices().compactMap { voice in
            voice.mergedInto.map { (voice.id, $0) }
        }))
    }

    private static func canonical(_ id: UUID, using aliases: [UUID: UUID]) throws -> UUID {
        var voice = id
        var visited = Set<UUID>()
        while let next = aliases[voice] {
            guard visited.insert(voice).inserted else {
                throw LibraryDatabase.Failure(detail: "Voice identity cycle")
            }
            voice = next
        }
        return voice
    }

    public func voiceNames(in call: UUID) throws -> [String: String] {
        try voiceNames(for: voiceLinks(in: call))
    }

    private func voiceNames(for links: [LibraryVoiceLink]) throws -> [String: String] {
        let voices = try voices()
        let aliases = Dictionary(uniqueKeysWithValues: voices.compactMap { voice in voice.mergedInto.map { (voice.id, $0) } })
        let displayNames = Dictionary(uniqueKeysWithValues: voices.compactMap { voice in voice.name.map { (voice.id, $0) } })
        var names: [String: String] = [:]
        for link in links {
            names[link.speaker] = displayNames[try Self.canonical(link.voice, using: aliases)]
        }
        return names
    }

    public func transcriptVoices(in call: UUID) throws -> TranscriptVoices {
        let links = try voiceLinks(in: call)
        var result = TranscriptVoices()
        result.names = try voiceNames(for: links)
        for link in links {
            if link.confirmed { result.confirmed.insert(link.speaker) }
            if try !voiceSamples(for: link.voice).isEmpty { result.saved.insert(link.speaker) }
        }
        // Proposals are only stored for nonempty lists; an unlinked speaker can have one.
        result.suggested = Set(try database.rows("SELECT speaker FROM voice_proposals WHERE call_id = ?",
                                                 [.text(call.uuidString)]) { row in
            guard let speaker = LibraryDatabase.text(row, 0) else {
                throw LibraryDatabase.Failure(detail: "Invalid voice proposal")
            }
            return speaker
        })
        return result
    }

    public func addVoiceSample(_ sample: LibraryVoiceSample) throws {
        guard !sample.clips.isEmpty, !sample.fingerprint.values.isEmpty, sample.fingerprint.seconds > 0,
              sample.fingerprint.values.allSatisfy(\.isFinite),
              sample.clips.allSatisfy({ $0.end > $0.start && FileManager.default.isReadableFile(atPath: $0.file.path) }) else {
            throw LibraryDatabase.Failure(detail: L("Недостаточно чистого звука для эталона."))
        }
        try database.execute("INSERT INTO voice_samples (id, voice_id, payload) VALUES (?, ?, ?)",
                             [.text(sample.id.uuidString), .text(sample.voice.uuidString), try encoded(sample)])
    }

    public func voiceSamples(for voice: UUID? = nil) throws -> [LibraryVoiceSample] {
        let result = try database.rows("SELECT payload FROM voice_samples ORDER BY id") { row in
            try decodeColumn(LibraryVoiceSample.self, row, 0)
        }
        guard let voice else { return result }
        let canonical = try canonicalVoice(voice)
        return try result.filter { try canonicalVoice($0.voice) == canonical }
    }

    public func updateSample(_ existing: LibraryVoiceSample, fingerprint: LibraryVoicePrint) throws {
        let changed = LibraryVoiceSample(id: existing.id, voice: existing.voice, call: existing.call,
                                         clips: existing.clips, fingerprint: fingerprint)
        try database.execute("UPDATE voice_samples SET payload = ? WHERE id = ?", [try encoded(changed), .text(existing.id.uuidString)])
    }

    public func mergeVoice(_ source: UUID, into target: UUID) throws {
        try database.transaction {
            guard source != target, try canonicalVoice(source) == source, try canonicalVoice(target) == target else {
                throw LibraryDatabase.Failure(detail: L("Выберите два разных самостоятельных голоса."))
            }
            try database.execute("UPDATE voice_ids SET merged_into = ? WHERE id = ?",
                                 [.text(target.uuidString), .text(source.uuidString)])
        }
    }

    /// A merge is a redirect, not a move. The saved owners of every link and sample are unchanged.
    public func undoVoiceMerge(_ source: UUID) throws {
        try database.execute("UPDATE voice_ids SET merged_into = NULL WHERE id = ?", [.text(source.uuidString)])
    }

    public func likelyDuplicateVoices() throws -> [(UUID, UUID)] {
        let samples = try voiceSamples().map { (voice: try canonicalVoice($0.voice), vector: $0.fingerprint) }
        var duplicates: [UUID: Set<UUID>] = [:]
        for (i, sample) in samples.enumerated() {
            for other in samples.dropFirst(i + 1) where sample.voice != other.voice && sample.vector.model == other.vector.model {
                guard let score = VoiceSimilarity.cosine(sample.vector.values, other.vector.values), score >= 0.85 else { continue }
                let ids = [sample.voice, other.voice].sorted { $0.uuidString < $1.uuidString }
                duplicates[ids[0], default: []].insert(ids[1])
            }
        }
        return duplicates.flatMap { first, seconds in seconds.map { (first, $0) } }
    }

    public func saveFingerprint(_ fingerprint: LibraryVoicePrint, for speaker: String, in call: UUID) throws {
        try database.execute("""
            INSERT INTO call_fingerprints (call_id, speaker, payload) VALUES (?, ?, ?)
            ON CONFLICT(call_id, speaker) DO UPDATE SET payload = excluded.payload
            """, [.text(call.uuidString), .text(speaker), try encoded(fingerprint)])
    }

    public func fingerprints() throws -> [(call: UUID, speaker: String, print: LibraryVoicePrint)] {
        try database.rows("SELECT call_id, speaker, payload FROM call_fingerprints") { row in
            guard let id = LibraryDatabase.text(row, 0).flatMap(UUID.init(uuidString:)),
                  let speaker = LibraryDatabase.text(row, 1) else {
                throw LibraryDatabase.Failure(detail: "Invalid fingerprint source")
            }
            return (id, speaker, try decodeColumn(LibraryVoicePrint.self, row, 2))
        }
    }

    public func matchFingerprint(_ fingerprint: LibraryVoicePrint) throws -> (certain: UUID?, plausible: [UUID]) {
        let sorted = try voiceScores(fingerprint).sorted { $0.value > $1.value }
        let certain = sorted.first.flatMap { first in
            first.value >= 0.50 && first.value - (sorted.dropFirst().first?.value ?? -1) >= 0.10 ? first.key : nil
        }
        return (certain, sorted.filter { $0.value >= 0.50 }.map(\.key))
    }

    private func voiceScores(_ fingerprint: LibraryVoicePrint) throws -> [UUID: Double] {
        var scores: [UUID: Double] = [:]
        for sample in try voiceSamples() where sample.fingerprint.model == fingerprint.model {
            guard let score = VoiceSimilarity.cosine(fingerprint.values, sample.fingerprint.values) else { continue }
            let target = try canonicalVoice(sample.voice)
            scores[target] = max(scores[target] ?? -1, score)
        }
        return scores
    }

    public func reconsiderVoice(_ fingerprint: LibraryVoicePrint, for speaker: String, in call: UUID) throws {
        try database.transaction {
            let existing = try voiceLinks(in: call).first { $0.speaker == speaker }
            guard existing?.confirmed != true, try !excluded(speaker, in: call) else { return }
            let matches = try matchFingerprint(fingerprint)
            if let certain = matches.certain, existing == nil, try !overlappingVoice(certain, for: speaker, in: call) {
                try upsertLink(certain, for: speaker, in: call, confirmed: false)
                try updateAudioReadiness(for: call, now: clock())
            } else {
                var proposals = matches.plausible
                if let existing {
                    let canonical = try canonicalVoice(existing.voice)
                    let scores = try voiceScores(fingerprint)
                    proposals.removeAll { $0 == canonical || (scores[$0] ?? -1) - (scores[canonical] ?? -1) < 0.10 }
                }
                guard !proposals.isEmpty else { return }
                try storeVoiceSuggestions(proposals, for: speaker, in: call)
            }
        }
    }

    private func overlappingVoice(_ voice: UUID, for speaker: String, in call: UUID) throws -> Bool {
        guard let text = try transcript(for: call) else { return false }
        let spans = text.intervals.filter { $0.label == speaker }
        for link in try voiceLinks(in: call) where link.speaker != speaker {
            guard try canonicalVoice(link.voice) == voice else { continue }
            if text.intervals.contains(where: { other in
                other.label == link.speaker && spans.contains { $0.start < other.end && other.start < $0.end }
            }) { return true }
        }
        return false
    }

    private func excluded(_ speaker: String, in call: UUID) throws -> Bool {
        try database.rows("SELECT 1 FROM voice_link_exclusions WHERE call_id = ? AND speaker = ?",
                          [.text(call.uuidString), .text(speaker)]) { _ in true }.first ?? false
    }

    private func storeVoiceSuggestions(_ proposals: [UUID], for speaker: String, in call: UUID) throws {
        try database.execute("""
            INSERT INTO voice_proposals (call_id, speaker, payload) VALUES (?, ?, ?)
            ON CONFLICT(call_id, speaker) DO UPDATE SET payload = excluded.payload
            """, [.text(call.uuidString), .text(speaker), try encoded(proposals)])
    }

    public func suggestedVoices(for speaker: String, in call: UUID) throws -> [UUID] {
        try database.rows("SELECT payload FROM voice_proposals WHERE call_id = ? AND speaker = ?",
                          [.text(call.uuidString), .text(speaker)]) { row in
            try decodeColumn([UUID].self, row, 0)
        }.first ?? []
    }

    private func upsertLink(_ voice: UUID, for speaker: String, in call: UUID, confirmed: Bool) throws {
        try database.execute("""
            INSERT INTO voice_links (call_id, speaker, voice_id, confirmed) VALUES (?, ?, ?, ?)
            ON CONFLICT(call_id, speaker) DO UPDATE SET voice_id = excluded.voice_id, confirmed = excluded.confirmed
            """, [.text(call.uuidString), .text(speaker), .text(voice.uuidString), .integer(confirmed ? 1 : 0)])
    }

    private static func voiceName(_ name: String?) -> LibraryDatabase.Value {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return .null }
        return .text(name)
    }
}
