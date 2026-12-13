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

    @Option(name: .long, help: "Choose a SwiftPM build system with a separate build directory (native or swiftbuild)")
    var buildSystem: SwiftBuild.System?

    func run() async throws {
        var build = Build()
        build.watch = true
        build.port = port
        build.verbose = verbose
        build.buildSystem = buildSystem
        try await build.run()
    }
}
