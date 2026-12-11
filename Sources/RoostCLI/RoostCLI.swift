import ArgumentParser
import Foundation

@main
struct RoostCLI: AsyncParsableCommand {
    static let version = "3.7.1"
    /// Minimum swift-roost release that generated apps depend on.
    static let frameworkVersion = "3.4.0"

    static let configuration = CommandConfiguration(
        commandName: "roost",
        abstract: "The Roost web framework CLI",
        version: version,
        subcommands: [
            New.self,
            Gen.self,
            Migrate.self,
            DB.self,
            Routes.self,
            Server.self,
            Build.self,
            Completion.self,
        ]
    )

    /// Names a mistyped command, such as `migrations` for `migrate`, before parsing.
    static func main() async {
        let arguments: [String]
        do {
            arguments = try CommandSuggestions.check(Array(CommandLine.arguments.dropFirst()), root: Self.self)
        } catch {
            FileHandle.standardError.write(Data(error.report.utf8))
            Foundation.exit(ExitCode.validationFailure.rawValue)
        }
        await main(arguments)
    }
}
