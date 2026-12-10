import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenJSON: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "json",
        abstract: "Generate a model, migration, and JSON API routes",
        discussion: "Without a model name, asks for the model and its fields in the terminal."
    )

    @Argument(help: "Model name (e.g. Donut). Leave it out to be asked.")
    var name: String?

    @Argument(help: "Fields in name:type format (e.g. name:string price:double)")
    var fields: [String] = []

    func run() async throws {
        guard let name else {
            let context = try resolveProject()
            let wizard = try GeneratorWizard.inTerminal(context, example: "roost gen json Donut name:string")
            guard let answers = wizard.answers(for: .json, preview: { try GenJSON.parse($0.arguments).resource(name: $0.name).preview(in: context) })
            else { return }
            return try await GenJSON.parse(answers.arguments).run()
        }
        try await resource(name: name).run()
    }

    /// The resource command this one runs.
    func resource(name: String) throws -> GenResource {
        // Parsed, not built with GenResource(): unparsed flags can't be read.
        try GenResource.parse([name] + fields + ["--json"])
    }
}
