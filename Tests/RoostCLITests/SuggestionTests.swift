import Foundation
import Testing
@testable import RoostCLI

@Suite("Suggestions for mistyped commands")
struct SuggestionTests {
    @Test("A close or truncated word suggests the command meant", arguments: [
        ("migrations", "migrate"), ("migrat", "migrate"), ("migrte", "migrate"), ("generate", "gen"),
        ("rotues", "routes"), ("sever", "server"), ("buidl", "build"),
    ])
    func closeWords(word: String, expected: String) {
        let commands = RoostCLI.configuration.subcommands.map { $0._commandName }
        #expect(Suggestion.closest(to: word, in: commands) == expected)
    }

    @Test("A word like no command suggests nothing")
    func farWords() {
        let commands = RoostCLI.configuration.subcommands.map { $0._commandName }
        #expect(Suggestion.closest(to: "frobnicate", in: commands) == nil)
        #expect(Suggestion.closest(to: "x", in: commands) == nil)
    }

    @Test("Swapping two neighbouring letters counts as one edit")
    func transposition() {
        #expect(Suggestion.editDistance("statsu", "status") == 1)
        #expect(Suggestion.editDistance("rolback", "rollback") == 1)
        #expect(Suggestion.editDistance("", "up") == 2)
    }

    @Test("An unknown command is refused with a suggestion, even with --help")
    func unknownRootCommand() throws {
        for arguments in [["migrations"], ["migrations", "--help"], ["help", "migrations"]] {
            let error = #expect(throws: CommandSuggestions.UnknownCommand.self) {
                try CommandSuggestions.check(arguments, root: RoostCLI.self)
            }
            #expect(error?.description == "Unknown command 'migrations'. Did you mean 'migrate'?")
            #expect(error?.report == """
                Error: Unknown command 'migrations'. Did you mean 'migrate'?
                Usage: roost <subcommand>
                  See 'roost --help' for more information.

                """)
        }
    }

    @Test("Mistyped generators and migrate commands name their group")
    func unknownSubcommands() {
        let generator = #expect(throws: CommandSuggestions.UnknownCommand.self) {
            try CommandSuggestions.check(["gen", "resorce", "Post"], root: RoostCLI.self)
        }
        #expect(generator?.description == "Unknown gen command 'resorce'. Did you mean 'resource'?")
        #expect(generator?.report.contains("Usage: roost gen <subcommand>") == true)
        let migrate = #expect(throws: CommandSuggestions.UnknownCommand.self) {
            try CommandSuggestions.check(["migrate", "rolback", "--step", "1"], root: RoostCLI.self)
        }
        #expect(migrate?.description == "Unknown migrate command 'rolback'. Did you mean 'rollback'?")
        let unrelated = #expect(throws: CommandSuggestions.UnknownCommand.self) {
            try CommandSuggestions.check(["frobnicate"], root: RoostCLI.self)
        }
        #expect(unrelated?.description == "Unknown command 'frobnicate'.")
    }

    @Test("Known commands, options, and arguments pass unchanged", arguments: [
        [], ["--version"], ["--help"], ["--generate-completion-script", "zsh"], ["migrate"], ["migrate", "--help"],
        ["migrate", "rollback", "--step=1"], ["db", "setup"], ["gen", "resource", "Post", "title:string"],
        ["new", "migrations"], ["help", "migrate", "down"], ["completion", "zsh"],
    ])
    func knownCommands(arguments: [String]) throws {
        #expect(try CommandSuggestions.check(arguments, root: RoostCLI.self) == arguments)
    }

    @Test("A group's help subcommand becomes roost help <group>")
    func groupHelp() throws {
        #expect(try CommandSuggestions.check(["migrate", "help"], root: RoostCLI.self) == ["help", "migrate"])
        #expect(try CommandSuggestions.check(["migrate", "help", "down"], root: RoostCLI.self) == ["help", "migrate", "down"])
        #expect(throws: CommandSuggestions.UnknownCommand.self) {
            try CommandSuggestions.check(["migrate", "help", "dwon"], root: RoostCLI.self)
        }
    }
}
