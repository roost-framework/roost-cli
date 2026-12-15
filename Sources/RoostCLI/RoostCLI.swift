import ArgumentParser
import Foundation
#if canImport(RoostBuildSession)
import RoostBuildSession
#endif

@main
struct RoostCLI: AsyncParsableCommand {
    static let version = "3.12.0"
    /// Minimum swift-roost release that generated apps depend on.
    static let frameworkVersion = "4.2.0"

    static let configuration = CommandConfiguration(
        commandName: "roost",
        abstract: "The Roost web framework CLI",
        version: version,
        subcommands: [
            New.self,
            Setup.self,
            Gen.self,
            Migrate.self,
            DB.self,
            Routes.self,
            Server.self,
            Build.self,
            Completion.self,
        ]
    )

    /// Names a mistyped command, such as `migrations` for `migrate`, before parsing, and
    /// draws a mistake in the arguments as an error alert on a terminal.
    static func main() async {
        #if canImport(RoostBuildSession)
        // Re-exec the installed CLI so a build service failure cannot take down the server.
        if CommandLine.arguments.dropFirst().first == "--roost-build-session" {
            await BuildSessionService.main(arguments: Array(CommandLine.arguments.dropFirst(2)))
            return
        }
        #endif
        let arguments: [String]
        do {
            arguments = try CommandSuggestions.check(Array(CommandLine.arguments.dropFirst()), root: Self.self)
        } catch {
            if !ArgumentAlert.draw(report: error.report) {
                FileHandle.standardError.write(Data(error.report.utf8))
            }
            Foundation.exit(ExitCode.validationFailure.rawValue)
        }
        do {
            var command = try parseAsRoot(arguments)
            if var asynchronous = command as? AsyncParsableCommand {
                try await asynchronous.run()
            } else {
                try command.run()
            }
        } catch {
            if exitCode(for: error) == .validationFailure, ArgumentAlert.draw(report: fullMessage(for: error)) {
                Foundation.exit(ExitCode.validationFailure.rawValue)
            }
            exit(withError: error)
        }
    }
}
