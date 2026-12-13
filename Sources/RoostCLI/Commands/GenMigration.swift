import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenMigration: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "migration",
        abstract: "Generate an empty migration",
        discussion: """
            In an app whose App.swift declares 'var migrations: MigrationRegistry?', writes a Swift
            migration to Sources/<App>/Migrations/, named after its ID. A '.discovered' registry
            lists it by itself; another gets it added at '// roost:migrations'. Otherwise writes an
            SQL file to Sources/Migrations/.
            """
    )

    @Argument(help: "Migration description in PascalCase (e.g. AddSlugToPosts). Leave it out to be asked.")
    var name: String?

    /// The migration DSL's own types, which a migration of the same name would hide from the app's other migrations.
    static let reservedNames: Set<String> = [
        "Migration", "MigrationPlan", "MigrationRegistry", "SQLMigrations", "CreateTable", "AlterTable", "DropTable",
        "RenameTable", "CreateIndex", "DropIndex", "CreateEnum", "SQL", "Reversible", "Irreversible",
    ]

    func run() async throws {
        let context = try resolveProject()
        let name = try name ?? GeneratorWizard.inTerminal(context, example: "roost gen migration AddSlugToPosts").migrationName()
        let lock = try context.lockForEditing()
        defer { close(lock) }
        let description = toSnakeCaseFromPascal(name).replacing(#/[^a-z0-9_]/#) { _ in "_" }
        guard ProjectDiscovery.hasMigrationRegistry(root: context.root, appName: context.appName) else {
            let migration = ProjectEditor.nextMigration(in: context, description: description, registry: false)
            try FileCreator.create(at: migration.path, in: context.root, content: GeneratorTemplates.emptyMigration(description: name))
            return Self.done(name, path: migration.path)
        }
        // add_post_index, as in the framework's guides, declares AddPostIndex.
        let type = toPascalCase(name)
        try FieldParser.validateTypeName(type)
        guard !Self.reservedNames.contains(type) else {
            throw ValidationError("'\(type)' names one of Spectro's migration types, which this migration would hide from the others. Choose another name.")
        }
        let migration = ProjectEditor.nextMigration(in: context, description: description, registry: true)
        let directory = (migration.path as NSString).deletingLastPathComponent
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: (context.root as NSString).appendingPathComponent(directory))) ?? []
        if let taken = existing.first(where: { $0.hasSuffix("_\(description).swift") }) {
            throw ValidationError("\(directory)/\(taken) already declares \(type). Choose another name.")
        }
        let app = try ProjectEditor.registeredApp(in: context, routes: [], migrations: ["\(type)()"])
        try FileCreator.create(at: migration.path, in: context.root, content: GeneratorTemplates.emptySwiftMigration(name: type, id: migration.id))
        try FileCreator.update(app, in: context.root)
        Self.done(type, path: migration.path)
    }

    private static func done(_ name: String, path: String) {
        RoostUI.noora.success(.alert(
            "Generated the \(.primary(name)) migration.",
            takeaways: ["Write its change in \(path)", "Run \(.command("roost migrate")) to apply it"]
        ))
    }
}
