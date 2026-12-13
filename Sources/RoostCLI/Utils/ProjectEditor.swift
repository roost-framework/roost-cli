import Foundation

/// Only edit explicit insertion points in a generated app. Handwritten files
/// remain owned by the developer, and an unsupported structure fails before generation.
enum ProjectEditor {
    struct MissingMarker: Error, CustomStringConvertible {
        let marker: String
        var description: String {
            switch marker {
            case "services":
                "Add 'var services: [any Service] { [\n        // roost:services\n    ] }' to App.swift, then rerun the generator."
            case "migrations":
                "Add '// roost:migrations' inside the MigrationRegistry of App.swift's migrations, then rerun the generator."
            default:
                "Add '// roost:\(marker)' inside App.swift's \(marker) declaration, then rerun the generator."
            }
        }
    }

    /// App.swift with a generator's additions, which ``FileCreator/update(_:in:)`` writes.
    struct AppEdit {
        /// The file's absolute path.
        let path: String
        let content: String
        /// The lines added before each marker, such as `("migrations", ["AddSlugToPosts()"])`.
        let additions: [(kind: String, lines: [String])]
    }

    static func registeredApp(
        in context: ProjectContext, routes: [String], plugs: [String] = [], services: [String] = [], migrations: [String] = []
    ) throws -> AppEdit {
        let path = "Sources/\(context.appName)/App.swift"
        let full = (context.root as NSString).appendingPathComponent(path)
        var content = try String(contentsOfFile: full, encoding: .utf8)
        // The RoostMigrations plugin lists a `.discovered` registry's new files by itself.
        let migrations = ProjectDiscovery.discoversMigrations(in: content) ? [] : migrations
        let all = [("routes", routes), ("plugs", plugs), ("services", services), ("migrations", migrations)]
        for (kind, additions) in all where !additions.isEmpty {
            let marker = "// roost:\(kind)"
            guard let range = content.range(of: marker) else { throw MissingMarker(marker: kind) }
            // Indent additions like the marker line.
            let lineStart = content[..<range.lowerBound].lastIndex(of: "\n").map(content.index(after:)) ?? content.startIndex
            let indent = "\n" + content[lineStart..<range.lowerBound]
            content = content.replacingOccurrences(of: marker, with: additions.joined(separator: indent) + indent + marker)
        }
        return AppEdit(path: full, content: content, additions: all.filter { !$0.1.isEmpty }.map { (kind: $0.0, lines: $0.1) })
    }

    /// A new migration's ID, `<epoch seconds>_<description>`, and its path in the app: a Swift
    /// file in `Sources/<App>/Migrations/` for an app with a registry, an SQL file in
    /// `Sources/Migrations/` otherwise. The ID sorts after the migrations already there, so a
    /// table is created before the tables that reference it.
    static func nextMigration(in context: ProjectContext, description: String, registry: Bool, offset: Int = 0) -> (path: String, id: String) {
        let directory = registry ? "Sources/\(context.appName)/Migrations" : "Sources/Migrations"
        // A registry may also list SQL history, bundled from a directory such as Migrations/SQL.
        let files = FileManager.default.subpaths(atPath: (context.root as NSString).appendingPathComponent(directory)) ?? []
        let latest = files.compactMap { Int64(($0 as NSString).lastPathComponent.split(separator: "_").first ?? "") }.max() ?? 0
        // Spectro migration versions use Unix seconds, not calendar timestamps.
        let now = Int64(Date().timeIntervalSince1970)
        let id = "\(max(now, latest + 1) + Int64(offset))_\(description)"
        return ("\(directory)/\(id).\(registry ? "swift" : "sql")", id)
    }
}
