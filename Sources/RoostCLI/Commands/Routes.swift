import ArgumentParser
import Foundation
@preconcurrency import Noora

struct Routes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "routes",
        abstract: "List the app's routes in the order the app declares them, like mix phx.routes",
        discussion: """
            On a terminal, draws the routes in a table, with the controller action or live page that handles \
            each when the app's swift-roost names them (3.5.0 and later). The endpoints a live page adds \
            under _live/ are folded into the page.

              roost routes                 every route
              roost routes monitors        routes whose path or handler contains 'monitors'
              roost routes --method POST   only POST routes
              roost routes --all           live pages' _live/ endpoints too

            Through a pipe, or with --format text, prints the app's own table, METHOD  PATH on each line; \
            --format json prints its JSON Lines. The filter and --method apply to both.
            """
    )

    enum Format: String, CaseIterable, ExpressibleByArgument {
        case text, json
    }

    @Argument(help: "Show only the routes whose path or handler contains this text, ignoring case.")
    var filter: String?

    @Option(name: .long, help: "Show only the routes with this method, such as GET. Repeat it for several.",
            completion: .list(RouteSelection.verbOrder))
    var method: [String] = []

    @Flag(name: .long, help: "Show the endpoints live pages add under _live/ too.")
    var all = false

    @Option(name: .long, help: "Print the app's text table, or its JSON Lines, instead of drawing them.")
    var format: Format?

    @OptionGroup var options: BuildOptions

    func run() async throws {
        let context = try resolveProject()
        try requireFramework("2.4.0", for: "routes", in: context)
        // Only a terminal is drawn on; pipes, files, CI, and a chosen format get the app's own output.
        let drawn = format == nil && isatty(STDOUT_FILENO) != 0
        var listing = try await list(context, json: drawn || format == .json)
        if drawn, case .laterProtocol = RouteListing.parse(listing) {
            // A later protocol than this roost reads: its text table still draws.
            listing = try await list(context, json: false)
        }
        let filtered = filter != nil || !method.isEmpty
        let keep = { (route: ListedRoute) in !RouteSelection([route], matching: filter, methods: method, all: true).rows.isEmpty }
        guard drawn else {
            if format == .json, case .text = RouteListing.parse(listing) {
                let resolved = ProjectDiscovery.resolvedFrameworkVersion(root: context.root).map { " \($0)" } ?? ""
                RoostUI.noora.error(.alert(
                    "This app's swift-roost\(resolved) lists its routes as text only.",
                    takeaways: ["Run \(.command("swift package update swift-roost")) for a release that lists them as JSON, or use \(.command("--format text"))."]
                ))
                throw ExitCode.failure
            }
            let output = filtered ? RouteListing.filtered(listing, keeping: keep) : listing
            print(output, terminator: output.hasSuffix("\n") || output.isEmpty ? "" : "\n")
            return
        }
        switch RouteListing.parse(listing) {
        case .json(let routes):
            RouteTable.draw(RouteSelection(routes, matching: filter, methods: method, all: all), handlers: true,
                            filter: filter, methods: method, with: RoostUI.noora)
        case .text(let routes):
            RouteTable.draw(RouteSelection(routes, matching: filter, methods: method, all: all), handlers: false,
                            filter: filter, methods: method, with: RoostUI.noora)
        case .unrecognized, .laterProtocol:
            print(listing, terminator: "")
        }
    }

    /// What the app's `routes` command prints, as JSON Lines when `json` and its swift-roost
    /// supports them. An app on an earlier release ignores `--format` and prints its table.
    private func list(_ context: ProjectContext, json: Bool) async throws -> String {
        let arguments = ["routes"] + (json ? ["--format", "json"] : [])
        let (status, output) = try await AppLauncher.output(context, arguments: arguments, build: options.build)
        guard status == 0 else {
            FileHandle.standardOutput.write(output)
            throw ExitCode(status)
        }
        return String(decoding: output, as: UTF8.self)
    }
}
