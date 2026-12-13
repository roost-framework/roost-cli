import Foundation
import Testing
@testable import RoostCLI

@Suite("Development server file watcher")
struct FileWatcherTests {
    @Test("Notices changes during both the initial build and a rebuild, grouping a burst of saves")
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
        let watcher = FileWatcher(paths: [root.path], extensions: ["swift", "esw"])

        // The user saves while the initial build is still running.
        try Data("edited".utf8).write(to: source)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: source.path)

        // Step the polling loop without relying on wall-clock timing.
        var waits: [TimeInterval] = []
        watcher.start(afterSuccessfulBuild: true, wait: { delay in
            waits.append(delay)
            switch waits.count {
            case 2:
                try? files.moveItem(at: oldView, to: newView)
                try? Data().write(to: root.appendingPathComponent("App.swift.swp"))
            case 5: watcher.stop()
            default: break
            }
        }) { paths in
            batches.append(paths.map { URL(fileURLWithPath: $0).lastPathComponent })
            if batches.count == 1 { try? files.removeItem(at: newView) }
            return true
        }
        #expect(batches == [["App.swift", "new.esw", "old.esw"], ["new.esw"]])
        #expect(waits.prefix(2).reduce(0, +) < 0.31)
    }

    @Test("An identical save is ignored after success and retries after a failure", arguments: [true, false])
    func identicalSave(initialSuccess: Bool) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("page.esw")
        try Data("before".utf8).write(to: source)
        let watcher = FileWatcher(paths: [root.path], extensions: ["esw"])
        var waits = 0
        var attempts: [Int] = []
        watcher.start(afterSuccessfulBuild: initialSuccess, wait: { _ in
            waits += 1
            if waits == 9 { watcher.stop(); return }
            // Each save takes one poll followed by one debounce interval.
            guard !waits.isMultiple(of: 2) else { return }
            let text = waits == 1 ? "before" : "after"
            try? Data(text.utf8).write(to: source, options: .atomic)
            let date = Date(timeIntervalSince1970: Double(waits))
            try? files.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        }) { _ in
            attempts.append(waits / 2)
            return waits / 2 != 2
        }
        #expect(attempts == (initialSuccess ? [2, 3] : [1, 2, 3]))
    }
}
