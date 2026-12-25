// Entry point: a menu bar app with no Dock icon (the icon appears while a window is open).

import AppKit
import SozvonCore

MainActor.assumeIsolated {
    if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--library-rpc" {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent("calls.sqlite3").path) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let library = try CallLibrary(root: root)
            let arguments = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: Any] ?? [:]
            let value = try LibraryMCP.call(CommandLine.arguments[3], arguments: arguments, library: library)
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
            exit(0)
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    if CommandLine.arguments.dropFirst().first == "--library-smoke" {
        do {
            #if !DEBUG
            let root = try LibrarySmoke.releaseScoreRoot(CommandLine.arguments)
            guard let lock = InstanceLock.acquire(in: root) else { throw CocoaError(.fileLocking) }
            defer { lock.release() }
            #else
            guard let root = Paths.explicitLibraryRoot else {
                fputs("SMOKE ERROR: set SOZVON_LIBRARY_DIR to an absolute scratch directory.\n", stderr)
                exit(64)
            }
            #endif
            if ProcessInfo.processInfo.environment["SOZVON_LIBRARY_HEADLESS"] == "1" {
                let library = try CallLibrary(root: root)
                let model = LibraryCallsModel(library)
                model.pipeline.resume()
                LibrarySmoke.start(model, show: { model.reload(select: $0) }, done: { exit(0) })
                RunLoop.main.run()
            }
        } catch {
            fputs("SMOKE ERROR: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
