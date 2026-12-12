import Foundation
@preconcurrency import Noora
import Testing
@testable import RoostCLI

@Suite("Route listing")
struct RouteListingTests {
    /// What `Vigie routes` prints on swift-roost 3.3: methods padded to the longest, two spaces, the path.
    static let text = """
        GET     /monitors
        GET     /monitors/_live/assets/:live_asset
        GET     /monitors/_live/:live_id/stream
        POST    /monitors/_live/:live_id/event
        GET     /monitors/:id
        DELETE  /monitors/:id
        GET     /
        GET     /_live/assets/:name
        GET     /health

        """

    static let json = """
        {"command":"routes","protocol":1,"type":"begin"}
        {"action":"home","controller":"PageController","handler":"controller","internal":false,"method":"GET","path":"/","type":"route"}
        {"handler":"live","internal":false,"method":"GET","page":"MonitorsLive","path":"/monitors","type":"route"}
        {"endpoint":"assets","handler":"live","internal":true,"method":"GET","page":"MonitorsLive","path":"/monitors/_live/assets/:live_asset","type":"route"}
        {"endpoint":"stream","handler":"live","internal":true,"method":"GET","page":"MonitorsLive","path":"/monitors/_live/:live_id/stream","type":"route"}
        {"endpoint":"event","handler":"live","internal":true,"method":"POST","page":"MonitorsLive","path":"/monitors/_live/:live_id/event","type":"route"}
        {"action":"show","controller":"MonitorController","handler":"controller","internal":false,"method":"GET","path":"/monitors/:id","type":"route"}
        {"future":"field","type":"later-type"}
        {"handler":"closure","internal":false,"method":"GET","path":"/health","type":"route"}
        {"command":"routes","count":7,"type":"summary"}
        """

    private func routes(_ parsed: RouteListing.Parsed) -> [ListedRoute] {
        switch parsed {
        case .json(let routes), .text(let routes): routes
        default: []
        }
    }

