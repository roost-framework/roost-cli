import Foundation
import Testing
@testable import RoostCLI

@Suite("Development server file watcher")
struct FileWatcherTests {
    @Test("Coalesces edits, additions and removals, including changes during a rebuild")
    func burstOfSaves() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("App.swift")
        let oldView = root.appendingPathComponent("old.esw")
        let newView = root.appendingPathComponent("new.esw")
        try Data().write(to: source)
        try Data().write(to: oldView)
        var batches: [[String]] = []
        let watcher = FileWatcher(paths: [root.path], extensions: ["swift", "esw"]) { paths in
            batches.append(paths.map { URL(fileURLWithPath: $0).lastPathComponent })
            if batches.count == 1 { try? files.removeItem(at: newView) }
        }

        // Step the polling loop without relying on wall-clock timing.
        var waits: [TimeInterval] = []
        watcher.start { delay in
            waits.append(delay)
            switch waits.count {
            case 1:
                try? files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: source.path)
            case 2:
                try? files.moveItem(at: oldView, to: newView)
                try? Data().write(to: root.appendingPathComponent("App.swift.swp"))
            case 5: watcher.stop()
            default: break
            }
        }
        #expect(batches == [["App.swift", "new.esw", "old.esw"], ["new.esw"]])
        #expect(waits.prefix(2).reduce(0, +) < 0.31)
    }
}
