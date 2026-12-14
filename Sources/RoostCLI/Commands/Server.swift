import ArgumentParser
import Foundation

struct Server: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "server",
        abstract: "Start the development server with auto-rebuild (alias for build --watch)"
    )

    @Option(name: .long, help: "Port to run on")
    var port: Int?

    @Flag(name: .long, help: "Show everything swift build prints, not only the errors and warnings in your code")
    var verbose: Bool = false

    @Flag(name: .long, inversion: .prefixedNo, help: "Reuse Swift Build across edits when supported (default).")
    var persistentBuild: Bool?

    @Flag(name: .long, help: "Apply pending migrations once before serving.")
    var migrate = false

    func run() async throws {
        var build = Build()
        build.watch = true
        build.port = port
        build.verbose = verbose
        build.persistentBuild = persistentBuild
        build.migrate = migrate
        try await build.run()
    }
}