    @Test("JSON lines name each route's handler and skip types they don't know")
    func json() throws {
        guard case .json(let routes) = RouteListing.parse(Self.json) else { Issue.record("not JSON"); return }
        #expect(routes.map(\.path) == [
            "/", "/monitors", "/monitors/_live/assets/:live_asset", "/monitors/_live/:live_id/stream",
            "/monitors/_live/:live_id/event", "/monitors/:id", "/health",
        ])
        #expect(routes[0].handler == .controller("PageController", action: "home"))
        #expect(routes[1] == ListedRoute(method: "GET", path: "/monitors", handler: .live(page: "MonitorsLive")))
        #expect(routes[4] == ListedRoute(method: "POST", path: "/monitors/_live/:live_id/event", handler: .live(page: "MonitorsLive"),
                                         isInternal: true, endpoint: "event"))
        #expect(routes[6].handler == .closure)
    }

    @Test("The client every live page loads belongs to no page, and --all names it")
    func sharedClient() {
        let listing = """
            {"command":"routes","protocol":1,"type":"begin"}
            {"handler":"live","internal":false,"method":"GET","page":"MonitorsLive","path":"/monitors","type":"route"}
            {"endpoint":"stream","handler":"live","internal":true,"method":"GET","page":"MonitorsLive","path":"/monitors/_live/:live_id/stream","type":"route"}
            {"endpoint":"assets","handler":"live","internal":true,"method":"GET","path":"/_live/assets/:live_asset","type":"route"}
            {"command":"routes","count":3,"type":"summary"}
            """
        let routes = routes(RouteListing.parse(listing))
        #expect(routes[2] == ListedRoute(method: "GET", path: "/_live/assets/:live_asset", handler: .live(page: ""),
                                         isInternal: true, endpoint: "assets"))
        #expect(RouteSelection(routes).rows.map(\.route.path) == ["/monitors"])
        let cells = RouteTable.data(RouteSelection(routes, all: true), handlers: true).rows.map { $0.map { $0.plain() } }
        #expect(cells.last == ["GET", "/_live/assets/:live_asset", "ESW client"])
    }

    @Test("The text table of an earlier swift-roost parses, with live endpoints marked by their path")
    func text() {
        guard case .text(let routes) = RouteListing.parse(Self.text) else { Issue.record("not text"); return }
        #expect(routes.count == 9)
        #expect(routes.allSatisfy { $0.handler == nil })
        #expect(routes.filter(\.isInternal).map(\.path) == [
            "/monitors/_live/assets/:live_asset", "/monitors/_live/:live_id/stream", "/monitors/_live/:live_id/event",
            "/_live/assets/:name",
        ])
        #expect(routes[3].endpoint == "event")
        #expect(RouteListing.liveEndpoint("/_live/assets/:live_asset")! == ("/", "assets"))
        #expect(RouteListing.liveEndpoint("/_live/assets/:name")! == (nil, "assets"))
        #expect(RouteListing.liveEndpoint("/rooms/:room/_live/:live_id/stream")! == ("/rooms/:room", "stream"))
        #expect(RouteListing.liveEndpoint("/monitors/_live/:id") == nil)
    }

    @Test("Output that is neither is shown unchanged; a later protocol asks for text", arguments: [
        ("Error: No database configured.\n", RouteListing.Parsed.unrecognized),
        ("GET     /\nRoost running on http://127.0.0.1:8080\n", .unrecognized),
        (#"{"command":"routes","protocol":2,"type":"begin"}"# + "\n", .laterProtocol(2)),
        (#"{"command":"up","protocol":1,"type":"begin"}"# + "\n", .unrecognized),
        ("\n", .text([])),
    ])
    func unrecognized(output: String, expected: RouteListing.Parsed) {
        #expect(RouteListing.parse(output) == expected)
    }

    @Test("Live endpoints fold into their page unless --all, and count as hidden")
    func folding() {
        for listing in [Self.json, Self.text] {
            let routes = routes(RouteListing.parse(listing))
            let folded = RouteSelection(routes)
            #expect(folded.rows.allSatisfy { !$0.route.isInternal })
            #expect(folded.hidden == routes.filter(\.isInternal).count)
            #expect(folded.rows.filter(\.isLive).map(\.route.path) == ["/monitors"])
            let all = RouteSelection(routes, all: true)
            #expect(all.rows.count == routes.count && all.hidden == 0)
        }
    }

    @Test("A filter matches the path or the handler, ignoring case; --method matches any given")
    func filters() {
        let routes = routes(RouteListing.parse(Self.json))
        #expect(RouteSelection(routes, matching: "MONITORS").rows.map(\.route.path) == ["/monitors", "/monitors/:id"])
        #expect(RouteSelection(routes, matching: "pagecontroller").rows.map(\.route.path) == ["/"])
        #expect(RouteSelection(routes, matching: "controller#show").rows.map(\.route.path) == ["/monitors/:id"])
        #expect(RouteSelection(routes, matching: "nothing").rows.isEmpty)
        #expect(RouteSelection(routes, methods: ["post"], all: true).rows.map(\.route.path) == ["/monitors/_live/:live_id/event"])
        #expect(RouteSelection(routes, methods: ["post"]).hidden == 1)
        #expect(RouteSelection(routes, methods: ["GET", "DELETE"]).rows.count == 4)
    }

    @Test("The summary counts each method, the usual verbs first")
    func summary() {
        let routes = routes(RouteListing.parse(Self.text)) + [ListedRoute(method: "OPTIONS", path: "/x")]
        let selection = RouteSelection(routes)
        #expect(RouteTable.summary(selection).plain() == "6 routes: 4 GET, 1 DELETE, 1 OPTIONS")
        #expect(RouteTable.summary(RouteSelection([ListedRoute(method: "GET", path: "/")])).plain() == "1 route: 1 GET")
        #expect(RouteTable.takeaways(selection, filter: nil, methods: []).map { $0.plain() } == [
            "4 live page endpoints under _live/ left out: 'roost routes --all' lists them",
        ])
        #expect(RouteTable.takeaways(RouteSelection(routes, all: true), filter: "mon", methods: ["get"]).map { $0.plain() } == [
            "Only routes containing 'mon', GET: 'roost routes' lists every one",
        ])
    }

    @Test("Cells read as plain text, with the handler column only when JSON names handlers")
    func cells() {
        let json = RouteTable.data(RouteSelection(routes(RouteListing.parse(Self.json)), all: true), handlers: true)
        #expect(json.columns.map { $0.title.plain() } == ["Method", "Path", "Handler"])
        #expect(json.rows.map { $0.map { $0.plain() } } == [
            ["GET", "/", "PageController#home"],
            ["GET", "/monitors", "MonitorsLive live"],
            ["GET", "/monitors/_live/assets/:live_asset", "MonitorsLive assets"],
            ["GET", "/monitors/_live/:live_id/stream", "MonitorsLive stream"],
            ["POST", "/monitors/_live/:live_id/event", "MonitorsLive event"],
            ["GET", "/monitors/:id", "MonitorController#show"],
            ["GET", "/health", "closure"],
        ])
        let text = RouteTable.data(RouteSelection(routes(RouteListing.parse(Self.text))), handlers: false)
        #expect(text.columns.count == 2)
        #expect(text.rows.prefix(2).map { $0.map { $0.plain() } } == [["GET", "/monitors live"], ["GET", "/monitors/:id"]])
    }

    @Test("Parameters and wildcards stand out in a path")
    func pathSegments() {
        #expect(RouteTable.path("/monitors/:id/files/*rest").plain() == "/monitors/:id/files/*rest")
        let parts = RouteTable.parts(of: "/monitors/:id/files/*rest")
        #expect(parts.map(\.0) == ["/monitors/", ":id", "/files/", "*rest"])
        #expect(parts.map(\.isParameter) == [false, true, false, true])
        #expect(RouteTable.parts(of: "/").map(\.0) == ["/"])
        #expect(RouteTable.parts(of: "/:id/edit").map(\.0) == ["/", ":id", "/edit"])
    }

    @Test("Methods take the colours of their meaning")
    func methodTones() {
        #expect(["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].map(RouteTable.tone(ofMethod:))
                == [.success, .info, .warning, .warning, .danger, .muted])
    }

    @Test("Filtering the text table keeps the lines it keeps unchanged")
    func filteredText() {
        let filtered = RouteListing.filtered(Self.text) { $0.path.contains("monitors") && !$0.isInternal }
        #expect(filtered == "GET     /monitors\nGET     /monitors/:id\nDELETE  /monitors/:id\n")
        #expect(RouteListing.filtered(Self.text) { _ in true } == Self.text)
    }

    @Test("Filtering JSON keeps its begin line and counts the routes kept in its summary")
    func filteredJSON() {
        let filtered = RouteListing.filtered(Self.json) { $0.method == "POST" }.split(separator: "\n").map(String.init)
        #expect(filtered == [
            #"{"command":"routes","protocol":1,"type":"begin"}"#,
            #"{"endpoint":"event","handler":"live","internal":true,"method":"POST","page":"MonitorsLive","path":"/monitors/_live/:live_id/event","type":"route"}"#,
            #"{"future":"field","type":"later-type"}"#,
            #"{"command":"routes","count":1,"type":"summary"}"#,
        ])
    }
}

