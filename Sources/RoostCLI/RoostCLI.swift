import ArgumentParser
import Foundation

@main
struct RoostCLI: AsyncParsableCommand {
    static let version = "3.10.0"
    /// Minimum swift-roost release that generated apps depend on.
    static let frameworkVersion = "4.0.0"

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
