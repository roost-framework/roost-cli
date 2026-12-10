import Foundation
import Testing
@testable import RoostCLI

@Suite("Generator contracts")
struct GeneratorContractTests {
    @Test("App names cannot shadow framework modules", arguments: ["Roost", "RoostTest", "RoostCLI"])
    func frameworkModuleNames(name: String) async throws {
        let command = try New.parse([name, "--no-db", "--no-esw"])
        await #expect(throws: (any Error).self) {
            try await command.run()
        }
    }

    @Test("Existing files survive a conflicting batch without partial generation")
    func refuseOverwrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "handwritten".write(to: root.appendingPathComponent("existing.swift"), atomically: true, encoding: .utf8)
        #expect(throws: FileCreator.Conflict.self) {
            try FileCreator.create([("new.swift", "new"), ("existing.swift", "replacement")], in: root.path)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("new.swift").path))
        #expect(try String(contentsOf: root.appendingPathComponent("existing.swift"), encoding: .utf8) == "handwritten")
    }

    @Test("Auth migrations sort by dependency, including a second generation in the same second")
    func migrationOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("Sources/Migrations")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let users = ProjectEditor.nextMigration(in: root.path, description: "create_users")
        let tokens = ProjectEditor.nextMigration(in: root.path, description: "create_user_tokens", offset: 1)
        try "".write(to: directory.appendingPathComponent(tokens), atomically: true, encoding: .utf8)
        let todos = ProjectEditor.nextMigration(in: root.path, description: "create_todos")
        #expect(users < tokens && tokens < todos)
        let epoch = try #require(Int64(users.split(separator: "_")[0]))
        #expect(epoch < Int64(Date().timeIntervalSince1970) + 60)
    }

    @Test("Route registration preserves handwritten app code and supports nested directories")
    func registration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let context = ProjectContext(root: root.path, appName: "Probe")
        try FileCreator.create([
            ("Package.swift", ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true)),
            ("Sources/Probe/App.swift", ProjectTemplates.appSwift(appName: "Probe", includeDB: true) + "\n// handwritten\n"),
        ], in: root.path)
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, contents) = try ProjectEditor.registeredApp(in: context, routes: ["todosRoutes()"], plugs: ["fetchCurrentUser(),"], services: ["TodosLive.route,"])
        #expect(contents.contains("// handwritten"))
        #expect(contents.contains("todosRoutes()"))
        // Additions take the marker line's indentation.
        #expect(contents.contains("            fetchCurrentUser(),\n            // roost:plugs"))
        #expect(contents.contains("            TodosLive.route,\n            // roost:services"))
        #expect(ProjectDiscovery.findRoot(from: root.appendingPathComponent("Sources/Probe").path) == root.path)
    }

    @Test("A generated HTML controller writes out the seven actions @Resource would run")
    func resourceController() throws {
        let html = GeneratorTemplates.htmlController(name: "Todo", pluralName: "Todos", scopeKey: "user_id")
        #expect(html.contains("@Resource\nstruct TodoController {"))
        #expect(html.contains("static let plugs: [ActionPlug<Action>] = [.plug(requireAuth())]"))
        for action in ["index() async throws", "new() throws", "create() async throws", "show() async throws",
                       "edit() async throws", "update() async throws", "delete() async throws"] {
            #expect(html.contains("    func \(action) -> Connection {"), "\(action)")
        }
        #expect(html.components(separatedBy: "    func ").count == 8)
        #expect(html.contains("context.create(conn.permit(Context.permitted))"))
        #expect(!html.contains("currentUserID"))
        // Titles and flash messages read as @Resource writes them.
        let multiWord = GeneratorTemplates.htmlController(name: "BlogPost", pluralName: "BlogPosts")
        for text in [#"title: "Blog posts""#, #"title: "New Blog post""#, #""Blog post created""#,
                     "BlogPostsIndexView(blogPosts: context.list())"] {
            #expect(multiWord.contains(text), "\(text)")
        }
    }

    @Test("A bare controller leaves every action to @Resource")
    func bareController() {
        let bare = GeneratorTemplates.htmlController(name: "Category", pluralName: "Categories", bare: true)
        #expect(bare.contains("@Resource\nstruct CategoryController {}"))
    }

    @Test("A generated context is a ResourceContext with permitted fields, not an input type",
          arguments: ["user_id", nil] as [String?])
    func resourceContext(scope: String?) throws {
        let fields = try FieldParser.parse(["title:string", "done:bool"])
        let context = GeneratorTemplates.contextTemplate(name: "Todo", pluralName: "Todos", fields: fields, scopeKey: scope)
        #expect(context.contains("struct TodosContext: ResourceContext {"))
        #expect(context.contains(#"static let permitted = Permitted<Todo>(\.title, \.done)"#))
        #expect(context.contains("init(_ conn: Connection)"))
        #expect(context.contains(#".required(\.title)"#))
        #expect(!context.contains("Input"))
        if scope != nil {
            #expect(context.contains(#"todos = repo.scoped(\Todo.userId, to: userID)"#))
        } else {
            #expect(context.contains("let repo: any Repo"))
        }
    }

    @Test("Generated resources route to controllers and permit only their input fields")
    func controllers() throws {
        let json = GeneratorTemplates.jsonController(name: "Todo", pluralName: "Todos")
        #expect(json.contains("struct TodoAPIController: Controller"))
        #expect(json.contains("conn.permit(TodosContext.permitted)"))
        #expect(!json.contains("currentUserID"))
        #expect(GeneratorTemplates.htmlRegistration(name: "Todo", pluralName: "Todos") == #"resources("/todos", TodoController.self)"#)
        #expect(GeneratorTemplates.jsonRegistration(name: "Todo", pluralName: "Todos")
            == #"scope("/api") { resources("/todos", TodoAPIController.self) }"#)
        // Route tables name actions; handlers live in controllers.
        for routes in [AuthTemplates.authRoutes(), ProjectTemplates.appSwift(appName: "Probe", includeDB: true)] {
            #expect(!routes.contains("{ conn in"))
        }
    }

    @Test("A live resource's list is a routed live page, which checks its owner on every event")
    func live() throws {
        let fields = try FieldParser.parse(["title:string", "done:bool", "score:double"])
        let controller = GeneratorTemplates.htmlController(name: "Todo", pluralName: "Todos", scopeKey: "user_id", liveIndex: true)
        #expect(controller.contains("@Resource(except: [.index])\nstruct TodoController {"))
        #expect(!controller.contains("func index()"))
        #expect(!controller.contains("TodosIndexView"))
        #expect(GeneratorTemplates.htmlController(name: "Todo", pluralName: "Todos", liveIndex: true, bare: true)
            .contains("@Resource(except: [.index])\nstruct TodoController {}"))
        #expect(GeneratorTemplates.htmlController(name: "Todo", pluralName: "Todos").contains("@Resource\nstruct TodoController {"))
        // App.swift routes the page with live(...), so the app runs it and broadcasts reach it.
        #expect(LiveTemplates.registration(pluralName: "Todos", scopeKey: "user_id")
            == #"scope("/", through: [requireAuth()]) { live("/todos", TodosLive(), title: "Todos") }"#)
        #expect(LiveTemplates.registration(pluralName: "Todos", scopeKey: nil) == #"live("/todos", TodosLive(), title: "Todos")"#)
        #expect(!LiveTemplates.livePage(name: "Todo", pluralName: "Todos", scopeKey: "user_id").contains("LiveRoute"))
        let page = LiveTemplates.livePage(name: "Todo", pluralName: "Todos", scopeKey: "user_id")
        #expect(page.contains("guard context.todos.owner == state.userID else { throw LiveError.unauthorized }"))
        #expect(page.contains("FormValues(values).decode(TodosContext.permitted)"))
        #expect(page.contains("TodosContext.validate(changes)"))
        #expect(page.contains("context.delete(id)"))
        #expect(!LiveTemplates.livePage(name: "Todo", pluralName: "Todos", scopeKey: nil).contains("userID"))
        let template = LiveTemplates.liveTemplate(name: "Todo", pluralName: "Todos", fields: fields)
        #expect(template.contains(#"<.form action="/todos" method="post" id="new-todo" attributes={["esw-submit": "save", "esw-change": "validate"]}>"#))
        #expect(template.contains(#"<.input field={form["done"]} label="Done" type="checkbox" />"#))
        #expect(template.contains(#"<.input field={form["score"]} label="Score" type="number" attributes={["step": "any"]} />"#))
        #expect(template.contains(#"<tr :for={todo in todos} :key={todo.id} id={"todo-\(todo.id)"}>"#))
    }

    @Test("Generated auth resets a password by email with a hashed, expiring, single-use token")
    func passwordReset() {
        let routes = AuthTemplates.authRoutes()
        for route in [#"GET("/reset", ResetPasswordController.self, .new)"#, #"POST("/reset", ResetPasswordController.self, .create)"#,
                      #"GET("/reset/password", ResetPasswordController.self, .edit)"#, #"PUT("/reset/password", ResetPasswordController.self, .update)"#] {
            #expect(routes.contains(route), "\(route)")
        }
        let controller = AuthTemplates.resetPasswordController()
        // The same answer whether or not the account exists, and one answer for every rejected link.
        #expect(controller.components(separatedBy: #"redirect(to: "/auth/login")"#).count == 3)
        #expect(controller.contains(#"conn.putFlash(.info, "If that email exists, a reset link is on its way")"#))
        #expect(controller.components(separatedBy: "invalidLink(conn)").count == 3)
        #expect(controller.contains("UserNotifier(mailer: conn.mailer)"))
        // The token travels in the query string and the form body, which the request log filters, not the path.
        #expect(controller.contains(#"Roost.url("/auth/reset/password?token=")"#))
        // A failed delivery gets the same redirect, and its log line holds no link or token.
        #expect(controller.contains(#"logger.error("Password reset email not sent", metadata: ["error": "\(error)"])"#))
        #expect(controller.components(separatedBy: "logger.").count == 2 && !controller.contains("print("))
        let context = AuthTemplates.authHelper()
        #expect(context.contains("static let resetLifetime: TimeInterval = 60 * 60"))
        #expect(context.contains("record.token = Auth.sha256Hex(token)"))
        #expect(context.contains("sentTo: user.email"))
        #expect(context.contains("match.sentTo == user.email"))
        #expect(context.contains(#"DELETE FROM "user_tokens" WHERE "user_id" = $1"#))
        #expect(context.components(separatedBy: "Self.checkPassword(password, into: &errors)").count == 3)
        let notifier = AuthTemplates.userNotifier(appName: "Probe")
        #expect(notifier.contains(#"static let sender = "Probe <no-reply@example.com>""#))
        #expect(notifier.contains(#"\(url)"#))
        #expect(AuthTemplates.resetPasswordTemplate().contains(#"<.form action="/auth/reset/password" method="put">"#))
        #expect(AuthTemplates.resetRequestTemplate().contains(#"<.form action="/auth/reset" method="post">"#))
        let tests = AuthTemplates.resetPasswordTests(appName: "Probe")
        #expect(tests.contains("app.mailbox.sentEmails"))
        #expect(tests.contains("TestApp(Probe.self, repository: repo)"))
    }

    @Test("Generated apps require the framework release, not the CLI release")
    func frameworkVersion() {
        let manifest = ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true)
        #expect(manifest.contains(#"swift-roost", from: "\#(RoostCLI.frameworkVersion)")"#))
        #expect(!manifest.contains("RichTerminal"))
        #expect(manifest.contains(#"ESW.git", from: "1.9.0")"#))
    }

    @Test("Generated apps support the macOS release swift-roost requires")
    func macOSPlatform() {
        let manifest = ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true)
        #expect(manifest.contains(".macOS(.v15)"))
    }

    @Test("roost migrate passes every argument to the app, including help",
          arguments: [["down", "--step", "2"], ["down", "--all"], ["status"], ["--help"], []])
    func migratePassthrough(arguments: [String]) throws {
        let command = try #require(try RoostCLI.parseAsRoot(["migrate"] + arguments) as? Migrate)
        #expect(command.arguments == arguments)
    }

    @Test("Reject identifiers that produce invalid Swift or reserved generated fields")
    func identifiers() throws {
        #expect(throws: FieldParserError.self) { try FieldParser.validateTypeName("../Bad") }
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["id:uuid"]) }
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["title:string", "title:text"]) }
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["class:string"]) }
    }
}
