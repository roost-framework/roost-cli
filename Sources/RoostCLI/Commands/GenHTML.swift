import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenHTML: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "html",
        abstract: "Generate a model, migration, routes, and ESW templates"
    )

    @Argument(help: "Model name (e.g. Donut)")
    var name: String

    @Argument(help: "Fields in name:type format (e.g. name:string price:double)")
    var fields: [String] = []

    @Flag(name: .long, help: "Leave the controller's actions to @Resource's conventions instead of writing them out")
    var bare = false

    func run() async throws {
        // Parsed, not built with GenResource(): unparsed flags can't be read.
        try await GenResource.parse([name] + fields + (bare ? ["--bare"] : [])).run()
    }
}
