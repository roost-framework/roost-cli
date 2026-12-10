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
        try FileCreator.create(files(name: name, in: context), in: context.root)
    }

    /// What the wizard shows before it asks to generate.
    func preview(name: String, in context: ProjectContext) throws -> GeneratorWizard.Preview {
        let files = try files(name: name, in: context)
        try FileCreator.checkAvailable(files.map(\.0), in: context.root)
        return GeneratorWizard.Preview(files: files.map(\.0), migration: files.last?.1)
    }

    /// The model and its migration, without writing them.
    func files(name: String, in context: ProjectContext) throws -> [(String, String)] {
        try FieldParser.validateTypeName(name)
        let parsedFields = try FieldParser.parse(fields)
        let tableName = pluralize(toSnakeCaseFromPascal(name))
        let migrationFile = ProjectEditor.nextMigration(in: context.root, description: "create_\(tableName)")
        return [
            ("Sources/\(context.appName)/Models/\(name).swift",
             GeneratorTemplates.model(name: name, tableName: tableName, fields: parsedFields)),
            ("Sources/Migrations/\(migrationFile)", GeneratorTemplates.migration(tableName: tableName, fields: parsedFields)),
        ]
    }
}
