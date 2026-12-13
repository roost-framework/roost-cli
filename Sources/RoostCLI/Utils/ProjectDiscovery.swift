import Foundation

/// Discovers the Roost project structure from the current directory.
enum ProjectDiscovery {

    /// Finds the project root by looking for Package.swift.
    static func findRoot(from dir: String = FileManager.default.currentDirectoryPath) -> String? {
        var candidate = URL(fileURLWithPath: dir).standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Package.swift").path) {
                return candidate.path
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return nil }
            candidate = parent
        }
    }

    /// Extracts the main executable target name from Package.swift.
    static func findAppName(in root: String) -> String? {
        let packagePath = (root as NSString).appendingPathComponent("Package.swift")
        guard let content = try? String(contentsOfFile: packagePath, encoding: .utf8) else {
            return nil
        }

        // Look for .executableTarget(name: "AppName"
        let pattern = #/\.executableTarget\(\s*name:\s*"([^"]+)"/#
        if let match = content.firstMatch(of: pattern) {
            return String(match.output.1)
        }

        // Fallback: look for Sources/<name>/App.swift directories
        let sourcesDir = (root as NSString).appendingPathComponent("Sources")
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: sourcesDir) {
            for entry in entries {
                let appFile = (sourcesDir as NSString)
                    .appendingPathComponent(entry)
                    .appending("/App.swift")
                if FileManager.default.fileExists(atPath: appFile) {
                    return entry
                }
            }
        }

        return nil
    }

    /// Returns the Sources/<AppName> directory path.
    static func sourcesDir(root: String, appName: String) -> String {
        (root as NSString)
            .appendingPathComponent("Sources")
            .appending("/\(appName)")
    }

    /// Returns the Sources/Migrations directory path.
    static func migrationsDir(root: String) -> String {
        (root as NSString)
            .appendingPathComponent("Sources")
            .appending("/Migrations")
    }

    /// Whether App.swift declares `var migrations: MigrationRegistry?`. Such an app keeps its
    /// migrations in Swift, in `Sources/<App>/Migrations/`; without one, `App migrate` runs the
    /// SQL files in `Sources/Migrations/`.
    static func hasMigrationRegistry(root: String, appName: String) -> Bool {
        let app = sourcesDir(root: root, appName: appName) + "/App.swift"
        guard let content = try? String(contentsOfFile: app, encoding: .utf8) else { return false }
        return content.contains(#/(?m)^\s*(public\s+)?var\s+migrations\s*:\s*MigrationRegistry\?/#)
    }

    /// Whether App.swift's registry is `.discovered`, which swift-roost's RoostMigrations plugin fills
    /// with the files in `Sources/<App>/Migrations/`: a generator writes the file and nothing else.
    static func discoversMigrations(in appSource: String) -> Bool {
        appSource.contains(#/(?m)^\s*(public\s+)?var\s+migrations\s*:\s*MigrationRegistry\?\s*\{\s*(return\s+)?\.discovered\s*\}/#)
    }

    /// Whether the app has migrations, SQL files or a registry, and so a database.
    static func hasMigrations(root: String, appName: String) -> Bool {
        FileManager.default.fileExists(atPath: migrationsDir(root: root))
            || hasMigrationRegistry(root: root, appName: appName)
    }

    /// Follow the project's Roost version even when the CLI has been upgraded.
    /// Before the first resolve, use the lower bound in a generated manifest.
    static func usesModelChangesets(
        root: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["ROOST_ECOSYSTEM_PATH"] != nil || environment["ROOST_FRAMEWORK_PATH"] != nil { return true }
        if let version = resolvedFrameworkVersion(root: root, environment: environment) {
            return !isVersion(version, olderThan: "4.0.0")
        }
        let path = (root as NSString).appendingPathComponent("Package.swift")
        let generated = #/roost-framework\/swift-roost(?:\.git)?"\s*,\s*from:\s*"([\d.]+)"/#
        guard let manifest = try? String(contentsOfFile: path, encoding: .utf8),
              let match = manifest.firstMatch(of: generated) else { return true }
        return !isVersion(String(match.output.1), olderThan: "4.0.0")
    }

    /// Where the app's swift-roost comes from: the checkout the generated Package.swift's
    /// variables name, or the release in Package.resolved. `nil` before the first resolve.
    static func frameworkSource(
        root: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let checkout = environment["ROOST_FRAMEWORK_PATH"] { return "the checkout at \(checkout)" }
        if let ecosystem = environment["ROOST_ECOSYSTEM_PATH"] {
            let checkout = "\(ecosystem)/swift-roost"
            let path = FileManager.default.fileExists(atPath: "\(checkout)/Package.swift") ? checkout : "\(ecosystem)/Roost"
            return "the checkout at \(path)"
        }
        return resolvedFrameworkVersion(root: root, environment: environment).map { "swift-roost \($0)" }
    }

    /// The swift-roost release in the app's Package.resolved. `nil` before the first
    /// resolve and for a local checkout, which has no version. SwiftPM keeps a remote
    /// pin after the app switches to a checkout, so the generated Package.swift's
    /// checkout variables are checked first.
    static func resolvedFrameworkVersion(
        root: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard environment["ROOST_FRAMEWORK_PATH"] == nil, environment["ROOST_ECOSYSTEM_PATH"] == nil else { return nil }
        struct Resolved: Decodable {
            struct Pin: Decodable {
                struct State: Decodable { let version: String? }
                let identity: String
                let state: State
            }
            let pins: [Pin]
        }
        let path = (root as NSString).appendingPathComponent("Package.resolved")
        guard let data = FileManager.default.contents(atPath: path),
              let resolved = try? JSONDecoder().decode(Resolved.self, from: data) else { return nil }
        return resolved.pins.first { $0.identity == "swift-roost" }?.state.version
    }
}
