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
            guard let answers = wizard.answers(for: .schema) else { return }
            return try await GenSchema.parse(answers.arguments).run()
        }
        try FieldParser.validateTypeName(name)
        let parsedFields = try FieldParser.parse(fields)
        let tableName = pluralize(toSnakeCaseFromPascal(name))

        // Generate model
        try FileCreator.create(
            at: "Sources/\(context.appName)/Models/\(name).swift",
            in: context.root,
            content: GeneratorTemplates.model(
                name: name,
                tableName: tableName,
                fields: parsedFields
            )
        )

        // Generate migration
        let migrationFile = ProjectEditor.nextMigration(in: context.root, description: "create_\(tableName)")
        try FileCreator.create(
            at: "Sources/Migrations/\(migrationFile)",
            in: context.root,
            content: GeneratorTemplates.migration(
                tableName: tableName,
                fields: parsedFields
            )
        )
    }
}
