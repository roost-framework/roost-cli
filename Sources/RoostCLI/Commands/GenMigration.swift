import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenMigration: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "migration",
        abstract: "Generate an empty migration file"
    )

    @Argument(help: "Migration description in PascalCase (e.g. AddSlugToPosts). Leave it out to be asked.")
    var name: String?

    func run() async throws {
        let context = try resolveProject()
        let name = try name ?? GeneratorWizard.inTerminal(context, example: "roost gen migration AddSlugToPosts").migrationName()
        let description = toSnakeCaseFromPascal(name).replacing(#/[^a-z0-9_]/#) { _ in "_" }
        let filename = ProjectEditor.nextMigration(in: context.root, description: description)

        try FileCreator.create(
            at: "Sources/Migrations/\(filename)",
            in: context.root,
            content: GeneratorTemplates.emptyMigration(description: name)
        )
    }
}
