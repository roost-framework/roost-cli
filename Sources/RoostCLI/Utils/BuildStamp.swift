import Foundation

/// Remembers roost's last build of the app, so that a command which only runs the app's
/// executable, such as `roost migrate status`, skips `swift build` when nothing changed.
///
/// A build of an unchanged app still takes SwiftPM several seconds. The stamp,
/// `.build/roost/<App>.stamp`, holds the time the build started; its own modification
/// time is when the build ended. The executable is current when no input changed after
/// the start, and nothing rewrote the executable after the end: a `swift build` run by
/// hand, perhaps against another checkout, makes roost build once more.
enum BuildStamp {
    /// The environment variables through which a generated Package.swift uses local checkouts.
    static let checkoutVariables = ["ROOST_ECOSYSTEM_PATH", "ROOST_FRAMEWORK_PATH", "ROOST_ESW_PATH"]

    static func stampPath(root: String, product: String) -> String {
        (root as NSString).appendingPathComponent(".build/roost/\(product).stamp")
    }

    /// The executable `swift build --product <product>` writes in debug.
    static func executablePath(root: String, product: String) -> String {
        (root as NSString).appendingPathComponent(".build/debug/\(product)")
    }

    /// Whether the executable roost last built is newer than everything it is built from.
    ///
    /// Always `false` for an app that depends on a local checkout: those sources change
    /// outside the app, where this does not look.
    static func isCurrent(
        root: String, product: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard !usesLocalPackages(root: root, environment: environment),
              let stamp = try? String(contentsOfFile: stampPath(root: root, product: product), encoding: .utf8),
              let started = Double(stamp.trimmingCharacters(in: .whitespacesAndNewlines)).map(Date.init(timeIntervalSince1970:)),
              let ended = modificationDate(stampPath(root: root, product: product)),
              let executable = modificationDate(executablePath(root: root, product: product)),
              executable <= ended else { return false }
        return inputs(root: root).allSatisfy { modificationDate($0).map { $0 < started } ?? false }
    }

    /// Records a successful build of `product` that started at `started`.
    ///
    /// An app on a local checkout gets no stamp, so the next command builds it again.
    static func record(
        root: String, product: String, started: Date, environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let path = stampPath(root: root, product: product)
        guard !usesLocalPackages(root: root, environment: environment) else {
            try? FileManager.default.removeItem(atPath: path)
            return
        }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? Data("\(started.timeIntervalSince1970)\n".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Whether the app builds against a checkout on this machine: one of the generated
    /// Package.swift's variables is set, its Package.swift names a dependency by a literal
    /// path, or `swift package edit` put one in `Packages/`.
    static func usesLocalPackages(root: String, environment: [String: String]) -> Bool {
        if checkoutVariables.contains(where: { environment[$0] != nil }) { return true }
        if FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent("Packages")) { return true }
        let manifest = (try? String(contentsOfFile: (root as NSString).appendingPathComponent("Package.swift"), encoding: .utf8)) ?? ""
        return manifest.contains(#/\.package\(\s*(name:\s*"[^"]*"\s*,\s*)?path:\s*"/#)
    }

    /// Package.swift, Package.resolved, and every file and folder under Sources/, the
    /// folders because removing or renaming a file changes only the folder's time.
    static func inputs(root: String) -> [String] {
        let manager = FileManager.default
        var paths = ["Package.swift", "Package.resolved", "Sources"]
            .map { (root as NSString).appendingPathComponent($0) }
            .filter { manager.fileExists(atPath: $0) }
        let sources = (root as NSString).appendingPathComponent("Sources")
        paths += (manager.subpaths(atPath: sources) ?? []).map { (sources as NSString).appendingPathComponent($0) }
        return paths
    }

    private static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
