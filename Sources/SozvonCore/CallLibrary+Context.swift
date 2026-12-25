import Foundation

extension CallLibrary {
    func createContextTables() throws {
        try database.execute("""
            CREATE TABLE IF NOT EXISTS projects (id TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL) STRICT
            """)
        try database.execute("""
            CREATE TABLE IF NOT EXISTS library_settings (key TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL) STRICT
            """)
    }

    public func projects() throws -> [LibraryProject] {
        try database.rows("SELECT payload FROM projects") { row in
            try decodeColumn(LibraryProject.self, row, 0)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    public func saveProject(_ project: LibraryProject) throws {
        try database.execute("""
            INSERT INTO projects (id, payload) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET payload = excluded.payload
            """, [.text(project.id.uuidString), try encoded(project)])
    }

    public func vocabulary() throws -> LibraryVocabulary {
        try database.rows("SELECT payload FROM library_settings WHERE key = 'vocab'") { row in
            try decodeColumn(LibraryVocabulary.self, row, 0)
        }.first ?? LibraryVocabulary()
    }

    public func saveVocabulary(_ vocabulary: LibraryVocabulary) throws {
        try database.execute("""
            INSERT INTO library_settings (key, payload) VALUES ('vocab', ?)
            ON CONFLICT (key) DO UPDATE SET payload = excluded.payload
            """, [try encoded(vocabulary)])
    }
}

func encoded(_ value: some Encodable) throws -> LibraryDatabase.Value {
    .blob(try JSONEncoder().encode(value))
}

func decodeColumn<T: Decodable>(_ type: T.Type, _ row: OpaquePointer, _ column: Int32) throws -> T {
    guard let data = LibraryDatabase.blob(row, column) else {
        throw LibraryDatabase.Failure(detail: "Missing \(type) payload")
    }
    return try JSONDecoder().decode(type, from: data)
}
