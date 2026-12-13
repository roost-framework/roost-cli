import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenContext: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "context",
        abstract: "Generate a Phoenix-style context for an existing model",
        discussion: "Without a model name, asks for the model and its fields in the terminal."
    )

    @Argument(help: "Model name in PascalCase (e.g. Post). Leave it out to be asked.")
    var name: String?

    @Argument(help: "Fields in name:type format (e.g. title:string body:text)")
    var fields: [String] = []

    @Option(name: .long, help: "Scope foreign key column (e.g. user_id)")
    var scope: String?

    func run() async throws {
        let context = try resolveProject()
        guard let name else {
            guard scope == nil else {
                throw ValidationError("Pass the model name with --scope, or leave --scope out to be asked.")
            }
            let wizard = try GeneratorWizard.inTerminal(context, example: "roost gen context Post title:string")
            guard let answers = wizard.answers(for: .context, preview: { try GenContext.parse($0.arguments).preview(name: $0.name, in: context) })
            else { return }
            return try await GenContext.parse(answers.arguments).run()
        }
        let lock = try context.lockForEditing()
        defer { close(lock) }
        let file = try file(name: name, in: context)
        try FileCreator.create(at: file.0, in: context.root, content: file.1)
        RoostUI.noora.success(.alert("Generated \(.primary("\(pluralize(name))Context")) for \(name)."))
    }

    /// What the wizard shows before it asks to generate.
    func preview(name: String, in context: ProjectContext) throws -> GeneratorWizard.Preview {
        let file = try file(name: name, in: context)
        try FileCreator.checkAvailable([file.0], in: context.root)
        return GeneratorWizard.Preview(files: [file.0])
    }

    /// The context, without writing it.
    func file(name: String, in context: ProjectContext) throws -> (String, String) {
        try FieldParser.validateTypeName(name)
        let parsedFields = try FieldParser.parse(fields)
        let pluralName = pluralize(name)
        return (
            "Sources/\(context.appName)/Contexts/\(pluralName)Context.swift",
            GeneratorTemplates.contextTemplate(name: name, pluralName: pluralName, fields: parsedFields, scopeKey: scope,
                modelChangesets: ProjectDiscovery.usesModelChangesets(root: context.root))
        )
    }
}
