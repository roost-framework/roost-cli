import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenSchema: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "schema",
        abstract: "Generate a model and migration",
        discussion: "Without a model name, asks for the model and its fields in the terminal."
    )

    @Argument(help: "Model name (e.g. Donut). Leave it out to be asked.")
    var name: String?

    @Argument(help: "Fields in name:type format (e.g. name:string price:double)")
    var fields: [String] = []

    func run() async throws {
        let context = try resolveProject()
        guard let name else {
            let wizard = try GeneratorWizard.inTerminal(context, example: "roost gen schema Donut name:string")
            guard let answers = wizard.answers(for: .schema, preview: { try GenSchema.parse($0.arguments).preview(name: $0.name, in: context) })
            else { return }
            return try await GenSchema.parse(answers.arguments).run()
        }
        let lock = try context.lockForEditing()
        defer { close(lock) }
        let plan = try plan(name: name, in: context)
        let app = try plan.migrations.isEmpty ? nil : ProjectEditor.registeredApp(in: context, routes: [], migrations: plan.migrations)
        try FileCreator.create(plan.files, in: context.root)
        if let app { try FileCreator.update(app, in: context.root) }
        RoostUI.noora.success(.alert(
            "Generated \(.primary(name)) and its migration.",
            takeaways: GeneratorSteps.migrate(table: pluralize(toSnakeCaseFromPascal(name)))
        ))
    }

    /// What the wizard shows before it asks to generate.
    func preview(name: String, in context: ProjectContext) throws -> GeneratorWizard.Preview {
        let files = try plan(name: name, in: context).files
        try FileCreator.checkAvailable(files.map(\.0), in: context.root)
        return GeneratorWizard.Preview(files: files.map(\.0), migration: files.last?.1)
    }

    /// The model and its migration, and the migration to add to App.swift's registry when
    /// the app has one, without writing them.
    func plan(name: String, in context: ProjectContext) throws -> (files: [(String, String)], migrations: [String]) {
        try FieldParser.validateTypeName(name)
        try CoreComponents.checkModel(name, in: context)
        let parsedFields = try FieldParser.parse(fields)
        let tableName = pluralize(toSnakeCaseFromPascal(name))
        let registry = ProjectDiscovery.hasMigrationRegistry(root: context.root, appName: context.appName)
        let migration = ProjectEditor.nextMigration(in: context, description: "create_\(tableName)", registry: registry)
        let type = toPascalCase("create_\(tableName)")
        return ([
            ("Sources/\(context.appName)/Models/\(name).swift",
             GeneratorTemplates.model(name: name, tableName: tableName, fields: parsedFields)),
            (migration.path, registry
                ? GeneratorTemplates.swiftMigration(name: type, id: migration.id, tableName: tableName, fields: parsedFields)
                : GeneratorTemplates.migration(tableName: tableName, fields: parsedFields)),
        ], registry ? ["\(type)()"] : [])
    }
}
