import Foundation

/// `roost gen live`: a resource whose index is a live page, like `mix phx.gen.live`.
/// The HTML controller still serves show, new, and edit, and the live forms post
/// to it when JavaScript is unavailable.
enum LiveTemplates {
    /// The `LivePage` for the index: the list, a create form validated as you type, and delete.
    static func livePage(name: String, pluralName: String, scopeKey: String?, modelChangesets: Bool = true) -> String {
        let plural = toLowerFirst(pluralName)
        let context = "\(pluralName)Context"
        let scoped = scopeKey != nil
        let mount = scoped ? """
            let records = try \(context)(conn)
                    return try await State(userID: records.\(plural).owner, \(plural): records.list())
            """ : """
            try await State(\(plural): \(context)(conn).list())
            """
        let ownerCheck = scoped ? """

                    // The page belongs to the user who opened it.
                    guard context.\(plural).owner == state.userID else { throw LiveError.unauthorized }
            """ : ""
        return """
        import Roost

        /// The live \(plural) index, which App.swift routes with `live("/\(plural)", \(pluralName)Live())`.
        /// `\(context)` broadcasts each write to the page's topic, so every open page
        /// of the list updates, whether the write comes from a page, a controller or a job.
        struct \(pluralName)Live: LivePage {
            typealias Info = \(context).Change

            struct State: Sendable {\(scoped ? "\n        let userID: UUID" : "")
                var \(plural): [\(name)]
                var form = FormValues([:])
            }

            func mount(_ conn: Connection, context: LiveContext) async throws -> State {
                \(mount)
            }

            func topics(_ conn: Connection, context: LiveContext) throws -> [String] {
                [\(scoped ? "try " : "")\(context)(conn).topic]
            }

            /// Another page, a controller or a job changed the list.
            func handleInfo(_ info: Info, state: State, conn: Connection) async throws -> State {
                var next = state
                next.\(plural) = try await \(context)(conn).list()
                return next
            }

            func handleEvent(_ event: LiveEvent, state: State, conn: Connection) async throws -> State {
                let context = \(scoped ? "try " : "")\(context)(conn)\(ownerCheck)
                var next = state
                switch event.name {
                case "validate", "save":
                    let values = event.values.compactMapValues(\\.first)
                    do {
                        let changes = try FormValues(values).decode(\(context).permitted)
                        if event.name == "save" {
                            _ = try await context.create(changes)
                            next.\(plural) = try await context.list()
                            next.form = FormValues([:])
                        } else {
                            \(GeneratorTemplates.preview(context: context, modelChangesets: modelChangesets))
                            next.form = FormValues(values)
                        }
                    } catch let errors as ValidationErrors {
                        var visible = ValidationErrors()
                        for (field, messages) in errors.fieldErrors where event.name == "save" || event.isUsed(field) {
                            for message in messages { visible.add(field: field, message) }
                        }
                        for message in errors.modelErrors { visible.add(message) }
                        next.form = FormValues(values, errors: visible)
                    }
                case "delete":
                    guard let id = event.value("id").flatMap(UUID.init(uuidString:)) else { throw LiveError.invalidEvent }
                    try await context.delete(id)
                    next.\(plural) = try await context.list()
                default:
                    throw LiveError.invalidEvent
                }
                return next
            }

            func render(_ state: State) -> ESWLiveRender {
                \(pluralName)LiveView(\(plural): state.\(plural), form: state.form).render()
            }
        }
        """
    }

    /// The route that serves the page. Inside a scope, `requireAuth()` runs on the page and
    /// on its stream and events.
    static func registration(pluralName: String, scopeKey: String?) -> String {
        let route = "live(\"/\(toLowerFirst(pluralName))\", \(pluralName)Live(), title: \"\(humanize(pluralName))\")"
        return scopeKey == nil ? route : "scope(\"/\", through: [requireAuth()]) { \(route) }"
    }

    static func linkTests(appName: String, pluralName: String, scoped: Bool, authSupport: Bool) -> String {
        let path = "/" + toLowerFirst(pluralName)
        let test: String
        if scoped && authSupport {
            test = """
                try await withTestDatabase { repo in
                    let app = try await TestApp(\(appName).self, repository: repo)
                    let email = "links-\\(UUID())@example.test".lowercased()
                    let user = try await insertUser(email: email, password: "a-password", in: repo)
                    let browser = try await signedIn(app, email: user.email, password: "a-password")
                    let page = try await browser.get("\(path)")
                    #expect(page.status == .ok)
                    #expect(try await app.unroutedLinks(in: page).isEmpty)
                    await app.shutdown()
                }
            """
        } else {
            test = """
                let app = try await TestApp(\(appName).self)
                let page = try await app.browser().get("\(path)")
                #expect(page.status == \(scoped ? ".seeOther" : ".ok"))
                #expect(try await app.unroutedLinks(in: page).isEmpty)
                await app.shutdown()
            """
        }
        return """
        import Foundation
        import Testing
        import RoostTest
        @testable import \(appName)

        @Test("The \(pluralName) page links to registered routes")
        func \(toLowerFirst(pluralName))LiveLinks() async throws {
        \(test)
        }
        """
    }

    static func liveView(name: String, pluralName: String) -> String {
        """
        import Roost

        @ESWTemplate("index.live.hesw")
        struct \(pluralName)LiveView {
            let \(toLowerFirst(pluralName)): [\(name)]
            let form: FormValues
        }
        """
    }

    static func liveTemplate(name: String, pluralName: String, fields: [ParsedField]) -> String {
        let singular = toLowerFirst(name)
        let plural = toLowerFirst(pluralName)
        let inputs = fields.map { "    " + GeneratorTemplates.formInput(for: $0) }.joined(separator: "\n")
        let title = fields.first?.displayValue(of: singular) ?? "\(singular).id"
        let headers = fields.prefix(3).map { "<th>\($0.swiftName)</th>" }.joined(separator: "\n            ")
        let cells = fields.prefix(3).map { "<td>{\($0.displayValue(of: singular))}</td>" }.joined(separator: "\n            ")
        return """
        <h1>\(pluralName) <Core.badge>{\(plural).count}</Core.badge></h1>

        <.form action="/\(plural)" method="post" id="new-\(singular)" attributes={["esw-submit": "save", "esw-change": "validate", "esw-debounce": "300"]}>
        \(inputs)
            <Core.button type="submit">Create \(name)</Core.button>
        </.form>

        <p :if={\(plural).isEmpty}>No \(plural) yet.</p>

        <Core.table :if={!\(plural).isEmpty}>
            <thead>
                <tr>
                    \(headers)
                    <th>Actions</th>
                </tr>
            </thead>
            <tbody>
                <tr :for={\(singular) in \(plural)} :key={\(singular).id} id={"\(singular)-\\(\(singular).id)"}>
                    \(cells)
                    <td>
                        <a href={"/\(plural)/\\(\(singular).id)"}>View</a>
                        <a href={"/\(plural)/\\(\(singular).id)/edit"}>Edit</a>
                        <Core.confirmation id={"confirm-delete-\(singular)-\\(\(singular).id)"} label="Delete" title="Delete \(name)?">
                            <p>{\(title)}</p>
                            <.form action={"/\(plural)/\\(\(singular).id)"} method="delete" id={"delete-\(singular)-\\(\(singular).id)"} attributes={["esw-submit": "delete"]}>
                                <input type="hidden" name="id" value={\(singular).id}>
                                <Core.button type="submit">Delete</Core.button>
                            </.form>
                        </Core.confirmation>
                    </td>
                </tr>
            </tbody>
        </Core.table>
        """
    }
}
