import Foundation
@preconcurrency import Noora

enum FileCreator {
    struct Conflict: Error, CustomStringConvertible {
        let path: String
        var description: String { "Refusing to overwrite '\(path)'. Rename the resource or move the existing file first." }
    }

    static func checkAvailable(_ paths: [String], in baseDir: String) throws {
        for path in paths {
            if FileManager.default.fileExists(atPath: (baseDir as NSString).appendingPathComponent(path)) {
                throw Conflict(path: path)
            }
        }
    }

    static func create(_ files: [(String, String)], in baseDir: String) throws {
        try checkAvailable(files.map(\.0), in: baseDir)
        for (path, content) in files { try write(at: path, in: baseDir, content: content) }
        hintAtRegistry(files.map(\.0))
    }

    /// Creates a file at the given path relative to `baseDir`, and prints `  create  <path>`.
    static func create(
        at relativePath: String,
        in baseDir: String,
        content: String
    ) throws {
        try write(at: relativePath, in: baseDir, content: content)
        hintAtRegistry([relativePath])
    }

    /// Writes the App.swift that ``ProjectEditor/registeredApp(in:routes:plugs:services:migrations:)``
    /// returned, and prints `  update  Sources/<App>/App.swift`.
    static func update(_ app: (path: String, content: String), in root: String) throws {
        try app.content.write(toFile: app.path, atomically: true, encoding: .utf8)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        print(RoostUI.change("update", app.path.hasPrefix(prefix) ? String(app.path.dropFirst(prefix.count)) : app.path, .warning))
    }

    /// The line printed after a generator writes an SQL migration, in an app without a registry.
    static let registryHint = "This app keeps SQL migrations. Run 'roost migrate convert' to write them in Swift."

    /// Whether `paths` include an SQL migration, which only an app without a registry gets.
    static func includesSQLMigration(_ paths: [String]) -> Bool {
        paths.contains { $0.hasPrefix("\(MigrationConversion.legacyDirectory)/") && $0.hasSuffix(".sql") }
    }

    /// Points at `roost migrate convert` once a generator has written an SQL migration.
    private static func hintAtRegistry(_ paths: [String]) {
        if includesSQLMigration(paths) { print(RoostUI.paint(.muted, registryHint)) }
    }

    private static func write(
        at relativePath: String,
        in baseDir: String,
        content: String
    ) throws {
        let fullPath = (baseDir as NSString).appendingPathComponent(relativePath)
        try checkAvailable([relativePath], in: baseDir)
        let dir = (fullPath as NSString).deletingLastPathComponent

        try FileManager.default.createDirectory(
            atPath: dir,
            withIntermediateDirectories: true
        )
        try Data(content.utf8).write(to: URL(fileURLWithPath: fullPath), options: .withoutOverwriting)

        print(RoostUI.change("create", relativePath, .success))
    }
}

/// The next steps generators name after writing their files.
enum GeneratorSteps {
    /// Applying the migration that creates `table`.
    static func migrate(table: String) -> [TerminalText] {
        ["Run \(.command("roost migrate")) to create the \(table) table, or \(.command("roost db setup")) if the database doesn't exist yet"]
    }
}
