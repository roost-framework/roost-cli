import ArgumentParser
@preconcurrency import Noora

struct Gen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "gen",
        abstract: "Code generators",
        discussion: "Without a generator, offers them in the terminal and asks for what the chosen one needs.",
        subcommands: [
            GenResource.self,
            GenContext.self,
            GenMigration.self,
            GenSchema.self,
            GenJSON.self,
            GenHTML.self,
            GenLive.self,
            GenAuth.self,
            GenDockerfile.self,
        ]
    )

    /// `roost gen` alone: choose a generator, which then asks its own questions.
    func run() async throws {
        guard Terminal.isInteractive() else { throw CleanExit.helpRequest(self) }
        let wizard = GeneratorWizard(prompter: NooraPrompter(noora: RoostUI.noora), project: .init(try resolveProject()))
        switch wizard.generator() {
        case .resource: try await GenResource.parse([]).run()
        case .live: try await GenLive.parse([]).run()
        case .html: try await GenHTML.parse([]).run()
        case .json: try await GenJSON.parse([]).run()
        case .schema: try await GenSchema.parse([]).run()
        case .context: try await GenContext.parse([]).run()
        case .migration: try await GenMigration.parse([]).run()
        case .auth: try await GenAuth.parse([]).run()
        case .dockerfile: try await GenDockerfile.parse([]).run()
        }
    }
}
