import Foundation

/// Watches directories for file changes using polling.
final class FileWatcher {
    /// Directories to watch recursively
    private let watchPaths: [String]
    /// File extensions to monitor
    private let extensions: Set<String>
    private var running = true
    private var previous: [String: Date] = [:]
    private var contents: [String: Data] = [:]

    init(paths: [String], extensions: Set<String>) {
        self.watchPaths = paths
        self.extensions = extensions
        // Take the snapshot before the initial build so a save during it is noticed too.
        previous = scanAll()
        for path in previous.keys {
            contents[path] = try? Data(contentsOf: URL(fileURLWithPath: path))
        }
    }

    /// The callback returns whether the build succeeded. After a failure, even a save
    /// with identical contents retries the build.
    func start(
        afterSuccessfulBuild: Bool,
        wait: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:),
        onChange: ([String]) -> Bool
    ) {
        var succeeded = afterSuccessfulBuild
        while running {
            wait(0.2)
            guard running, scanAll() != previous else { continue }

            wait(0.1)
            guard running else { break }
            let current = scanAll()
            // Read only files whose timestamps changed. Report additions, removals
            // and unreadable files even when neither snapshot has their contents.
            var changed: [String] = []
            for path in Set(previous.keys).union(current.keys) where previous[path] != current[path] {
                let old = contents[path]
                contents[path] = current[path] == nil ? nil : try? Data(contentsOf: URL(fileURLWithPath: path))
                if !succeeded || old == nil || contents[path] != old { changed.append(path) }
            }
            previous = current
            if !changed.isEmpty { succeeded = onChange(changed.sorted()) }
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
