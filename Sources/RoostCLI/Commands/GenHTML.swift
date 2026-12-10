import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenHTML: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "html",
        abstract: "Generate a model, migration, routes, and ESW templates",
        discussion: "Without a model name, asks for the model and its fields in the terminal."
    )

    @Argument(help: "Model name (e.g. Donut). Leave it out to be asked.")
    var name: String?

    @Argument(help: "Fields in name:type format (e.g. name:string price:double)")
    var fields: [String] = []

    @Flag(name: .long, help: "Leave the controller's actions to @Resource's conventions instead of writing them out")
    var bare = false

    func run() async throws {
        guard let name else {
            guard !bare else {
                throw ValidationError("Pass the model name with --bare, or leave --bare out to be asked.")
            }
            let context = try resolveProject()
            let wizard = try GeneratorWizard.inTerminal(context, example: "roost gen html Donut name:string")
            guard let answers = wizard.answers(for: .html, preview: { try GenHTML.parse($0.arguments).resource(name: $0.name).preview(in: context) })
            else { return }
            return try await GenHTML.parse(answers.arguments).run()
        }
        try await resource(name: name).run()
    }

    /// The resource command this one runs.
    func resource(name: String) throws -> GenResource {
        // Parsed, not built with GenResource(): unparsed flags can't be read.
        try GenResource.parse([name] + fields + (bare ? ["--bare"] : []))
    }
}
