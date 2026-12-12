import ArgumentParser
import Foundation
import Testing
@testable import RoostCLI

@Suite("roost migrate's arguments")
struct MigrateArgumentTests {
    private func parse(_ arguments: [String]) throws -> any ParsableCommand {
        try RoostCLI.parseAsRoot(arguments)
    }

    @Test("migrate alone applies the pending migrations")
    func defaultUp() throws {
        #expect(try parse(["migrate"]) is Migrate.Up)
    }

    @Test("rollback is down, and both pass the count to the app", arguments: [
        (["migrate", "rollback", "--step=1"], ["down", "--step", "1"]),
        (["migrate", "rollback"], ["down", "--step", "1"]),
        (["migrate", "down"], ["down", "--step", "1"]),
        (["migrate", "down", "--step", "3"], ["down", "--step", "3"]),
        (["migrate", "down", "--step", "0"], ["down", "--step", "0"]),
        (["migrate", "down", "--all"], ["down", "--all"]),
    ])
    func rollback(arguments: [String], expected: [String]) throws {
        let command = try parse(arguments)
        let options = (command as? Migrate.Down)?.rollback ?? (command as? Migrate.RollbackCommand)?.rollback
        #expect(options?.arguments == expected)
    }

    @Test("Wrong options are refused before anything is built", arguments: [
        (["migrate", "down", "--stpe", "1"], "Unknown option '--stpe'. Did you mean '--step'?"),
        (["migrate", "down", "--step", "1", "--all"], "Pass --step or --all, not both."),
        (["migrate", "rollback", "--step=-1"], "--step takes 0 or more, not -1."),
        (["migrate", "up", "--step", "1"],
         "roost migrate up applies every pending migration and takes no --step.\nTo roll back the newest migration, run: roost migrate down --step 1"),
        (["migrate", "--step", "2"],
         "roost migrate up applies every pending migration and takes no --step.\nTo roll back the newest 2, run: roost migrate down --step 2"),
        (["migrate", "up", "--all"],
         "roost migrate up applies every pending migration and takes no --all.\nTo roll back every migration, run: roost migrate down --all"),
        (["migrate", "status", "--format", "yaml"], "The value 'yaml' is invalid for '--format <format>'"),
        (["migrate", "plan", "--direction", "sideways"], "The value 'sideways' is invalid for '--direction <direction>'"),
    ])
    func refused(arguments: [String], message: String) {
        do {
            _ = try parse(arguments)
            Issue.record("\(arguments) parsed")
        } catch {
            #expect(RoostCLI.message(for: error).hasPrefix(message))
            #expect(RoostCLI.exitCode(for: error) == .validationFailure)
        }
    }

    @Test("Credentials pass through unchanged, each with the variable it replaces")
    func credentials() throws {
        let up = try #require(try parse(["migrate", "up", "--username", "app", "--database", "app_test"]) as? Migrate.Up)
        #expect(up.credentials.arguments == ["--username", "app", "--database", "app_test"])
        #expect(up.credentials.given.map(\.variable) == ["DB_USER", "DB_NAME"])
    }

    @Test("Help for migrate is roost's own")
    func help() {
        let help = RoostCLI.helpMessage(for: Migrate.self)
        #expect(help.contains("USAGE: roost migrate <subcommand>"))
        #expect(help.contains("roost migrate down                roll back the newest migration"))
        #expect(!help.contains("migrations <subcommand>"))
        #expect(RoostCLI.helpMessage(for: Migrate.Down.self).contains("USAGE: roost migrate down [--step <step>] [--all]"))
    }

    @Test("The completion script offers the migrate commands, rollback included", arguments: CompletionShell.allCases)
    func completion(shell: CompletionShell) {
        let script = RoostCLI.completionScript(for: shell)
        for command in ["up", "down", "rollback", "status", "plan", "convert", "completion"] {
            #expect(script.contains(command), "\(shell.rawValue) lacks \(command)")
        }
    }

    @Test("roost completion picks the shell of $SHELL")
    func loginShell() {
        #expect(Completion.loginShell(["SHELL": "/bin/zsh"]) == .zsh)
        #expect(Completion.loginShell(["SHELL": "/opt/homebrew/bin/fish"]) == .fish)
        #expect(Completion.loginShell(["SHELL": "/bin/tcsh"]) == nil)
        #expect(Completion.loginShell([:]) == nil)
    }
}
