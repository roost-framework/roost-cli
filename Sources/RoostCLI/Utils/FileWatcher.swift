import Foundation

/// Watches directories for file changes using polling.
final class FileWatcher {
    /// Directories to watch recursively
    private let watchPaths: [String]
    /// File extensions to monitor
    private let extensions: Set<String>
    /// Callback when changes detected
    private let onChange: ([String]) -> Void

    private var running = true

    init(
        paths: [String],
        extensions: Set<String>,
        onChange: @escaping ([String]) -> Void
    ) {
        self.watchPaths = paths
        self.extensions = extensions
        self.onChange = onChange
    }

    /// Scan once more after the first edit so a burst of saves triggers one build.
    func start(wait: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)) {
        var previous = scanAll()
        while running {
            wait(0.2)
            guard running, scanAll() != previous else { continue }

            wait(0.1)
            guard running else { break }
            let current = scanAll()
            // Include additions, removals and replacements with an older timestamp,
            // even if they happened during the wait.
            let changed = Set(previous.keys).union(current.keys).filter { previous[$0] != current[$0] }
            previous = current
            if !changed.isEmpty { onChange(changed.sorted()) }
        }
    }

    /// Stop the watcher.
    func stop() {
        running = false
    }

    // MARK: - Private

    private func scanAll() -> [String: Date] {
        var result: [String: Date] = [:]
        let fm = FileManager.default

        for watchPath in watchPaths {
            guard let enumerator = fm.enumerator(atPath: watchPath) else { continue }

            while let relative = enumerator.nextObject() as? String {
                // Skip temp files
                let filename = (relative as NSString).lastPathComponent
                if filename.hasPrefix(".#") { continue }
                if filename.hasSuffix(".swp") || filename.hasSuffix("~") || filename.hasSuffix(".tmp") {
                    continue
                }

                let ext = (relative as NSString).pathExtension
                guard extensions.contains(ext) else { continue }

                let fullPath = (watchPath as NSString).appendingPathComponent(relative)
                if let attrs = try? fm.attributesOfItem(atPath: fullPath),
                   let modDate = attrs[.modificationDate] as? Date
                {
                    result[fullPath] = modDate
                }
            }
        }

        return result
    }
}
