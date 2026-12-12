import Foundation
@preconcurrency import Noora

/// A route as `App routes` lists it.
struct ListedRoute: Equatable {
    enum Handler: Equatable {
        case controller(String, action: String)
        /// A live page, or one of its endpoints. `page` is empty for the ESW client that
        /// every live page loads from `/_live/assets/`, which belongs to no page.
        case live(page: String)
        case closure
    }

    var method: String
    var path: String
    /// What handles the route. `nil` when the app lists only methods and paths.
    var handler: Handler?
    /// A live page's client, stream, or event endpoint, which only the page's JavaScript requests.
    var isInternal = false
    /// `assets`, `stream`, or `event`, for an internal endpoint.
    var endpoint: String?
}

/// Reads what an app's `routes` command prints: JSON Lines from swift-roost 3.5.0
/// and later (protocol 1, defined in swift-roost's `RouteListing.swift`), or the text table
/// that every release prints, `METHOD  PATH` per line.
enum RouteListing {
    static let protocolVersion = 1

    enum Parsed: Equatable {
        /// JSON Lines, with each route's handler.
        case json([ListedRoute])
        /// The text table, without handlers.
        case text([ListedRoute])
        /// Neither, such as an error the app printed: show it unchanged.
        case unrecognized
        /// JSON Lines of a later protocol, which this roost doesn't read: ask for text.
        case laterProtocol(Int)
    }

    /// One JSON line. Readers skip fields and types they don't know.
    private struct Line: Decodable {
        var type: String
        var `protocol`: Int?
        var command: String?
        var method: String?
        var path: String?
        var handler: String?
        var controller: String?
        var action: String?
        var page: String?
        var `internal`: Bool?
        var endpoint: String?
    }

