import Foundation

public struct LibraryReplacement: Codable, Equatable, Sendable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct LibraryVocabulary: Codable, Equatable, Sendable {
    public var terms = ""
    public var substitutions = ""

    public init(terms: String = "", substitutions: String = "") {
        self.terms = terms
        self.substitutions = substitutions
    }

    public var replacements: [LibraryReplacement] {
        substitutions.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { return nil }
            let from = fields[0].trimmingCharacters(in: .whitespaces)
            guard !from.isEmpty else { return nil }
            return LibraryReplacement(from: from, to: fields[1].trimmingCharacters(in: .whitespaces))
        }
    }
}

public struct LibraryProject: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var title = ""
    public var context = ""
    public var vocabulary = LibraryVocabulary()

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

public struct LibraryCallContext: Codable, Equatable, Sendable {
    public var project: UUID?
    public var topic = ""
    public var terms = ""
    public var language = "ru"
    public var model = WhisperModel.large.rawValue
    public var summarize = false

    public init() {}
}

public struct LibraryRecognitionContext: Codable, Equatable, Sendable {
    public let call: LibraryCallContext
    public let project: LibraryProject?
    public let common: LibraryVocabulary
}
