import ArgumentParser
import Testing
@testable import RoostCLI

@Suite("Argument errors drawn as alerts")
struct ArgumentAlertTests {
    @Test("A hint after the message is a takeaway, with its command set apart, and help comes last")
    func hint() throws {
        let error = try #require(throws: (any Error).self) { try RoostCLI.parseAsRoot(["migrate", "up", "--step", "2"]) }
        let alert = try #require(ArgumentAlert(report: RoostCLI.fullMessage(for: error)))
        #expect(alert.title == "roost migrate up applies every pending migration and takes no --step.")
        #expect(alert.takeaways == [
            .init(text: "To roll back the newest 2, run", command: "roost migrate down --step 2"),
            .init(text: "For help, run", command: "roost migrate up --help"),
        ])
    }

    @Test("A mistyped option keeps ArgumentParser's suggestion in its title")
    func suggestion() throws {
        let error = try #require(throws: (any Error).self) { try RoostCLI.parseAsRoot(["migrate", "down", "--stpe", "1"]) }
        let alert = try #require(ArgumentAlert(report: RoostCLI.fullMessage(for: error)))
        #expect(alert.title == "Unknown option '--stpe'. Did you mean '--step'?")
        #expect(alert.takeaways == [.init(text: "For help, run", command: "roost migrate down --help")])
    }

    @Test("A mistyped command is drawn the same way")
    func unknownCommand() throws {
        let error = try #require(throws: CommandSuggestions.UnknownCommand.self) {
            try CommandSuggestions.check(["migrations"], root: RoostCLI.self)
        }
        let alert = try #require(ArgumentAlert(report: error.report))
        #expect(alert.title == "Unknown command 'migrations'. Did you mean 'migrate'?")
        #expect(alert.takeaways == [.init(text: "For help, run", command: "roost --help")])
    }

    @Test("Help isn't an error report")
    func help() {
        #expect(ArgumentAlert(report: RoostCLI.helpMessage(for: Migrate.self)) == nil)
    }
}
