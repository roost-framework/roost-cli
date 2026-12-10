import ArgumentParser

struct GenLive: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "live",
        abstract: "Generate a resource whose index is a live page (like mix phx.gen.live)",
        discussion: """
            Writes everything 'roost gen resource' does for HTML, except that the index is a
            LivePage: the list, a create form validated as you type, and delete, without
            page reloads. Show, new, and edit stay ordinary pages, and the live forms post
            to the controller when JavaScript is unavailable.
            Without a model name, asks for the model and its fields in the terminal.
            """
    )

    @Argument(help: "Model name in PascalCase (e.g. Post). Leave it out to be asked.")
    var name: String?

    @Argument(help: "Fields in name:type format (e.g. title:string body:text published:bool)")
    var fields: [String] = []

    @Option(name: .long, help: "Scope foreign key column (e.g. user_id)")
    var scope: String?

    func run() async throws {
        guard let name else {
            guard scope == nil else {
                throw ValidationError("Pass the model name with --scope, or leave --scope out to be asked.")
            }
            let context = try resolveProject()
            let wizard = try GeneratorWizard.inTerminal(context, example: "roost gen live Post title:string")
            guard let answers = wizard.answers(for: .live, preview: { try GenLive.parse($0.arguments).resource(name: $0.name).preview(in: context) })
            else { return }
            return try await GenLive.parse(answers.arguments).run()
        }
        try await resource(name: name).run()
    }

    /// The resource command this one runs, with a live index.
    func resource(name: String) throws -> GenResource {
        // Parsed, not built with GenResource(): unparsed flags can't be read.
        var resource = try GenResource.parse([name] + fields + (scope.map { ["--scope", $0] } ?? []))
        resource.live = true
        return resource
    }
}