    static func parse(_ output: String) -> Parsed {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard let first = lines.first(where: { !$0.allSatisfy(\.isWhitespace) }) else { return .text([]) }
        if first.hasPrefix("{") {
            guard let begin = decode(first), begin.type == "begin", begin.command == "routes", let version = begin.protocol else {
                return .unrecognized
            }
            guard version == protocolVersion else { return .laterProtocol(version) }
            var routes: [ListedRoute] = []
            for line in lines.drop(while: { $0 != first }).dropFirst() where !line.allSatisfy(\.isWhitespace) {
                guard let decoded = decode(line) else { return .unrecognized }
                if decoded.type == "route", let route = route(decoded) { routes.append(route) }
            }
            return .json(routes)
        }
        var routes: [ListedRoute] = []
        for line in lines where !line.allSatisfy(\.isWhitespace) {
            guard let match = line.wholeMatch(of: #/([A-Z]+) +(/\S*)/#) else { return .unrecognized }
            routes.append(ListedRoute(method: String(match.output.1), path: String(match.output.2)))
        }
        return .text(markingLiveEndpoints(routes))
    }

    /// `output`, the text table or JSON Lines, with only the routes `keep` accepts. The lines
    /// kept are unchanged, but for the JSON summary's count.
    static func filtered(_ output: String, keeping keep: (ListedRoute) -> Bool) -> String {
        var kept: [String] = []
        var count = 0
        for line in output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("{"), let decoded = decode(line) {
                switch decoded.type {
                case "route":
                    guard let route = route(decoded), keep(route) else { continue }
                    count += 1
                case "summary":
                    kept.append(#"{"command":"routes","count":\#(count),"type":"summary"}"#)
                    continue
                default: break
                }
            } else if let match = line.wholeMatch(of: #/([A-Z]+) +(/\S*)/#) {
                let route = markingLiveEndpoints([ListedRoute(method: String(match.output.1), path: String(match.output.2))])[0]
                guard keep(route) else { continue }
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    private static func decode(_ line: String) -> Line? {
        try? JSONDecoder().decode(Line.self, from: Data(line.utf8))
    }

    private static func route(_ line: Line) -> ListedRoute? {
        guard let method = line.method, let path = line.path else { return nil }
        let handler: ListedRoute.Handler =
            switch line.handler {
            case "controller": .controller(line.controller ?? "?", action: line.action ?? "?")
            case "live": .live(page: line.page ?? "")
            default: .closure
            }
        return ListedRoute(method: method, path: path, handler: handler, isInternal: line.internal ?? false, endpoint: line.endpoint)
    }

    /// Marks the endpoints that swift-roost's `live(_:_:title:)` and `LiveRoute` add under
    /// `<path>/_live/`, which the text table doesn't mark.
    static func markingLiveEndpoints(_ routes: [ListedRoute]) -> [ListedRoute] {
        routes.map { route in
            var marked = route
            if let endpoint = liveEndpoint(route.path) {
                marked.isInternal = true
                marked.endpoint = endpoint.name
            }
            return marked
        }
    }

    /// The endpoint of `<page>/_live/assets/:live_asset`, `<page>/_live/:live_id/stream` or
    /// `<page>/_live/:live_id/event`, and the path of the page `live(_:_:title:)` serves there.
    /// A `LiveRoute` built by hand names its parameters `name` and `id`, and serves no page.
    static func liveEndpoint(_ path: String) -> (page: String?, name: String)? {
        guard let match = path.wholeMatch(of: #/(.*)/_live/(?:assets/:([^/]+)|:([^/]+)/(stream|event))/#) else { return nil }
        let page = match.output.1.isEmpty ? "/" : String(match.output.1)
        let parameter = match.output.2 ?? match.output.3
        return (["live_asset", "live_id"].contains(parameter) ? page : nil, match.output.4.map(String.init) ?? "assets")
    }
}

/// The routes `roost routes` shows, after its filters.
struct RouteSelection: Equatable {
    struct Row: Equatable {
        var route: ListedRoute
        /// The page is live: its internal endpoints are folded into it.
        var isLive = false
    }

    var rows: [Row]
    /// Live endpoints left out, which `--all` shows.
    var hidden: Int

    /// `routes` filtered by `text`, which a route's path or handler contains (ignoring case),
    /// and by `methods`; with live pages' internal endpoints folded into their page unless `all`.
    init(_ routes: [ListedRoute], matching text: String? = nil, methods: [String] = [], all: Bool = false) {
        let methods = Set(methods.map { $0.uppercased() })
        let pages = Set(routes.filter(\.isInternal).compactMap { RouteListing.liveEndpoint($0.path)?.page ?? nil })
        let selected = routes.filter { route in
            (methods.isEmpty || methods.contains(route.method))
                && text.map { text in
                    text.isEmpty || route.path.localizedCaseInsensitiveContains(text)
                        || RouteSelection.label(route.handler).localizedCaseInsensitiveContains(text)
                } ?? true
        }
        rows = selected.filter { all || !$0.isInternal }.map { route in
            Row(route: route, isLive: !route.isInternal && Self.isLivePage(route, pages: pages))
        }
        hidden = all ? 0 : selected.filter(\.isInternal).count
    }

    /// A page `live(_:_:title:)` serves, as JSON names it, or a GET route that has live endpoints under it.
    private static func isLivePage(_ route: ListedRoute, pages: Set<String>) -> Bool {
        if case .live? = route.handler { return true }
        return route.handler == nil && route.method == "GET" && pages.contains(route.path)
    }

    /// `MonitorController#show`, `MonitorsLive`, or `closure`.
    static func label(_ handler: ListedRoute.Handler?) -> String {
        switch handler {
        case .controller(let controller, let action)?: "\(controller)#\(action)"
        case .live(let page)?: page
        case .closure?: "closure"
        case nil: ""
        }
    }

    /// The verbs in the order a summary names them: the usual five first, then any other.
    static let verbOrder = ["GET", "POST", "PUT", "PATCH", "DELETE"]

    /// How many routes each method has, in ``verbOrder``.
    var counts: [(method: String, count: Int)] {
        let methods = rows.map(\.route.method)
        let others = methods.filter { !Self.verbOrder.contains($0) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return (Self.verbOrder + others).compactMap { method in
            let count = methods.filter { $0 == method }.count
            return count == 0 ? nil : (method, count)
        }
    }
}

/// Draws the routes `roost routes` selected, as `roost migrate status` draws migrations.
enum RouteTable {
    static func tone(ofMethod method: String) -> Tone {
        switch method {
        case "GET", "HEAD": .success
        case "POST": .info
        case "PUT", "PATCH": .warning
        case "DELETE": .danger
        default: .muted
        }
    }

    static func component(_ tone: Tone, _ text: String) -> TerminalText.Component {
        switch tone {
        case .danger: .danger(text)
        case .warning: .accent(text)
        case .success: .success(text)
        case .info: .info(text)
        case .muted: .muted(text)
        case .brand: .primary(text)
        }
    }

    /// The path, with its `:parameter` and `*wildcard` segments set apart.
    static func path(_ path: String) -> TerminalText {
        var text = TerminalText.StringInterpolation(literalCapacity: path.count, interpolationCount: 0)
        for (part, isParameter) in parts(of: path) {
            if isParameter { text.appendInterpolation(TerminalText.Component.secondary(part)) } else { text.appendLiteral(part) }
        }
        return TerminalText(stringInterpolation: text)
    }

    /// `/monitors/:id/edit` as `/monitors/`, `:id` (a parameter), and `/edit`.
    static func parts(of path: String) -> [(String, isParameter: Bool)] {
        var parts: [(String, isParameter: Bool)] = []
        var literal = ""
        for (index, segment) in path.split(separator: "/", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { literal += "/" }
            if segment.hasPrefix(":") || segment.hasPrefix("*") {
                if !literal.isEmpty { parts.append((literal, false)) }
                parts.append((String(segment), true))
                literal = ""
            } else {
                literal += segment
            }
        }
        if !literal.isEmpty { parts.append((literal, false)) }
        return parts
    }

    static func handler(_ row: RouteSelection.Row) -> TerminalText {
        switch row.route.handler {
        case .controller(let controller, let action)?:
            return "\(controller)\(.muted("#"))\(action)"
        case .live(let page)?:
            guard row.route.isInternal else { return "\(page) \(.accent("live"))" }
            return page.isEmpty ? "\(.muted("ESW client"))" : "\(.muted("\(page) \(row.route.endpoint ?? "endpoint")"))"
        case .closure?:
            return "\(.muted("closure"))"
        case nil:
            return ""
        }
    }

    /// The table's cells. A handler column only when the app named the handlers.
    static func data(_ selection: RouteSelection, handlers: Bool) -> TableData {
        var columns = [TableColumn(title: "\(.primary("Method"))"), TableColumn(title: "\(.primary("Path"))")]
        if handlers { columns.append(TableColumn(title: "\(.primary("Handler"))")) }
        let rows: [TableRow] = selection.rows.map { row in
            let method = row.route.method
            var cells: [TerminalText] = ["\(component(tone(ofMethod: method), method))"]
            if handlers {
                cells.append(row.route.isInternal ? "\(.muted(row.route.path))" : path(row.route.path))
                cells.append(handler(row))
            } else {
                // Without a handler column, the live badge follows the path.
                let path = row.route.isInternal ? "\(.muted(row.route.path))" : path(row.route.path)
                cells.append(row.isLive ? "\(path) \(.accent("live"))" : path)
            }
            return cells
        }
        return TableData(columns: columns, rows: rows)
    }

    /// `24 routes: 17 GET, 4 POST, 1 PATCH, 1 PUT, 1 DELETE`, with each method in its colour.
    static func summary(_ selection: RouteSelection) -> TerminalText {
        var text = TerminalText.StringInterpolation(literalCapacity: 64, interpolationCount: 0)
        let count = selection.rows.count
        text.appendLiteral(count == 1 ? "1 route" : "\(count) routes")
        for (index, entry) in selection.counts.enumerated() {
            text.appendLiteral(index == 0 ? ": " : ", ")
            text.appendInterpolation(component(tone(ofMethod: entry.method), "\(entry.count) \(entry.method)"))
        }
        return TerminalText(stringInterpolation: text)
    }

    /// What the summary adds: the live endpoints left out, and the filter.
    static func takeaways(_ selection: RouteSelection, filter: String?, methods: [String]) -> [TerminalText] {
        var takeaways: [TerminalText] = []
        if selection.hidden > 0 {
            let endpoints = selection.hidden == 1 ? "1 live page endpoint" : "\(selection.hidden) live page endpoints"
            takeaways.append("\(endpoints) under _live/ left out: \(.command("roost routes --all")) lists them")
        }
        if filter != nil || !methods.isEmpty {
            let parts = (filter.map { ["containing '\($0)'"] } ?? []) + (methods.isEmpty ? [] : [methods.map { $0.uppercased() }.joined(separator: " or ")])
            takeaways.append("Only routes \(parts.joined(separator: ", ")): \(.command("roost routes")) lists every one")
        }
        return takeaways
    }

    static func draw(_ selection: RouteSelection, handlers: Bool, filter: String?, methods: [String], with noora: Noora) {
        guard !selection.rows.isEmpty else {
            if filter != nil || !methods.isEmpty {
                noora.info(.alert("No route matches.", takeaways: takeaways(selection, filter: filter, methods: methods)))
            } else {
                noora.info(.alert("This app has no routes.", takeaways: ["Add one to the routes of App.swift, or run \(.command("roost gen resource Post title:string"))"]))
            }
            return
        }
        noora.table(data(selection, handlers: handlers))
        noora.info(.alert(summary(selection), takeaways: takeaways(selection, filter: filter, methods: methods)))
    }
}