@Suite("Terminal output")
struct TerminalOutputTests {
    private let plain: Paint = { _, text in text }
    private let marked: Paint = { tone, text in "<\(tone)>\(text)</>" }

    @Test("Generators print their changes aligned, padded before the verb is coloured")
    func changes() {
        #expect(RoostUI.change("create", "Sources/Shop/App.swift", .success, paint: plain) == "  create  Sources/Shop/App.swift")
        #expect(RoostUI.change("update", "Sources/Shop/App.swift", .warning, paint: plain) == "  update  Sources/Shop/App.swift")
        #expect(RoostUI.change("create", "Package.swift", .success, paint: marked) == "  <success>create  </>Package.swift")
    }

    @Test("Off a terminal, painting leaves text without escape sequences")
    func plainOffTerminal() {
        let noora = Noora(theme: RoostUI.theme, terminal: Terminal(isInteractive: false, isColored: false))
        #expect(noora.format("\(.success("create")) \(.command("roost migrate"))") == "create 'roost migrate'")
    }

    @Test("The database command's lines read as steps; other lines pass unchanged")
    func databaseLines() {
        #expect(DatabaseOutput.format("Created database shop_dev.", paint: plain) == "✔︎ Created database shop_dev")
        #expect(DatabaseOutput.format("Dropped database shop_dev.", paint: marked) == "<success>✔︎</> Dropped database <brand>shop_dev</>")
        #expect(DatabaseOutput.format("Seeded shop_dev from Seeds/dev.sql.", paint: plain) == "✔︎ Seeded shop_dev from Seeds/dev.sql")
        #expect(DatabaseOutput.format("Database shop_dev already exists.", paint: marked) == "<muted>✔︎ Database shop_dev already exists</>")
        #expect(DatabaseOutput.format("Database shop_dev does not exist.", paint: plain) == "✔︎ Database shop_dev does not exist")
        #expect(DatabaseOutput.format("Applied 1700000000_create_users", paint: marked) == "Applied 1700000000_create_users")
    }

    @Test("roost new names the database step only for an app with a database")
    func newSteps() {
        #expect(New.nextSteps(appName: "Shop", database: true).map { $0.plain() } == [
            "'cd Shop'",
            "'roost db setup' starts a Postgres container and creates the app's database",
            "'roost server' builds and serves the app at http://127.0.0.1:8080, rebuilding when you save",
        ])
        #expect(New.nextSteps(appName: "Shop", database: false).count == 2)
        #expect(GeneratorSteps.migrate(table: "posts").map { $0.plain() } == [
            "Run 'roost migrate' to create the posts table, or 'roost db setup' if the database doesn't exist yet",
        ])
    }

    @Test("A rebuild names the app, its warnings and its time")
    func rebuildLine() {
        #expect(Build.completion(SwiftBuild.Outcome(succeeded: true, count: "1 warning"), appName: "Shop", seconds: 4.21)
                == "Rebuilt Shop with 1 warning [4.2s].")
        #expect(Build.failure(SwiftBuild.Outcome(succeeded: false, count: "2 errors")) == "Build failed: 2 errors.")
    }
}
