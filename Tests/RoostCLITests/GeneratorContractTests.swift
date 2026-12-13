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

    /// A generated app in a temporary directory. Its registry lists migrations by hand at
    /// `// roost:migrations`, as roost-cli 3.10 wrote it, or is `.discovered` when `discovered`,
    /// as a new app's is. One created before registries (`registry: false`) keeps SQL in
    /// Sources/Migrations.
    private func probeApp(registry: Bool, discovered: Bool = false) throws -> ProjectContext {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        var app = ProjectTemplates.appSwift(appName: "Probe", includeDB: true)
        if !discovered {
            app = app.replacing(
                ProjectTemplates.discoveredMigrations(indent: "    "), with: ProjectTemplates.migrationRegistry(indent: "    "))
        }
        if !registry {
            app = app.replacing(#/\n    var migrations: MigrationRegistry\? \{[^}]*\}\n    \}\n/#, with: "")
            try FileCreator.create(at: "Sources/Migrations/.gitkeep", in: root, content: "")
        }
        try FileCreator.create([
            ("Package.swift", ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true)),
            ("Sources/Probe/App.swift", app),
            ("Sources/Probe/Views/layout.esw", ""),
        ], in: root)
        return ProjectContext(root: root, appName: "Probe")
    }

    @Test("Auth migrations sort by dependency, including a second generation in the same second",
          arguments: [true, false])
    func migrationOrder(registry: Bool) throws {
        let context = try probeApp(registry: registry)
        defer { try? FileManager.default.removeItem(atPath: context.root) }
        let users = ProjectEditor.nextMigration(in: context, description: "create_users", registry: registry)
        let tokens = ProjectEditor.nextMigration(in: context, description: "create_user_tokens", registry: registry, offset: 1)
        try FileCreator.create(at: tokens.path, in: context.root, content: "")
        let todos = ProjectEditor.nextMigration(in: context, description: "create_todos", registry: registry)
        #expect(users.id < tokens.id && tokens.id < todos.id)
        #expect(users.path == (registry ? "Sources/Probe/Migrations/\(users.id).swift" : "Sources/Migrations/\(users.id).sql"))
        let epoch = try #require(Int64(users.id.split(separator: "_")[0]))
        #expect(epoch < Int64(Date().timeIntervalSince1970) + 60)
    }

    @Test("A registry's new migrations sort after the SQL history it bundles")
    func migrationAfterBundledSQL() throws {
        let context = try probeApp(registry: true)
        defer { try? FileManager.default.removeItem(atPath: context.root) }
        try FileCreator.create(at: "Sources/Probe/Migrations/SQL/4000000000_create_posts.sql", in: context.root, content: "")
        #expect(ProjectEditor.nextMigration(in: context, description: "add_slug", registry: true).id == "4000000001_add_slug")
    }

    @Test("A new app lists its migrations with the RoostMigrations plugin, and an app without a registry is told apart")
    func registryDetection() throws {
        let app = ProjectTemplates.appSwift(appName: "Probe", includeDB: true)
        #expect(app.contains("\n    var migrations: MigrationRegistry? { .discovered }\n"))
        #expect(ProjectDiscovery.discoversMigrations(in: app))
        #expect(!ProjectDiscovery.discoversMigrations(in: ProjectTemplates.migrationRegistry(indent: "    ")))
        #expect(ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true).contains("""
                        plugins: [
                            .plugin(name: "ESWBuildPlugin", package: "esw"),
                            .plugin(name: "RoostMigrations", package: "swift-roost"),
                        ]
            """))
        #expect(ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: false).contains("""
                        plugins: [
                            .plugin(name: "RoostMigrations", package: "swift-roost"),
                        ]
            """))
        #expect(!ProjectTemplates.packageSwift(appName: "Probe", includeDB: false, includeESW: true).contains("RoostMigrations"))
        #expect(!ProjectTemplates.appSwift(appName: "Probe", includeDB: false).contains("migrations"))
        for (registry, discovered) in [(true, true), (true, false), (false, false)] {
            let context = try probeApp(registry: registry, discovered: discovered)
            defer { try? FileManager.default.removeItem(atPath: context.root) }
            #expect(ProjectDiscovery.hasMigrationRegistry(root: context.root, appName: "Probe") == registry)
            #expect(ProjectDiscovery.hasMigrations(root: context.root, appName: "Probe"))
        }
        let bare = try probeApp(registry: true)
        defer { try? FileManager.default.removeItem(atPath: bare.root) }
        try ProjectTemplates.appSwift(appName: "Probe", includeDB: false)
            .write(toFile: bare.root + "/Sources/Probe/App.swift", atomically: true, encoding: .utf8)
        #expect(!ProjectDiscovery.hasMigrations(root: bare.root, appName: "Probe"))
    }

    @Test("With a .discovered registry, generators write the migration's file and leave the registry to the plugin")
    func discoveredRegistry() throws {
        let context = try probeApp(registry: true, discovered: true)
        defer { try? FileManager.default.removeItem(atPath: context.root) }
        let path = (context.root as NSString).appendingPathComponent("Sources/Probe/App.swift")
        let before = try String(contentsOfFile: path, encoding: .utf8)
        let resource = try GenResource.parse(["Post", "title:string", "--scope", "user_id"]).plan(in: context)
        #expect(resource.files.contains { $0.0.hasPrefix("Sources/Probe/Migrations/") && $0.0.hasSuffix("_create_posts.swift") })
        let app = try ProjectEditor.registeredApp(in: context, routes: resource.registrations, migrations: resource.migrations)
        #expect(app.additions.map(\.kind) == ["routes"])
        #expect(!app.content.contains("CreatePosts()"))
        // A migration alone changes nothing, so App.swift isn't written.
        let migration = try ProjectEditor.registeredApp(in: context, routes: [], migrations: ["AddSlugToPosts()"])
        #expect(migration.additions.isEmpty && migration.content == before)
        try FileCreator.update(migration, in: context.root)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == before)
    }

    @Test("A resource's Swift migration declares the table its SQL migration creates")
    func swiftResourceMigration() throws {
        let fields = try FieldParser.parse([
            "title:string", "body:text?", "views:int", "price:double", "done:bool", "tags:string[]",
            "scores:double[]?", "payload:json", "blob:data?", "due:date", "token:uuid", "post:reference:cascade",
            "editor:reference?",
        ])
        let migration = GeneratorTemplates.swiftMigration(
            name: "CreateComments", id: "1796932158_create_comments", tableName: "comments", fields: fields, scopeKey: "user_id")
        #expect(migration == #"""
            import Roost

            struct CreateComments: Migration {
                static let id = "1796932158_create_comments"

                var change: MigrationPlan {
                    CreateTable("comments") { table in
                        table.column("id", .uuid).primaryKey().default(.sql("gen_random_uuid()"))
                        table.column("user_id", .uuid).notNull().references("users")
                        table.column("title", .text).notNull()
                        table.column("body", .text)
                        table.column("views", .bigint).notNull().default(0)
                        table.column("price", .named("numeric")).notNull().default(0)
                        table.column("done", .boolean).notNull().default(true)
                        table.column("tags", .array(.text)).notNull()
                        table.column("scores", .array(.named("numeric")))
                        table.column("payload", .jsonb).notNull()
                        table.column("blob", .bytea)
                        table.column("due", .timestamptz).notNull()
                        table.column("token", .uuid).notNull()
                        table.column("post_id", .uuid).notNull().references("posts", onDelete: .cascade)
                        table.column("editor_id", .uuid).references("editors")
                        table.column("created_at", .timestamptz).notNull().default(.sql("NOW()"))
                        table.column("updated_at", .timestamptz).notNull().default(.sql("NOW()"))
                    }
                    CreateIndex("comments_user_id_index", on: "comments", columns: ["user_id"])
                    CreateIndex("comments_post_id_index", on: "comments", columns: ["post_id"])
                    CreateIndex("comments_editor_id_index", on: "comments", columns: ["editor_id"])
                }
            }

            """#)
        // The SQL migration it stands for.
        let sql = GeneratorTemplates.migration(tableName: "comments", fields: fields, scopeKey: "user_id")
        for line in [#""price" NUMERIC NOT NULL DEFAULT 0"#, #""scores" NUMERIC[],"#,
                     #""post_id" UUID NOT NULL REFERENCES "posts"("id") ON DELETE CASCADE"#] {
            #expect(sql.contains(line), "\(line)")
        }
        let empty = GeneratorTemplates.emptySwiftMigration(name: "AddSlugToPosts", id: "1796932158_add_slug_to_posts")
        #expect(empty.contains("struct AddSlugToPosts: Migration {\n    static let id = \"1796932158_add_slug_to_posts\""))
        #expect(empty.contains("var change: MigrationPlan {\n        get {"))
    }

    @Test("Generated auth's Swift migrations keep the constraints and indexes of its SQL")
    func swiftAuthMigrations() {
        let users = AuthTemplates.createUsersSwiftMigration(id: "1796932158_create_users")
        #expect(users.contains(#"table.unique("users_email_key", columns: ["email"])"#))
        #expect(users.contains("struct CreateUsers: Migration {"))
        let tokens = AuthTemplates.createUserTokensSwiftMigration(id: "1796932159_create_user_tokens")
        #expect(tokens.contains(#"table.column("user_id", .uuid).notNull().references("users", onDelete: .cascade)"#))
        #expect(tokens.contains(#"CreateIndex("user_tokens_token_context_index", on: "user_tokens", columns: ["token", "context"]).unique()"#))
        #expect(tokens.contains(#"table.column("sent_to", .text)\#n"#))
    }

    @Test("Generators write Swift migrations and register them in an app with a registry, SQL otherwise",
          arguments: [true, false])
    func generatorsFollowTheApp(registry: Bool) throws {
        let context = try probeApp(registry: registry)
        defer { try? FileManager.default.removeItem(atPath: context.root) }
        let resource = try GenResource.parse(["Post", "title:string", "--scope", "user_id"]).plan(in: context)
        let schema = try GenSchema.parse(["Tag", "name:string"]).plan(name: "Tag", in: context)
        for (files, migrations, type) in [(resource.files, resource.migrations, "CreatePosts"), (schema.files, schema.migrations, "CreateTags")] {
            let migration = try #require(files.first { $0.0.contains("/Migrations/") })
            if registry {
                #expect(migration.0.hasPrefix("Sources/Probe/Migrations/") && migration.0.hasSuffix(".swift"))
                #expect(migration.1.contains("struct \(type): Migration {"))
                #expect(migrations == ["\(type)()"])
            } else {
                #expect(migration.0.hasPrefix("Sources/Migrations/") && migration.0.hasSuffix(".sql"))
                #expect(migration.1.hasPrefix("-- migrate:up"))
                #expect(migrations.isEmpty)
            }
        }
        if registry {
            let app = try ProjectEditor.registeredApp(in: context, routes: [], migrations: ["CreatePosts()"]).content
            #expect(app.contains("            CreatePosts()\n            // roost:migrations"))
            // Each file is named after the ID and spells the type, which the RoostMigrations plugin requires.
            for (files, type) in [(resource.files, "CreatePosts"), (schema.files, "CreateTags")] {
                let migration = try #require(files.first { $0.0.contains("/Migrations/") })
                let id = ((migration.0 as NSString).lastPathComponent as NSString).deletingPathExtension
                #expect(migration.1.contains("static let id = \"\(id)\""))
                #expect(id.drop { $0 != "_" }.dropFirst().filter { $0 != "_" } == type.lowercased())
            }
        } else {
            #expect(throws: ProjectEditor.MissingMarker.self) {
                try ProjectEditor.registeredApp(in: context, routes: [], migrations: ["CreatePosts()"])
            }
        }
    }

    @Test("Browser generators supply components once, leaving application edits and API-only projects alone")
    func applicationComponents() throws {
        let context = try probeApp(registry: true)
        defer { try? FileManager.default.removeItem(atPath: context.root) }
        let path = "Sources/Probe/Views/Components/CoreComponents.swift"
        let args = ["Post", "title:string"]
        for flag in ["--json", "--model-only"] {
            let plan = try GenResource.parse(args + [flag]).plan(in: context)
            #expect(!plan.files.contains { $0.0 == path })
        }
        for name in ["Core", "CoreComponents"] {
            #expect(throws: (any Error).self) {
                try GenResource.parse([name, "title:string"]).plan(in: context)
            }
        }
        // An older app without the components can still add a JSON-only Core model.
        _ = try GenResource.parse(["Core", "title:string", "--json"]).plan(in: context)
        let resource = try GenResource.parse(args)
        let plan = try resource.plan(in: context)
        #expect(plan.files.contains { $0.0 == path && $0.1.contains("enum Core") })
        try FileCreator.create(at: path, in: context.root, content: "// customized")
        let next = try resource.plan(in: context)
        #expect(!next.files.contains { $0.0 == path })
        #expect(throws: (any Error).self) {
            try GenSchema.parse(["Core", "title:string"]).plan(name: "Core", in: context)
        }
    }

    @Test("HTML and live templates share controls and confirm before submitting the delete form")
    func sharedControls() throws {
        let fields = try FieldParser.parse(["title:string", "approved:bool?", "body:text", "score:double"])
        let form = GeneratorTemplates.formTemplate(name: "Task", fields: fields)
        let live = LiveTemplates.liveTemplate(name: "Task", pluralName: "Tasks", fields: fields)
        for field in fields {
            let control = GeneratorTemplates.formInput(for: field)
            #expect(form.contains(control) && live.contains(control))
        }
        #expect(form.contains(#"<Core.optionalBoolean field={form["approved"]}"#))
        for page in [GeneratorTemplates.showTemplate(name: "Task", fields: fields), live] {
            let start = try #require(page.range(of: #"<Core.confirmation id={"confirm-delete-task-\(task.id)"}"#))
            let end = try #require(page.range(of: "</Core.confirmation>"))
            let confirmation = page[start.upperBound..<end.lowerBound]
            #expect(confirmation.contains(#"method="delete""#))
            #expect(confirmation.contains(#"<Core.button type="submit">Delete</Core.button>"#))
        }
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
        let contents = try ProjectEditor.registeredApp(in: context, routes: ["todosRoutes()"], plugs: ["fetchCurrentUser(),"], services: ["TodosLive.route,"]).content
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
        #expect(context.contains(#".validateRequired(\.title)"#))
        let writer = scope == nil ? "repo" : "todos"
        #expect(context.contains("\(writer).save(Self.changeset(changes))"))
        #expect(context.contains("\(writer).save(Self.changeset(changes, for: record))"))
        #expect(!context.contains("Self.validate("))
        #expect(!context.contains("Input"))
        if scope != nil {
            #expect(context.contains(#"todos = repo.scoped(\Todo.userId, to: userID)"#))
        } else {
            #expect(context.contains("let repo: any Repo"))
        }
    }

    @Test("Before the first resolve the generated manifest determines the changeset API")
    func unresolvedChangesets() throws {
        let context = try probeApp(registry: true)
        defer { try? FileManager.default.removeItem(atPath: context.root) }
        #expect(ProjectDiscovery.usesModelChangesets(root: context.root, environment: [:]))
        let manifest = URL(fileURLWithPath: context.root).appendingPathComponent("Package.swift")
        let contents = try String(contentsOf: manifest, encoding: .utf8)
        try contents.replacingOccurrences(of: RoostCLI.frameworkVersion, with: "3.6.0")
            .write(to: manifest, atomically: true, encoding: .utf8)
        #expect(!ProjectDiscovery.usesModelChangesets(root: context.root, environment: [:]))
    }

    @Test("Old apps keep their existing API while the ecosystem checkout uses model changesets")
    func compatibleChangesets() throws {
        let context = try probeApp(registry: true)
        defer { try? FileManager.default.removeItem(atPath: context.root) }
        let pin = URL(fileURLWithPath: context.root).appendingPathComponent("Package.resolved")
        try #"{"pins":[{"identity":"swift-roost","state":{"version":"3.6.0"}}]}"#
            .write(to: pin, atomically: true, encoding: .utf8)
        #expect(!ProjectDiscovery.usesModelChangesets(root: context.root, environment: [:]))
        #expect(ProjectDiscovery.usesModelChangesets(root: context.root, environment: ["ROOST_ECOSYSTEM_PATH": "/local"]))
        let fields = try FieldParser.parse(["title:string", "done:bool"])
        let legacy = GeneratorTemplates.contextTemplate(name: "Todo", pluralName: "Todos", fields: fields,
                                                        scopeKey: "user_id", modelChangesets: false)
        #expect(legacy.contains(#".required(\.title)"#))
        #expect(legacy.contains("todos.update(id, Self.validate(changes))"))
        #expect(!legacy.contains("ModelChangeset"))
        let auth = AuthTemplates.authHelper(modelChangesets: false)
        #expect(auth.contains("transaction.insert(user)"))
        #expect(!auth.contains("ModelChangeset"))
        try #"{"pins":[{"identity":"swift-roost","state":{"version":"4.0.0"}}]}"#
            .write(to: pin, atomically: true, encoding: .utf8)
        #expect(ProjectDiscovery.usesModelChangesets(root: context.root, environment: [:]))
        let page = LiveTemplates.livePage(name: "Todo", pluralName: "Todos", scopeKey: "user_id", modelChangesets: false)
        #expect(page.contains("TodosContext.validate(changes)"))
        let tests = GeneratorTemplates.inputTests(appName: "Probe", name: "Todo", pluralName: "Todos",
                                                   fields: fields, modelChangesets: false)
        #expect(tests.contains("TodosContext.validate(changes)"))
    }

    @Test("The model rules name only required scalar text fields")
    func requiredChangesetFields() throws {
        let fields = try FieldParser.parse(["title:string", "body:text", "tags:string[]", "memo:text?", "done:bool"])
        let context = GeneratorTemplates.contextTemplate(name: "Todo", pluralName: "Todos", fields: fields)
        #expect(context.contains(#".validateRequired(\.title, \.body)"#))
        let optional = GeneratorTemplates.contextTemplate(name: "Todo", pluralName: "Todos", fields: Array(fields.dropFirst(2)))
        #expect(!optional.contains("validateRequired"))
        let tests = GeneratorTemplates.inputTests(appName: "Probe", name: "Todo", pluralName: "Todos", fields: fields)
        #expect(tests.contains("TodosContext.changeset(changes).requireValid()"))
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
        // Writes broadcast to the page's topic, and the page reloads its list.
        let livePage = LiveTemplates.livePage(name: "Todo", pluralName: "Todos", scopeKey: "user_id")
        #expect(livePage.contains("typealias Info = TodosContext.Change"))
        #expect(livePage.contains("[try TodosContext(conn).topic]"))
        #expect(livePage.contains("next.todos = try await TodosContext(conn).list()"))
        let scopedContext = GeneratorTemplates.contextTemplate(
            name: "Todo", pluralName: "Todos", fields: fields, scopeKey: "user_id", broadcasts: true)
        #expect(scopedContext.contains(#"var topic: String { "todos:\(todos.owner)" }"#))
        #expect(scopedContext.contains("self.init(repo: conn.repo(), userID: userID, pubSub: conn.pubSub)"))
        #expect(scopedContext.components(separatedBy: "await pubSub.broadcast(Change.changed, to: topic)").count == 4)
        let context = GeneratorTemplates.contextTemplate(name: "Todo", pluralName: "Todos", fields: fields, broadcasts: true)
        #expect(context.contains(#"var topic: String { "todos" }"#))
        #expect(context.contains("init(_ conn: Connection) { self.init(repo: conn.repo(), pubSub: conn.pubSub) }"))
        // A resource that isn't live has no PubSub.
        #expect(!GeneratorTemplates.contextTemplate(name: "Todo", pluralName: "Todos", fields: fields).contains("pubSub"))
        let page = LiveTemplates.livePage(name: "Todo", pluralName: "Todos", scopeKey: "user_id")
        #expect(page.contains("guard context.todos.owner == state.userID else { throw LiveError.unauthorized }"))
        #expect(page.contains("FormValues(values).decode(TodosContext.permitted)"))
        #expect(page.contains("TodosContext.changeset(changes).requireValid()"))
        #expect(page.contains("context.delete(id)"))
        #expect(page.contains(#"event.name == "save" || event.isUsed(field)"#))
        #expect(LiveTemplates.linkTests(appName: "Shop", pluralName: "Todos", scoped: true, authSupport: true)
            .contains("app.unroutedLinks(in: page)"))
        #expect(!LiveTemplates.livePage(name: "Todo", pluralName: "Todos", scopeKey: nil).contains("userID"))
        let template = LiveTemplates.liveTemplate(name: "Todo", pluralName: "Todos", fields: fields)
        #expect(template.contains(#"<.form action="/todos" method="post" id="new-todo" attributes={["esw-submit": "save", "esw-change": "validate", "esw-debounce": "300"]}>"#))
        #expect(template.contains(#"<.input field={form["done"]} label="Done" type="checkbox" />"#))
        #expect(template.contains(#"<.input field={form["score"]} label="Score" type="number" attributes={["step": "any"]} />"#))
        #expect(template.contains(#"<tr :for={todo in todos} :key={todo.id} id={"todo-\(todo.id)"}>"#))
    }

    @Test("Templates output each field type as a value ESW renders: dates formatted, data as base64, arrays joined")
    func renderedFields() throws {
        let expected = [
            "title:string": "event.title",
            "body:text?": "event.body",
            "count:int": "event.count",
            "price:double": "event.price",
            "open:bool": "event.open",
            "token:uuid": "event.token",
            "venue:reference": "event.venueId",
            "meta:json": "event.meta",
            "startsAt:date": "event.startsAt.formatted(date: .abbreviated, time: .shortened)",
            "endsAt:date?": "event.endsAt?.formatted(date: .abbreviated, time: .shortened)",
            "poster:data": "event.poster.base64EncodedString()",
            "thumbnail:data?": "event.thumbnail?.base64EncodedString()",
            "tags:string[]": #"event.tags.joined(separator: ", ")"#,
            "aliases:string[]?": #"event.aliases?.joined(separator: ", ")"#,
            "seats:int[]": #"event.seats.map(String.init(describing:)).joined(separator: ", ")"#,
            "sessions:date[]": #"event.sessions.map { $0.formatted(date: .abbreviated, time: .shortened) }.joined(separator: ", ")"#,
            "files:data[]": #"event.files.map { $0.base64EncodedString() }.joined(separator: ", ")"#,
        ]
        for (argument, value) in expected {
            let field = try #require(try FieldParser.parse([argument]).first)
            #expect(field.displayValue(of: "event") == value, "\(argument)")
        }

        let fields = try FieldParser.parse(["startsAt:date", "poster:data?", "tags:string[]", "title:string"])
        let show = GeneratorTemplates.showTemplate(name: "Event", fields: fields)
        #expect(show.contains("<h1><%= event.startsAt.formatted(date: .abbreviated, time: .shortened) %></h1>"))
        #expect(show.contains("<p><small>Created: <%= event.createdAt.formatted(date: .abbreviated, time: .shortened) %></small></p>"))
        #expect(show.contains("<p><strong>poster:</strong> <%= event.poster?.base64EncodedString() %></p>"))
        #expect(show.contains(#"<p><strong>tags:</strong> <%= event.tags.joined(separator: ", ") %></p>"#))
        #expect(show.contains("<p><strong>title:</strong> <%= event.title %></p>"))
        #expect(GeneratorTemplates.showTemplate(name: "Event", fields: []).contains("<h1><%= event.id %></h1>"))
        let list = GeneratorTemplates.listTemplate(name: "Event", fields: fields)
        #expect(list.contains("<td><%= event.startsAt.formatted(date: .abbreviated, time: .shortened) %></td>"))
        #expect(list.contains(#"<td><%= event.tags.joined(separator: ", ") %></td>"#))
        let live = LiveTemplates.liveTemplate(name: "Event", pluralName: "Events", fields: fields)
        #expect(live.contains("<td>{event.startsAt.formatted(date: .abbreviated, time: .shortened)}</td>"))
        #expect(live.contains("<td>{event.poster?.base64EncodedString()}</td>"))
        // No template outputs a date, data or an array as it is.
        for template in [show, list, live] {
            for property in ["createdAt", "startsAt", "poster", "tags"] {
                #expect(!template.contains("event.\(property) %>") && !template.contains("event.\(property)}"), "\(property)")
            }
        }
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
        #expect(context.contains("transaction.save(user)"))
        #expect(context.contains("repo.save(Self.changingEmail"))
        #expect(context.contains("ValidationErrors(writeError: error)"))
        #expect(context.contains("static let resetLifetime: TimeInterval = 60 * 60"))
        #expect(context.contains("record.token = Auth.sha256Hex(token)"))
        #expect(context.contains("sentTo: user.email"))
        #expect(context.contains("match.sentTo == user.email"))
        #expect(context.contains(#"DELETE FROM "user_tokens" WHERE "user_id" = $1"#))
        #expect(context.components(separatedBy: "Self.checkPassword(password, into: &errors)").count == 4)
        let notifier = AuthTemplates.userNotifier(appName: "Probe")
        #expect(notifier.contains(#"static let sender = "Probe <no-reply@example.com>""#))
        #expect(notifier.contains(#"\(url)"#))
        #expect(AuthTemplates.resetPasswordTemplate().contains(#"<.form action="/auth/reset/password" method="put">"#))
        #expect(AuthTemplates.resetRequestTemplate().contains(#"<.form action="/auth/reset" method="post">"#))
        let tests = AuthTemplates.resetPasswordTests(appName: "Probe")
        #expect(tests.contains("app.mailbox.sentEmails"))
        #expect(tests.contains("TestApp(Probe.self, repository: repo)"))
        #expect(AuthTemplates.authTestSupport(appName: "Probe").contains("Probe().database"))
    }

    @Test("Generated auth confirms an email, and changes it or the password from a settings page")
    func confirmationAndSettings() {
        let routes = AuthTemplates.authRoutes()
        for route in [#"GET("/confirm", ConfirmationController.self, .edit)"#, #"POST("/confirm", ConfirmationController.self, .update)"#,
                      #"POST("/confirm/new", ConfirmationController.self, .create)"#, #"GET("/settings", SettingsController.self, .edit)"#,
                      #"PUT("/settings/email", SettingsController.self, .updateEmail)"#,
                      #"PUT("/settings/password", SettingsController.self, .updatePassword)"#,
                      #"GET("/settings/confirm-email", SettingsController.self, .confirmEmail)"#] {
            #expect(routes.contains(route), "\(route)")
        }
        #expect(AuthTemplates.userModel().contains("@Column var confirmedAt: Date?"))
        #expect(AuthTemplates.createUsersSwiftMigration(id: "1_create_users").contains(#"table.column("confirmed_at", .timestamptz)"#))
        #expect(AuthTemplates.registrationController().contains("await ConfirmationController.deliverInstructions(to: user, conn: conn)"))
        let confirmation = AuthTemplates.confirmationController()
        // The same answer for every address, and a page whose button confirms, so following the link confirms nothing.
        #expect(confirmation.contains(#"conn.putFlash(.info, "If that email needs confirming, a link is on its way")"#))
        #expect(AuthTemplates.confirmTemplate().contains(#"<.form action="/auth/confirm" method="post">"#))
        #expect(confirmation.contains(#"logger.error("Confirmation email not sent", metadata: ["error": "\(error)"])"#))
        let settings = AuthTemplates.settingsController()
        #expect(settings.contains("static let plugs: [ActionPlug<Action>] = [.plug(requireAuth())]"))
        #expect(settings.contains("conn.loginUser(user, token: token)"))
        let context = AuthTemplates.authHelper()
        // A change link is tied to the address it starts from, and a new password ends every session.
        #expect(context.contains(#"context: "change:\(user.email)", sentTo: email"#))
        #expect(context.contains("static let confirmLifetime: TimeInterval = 7 * 24 * 60 * 60"))
        #expect(context.components(separatedBy: #"DELETE FROM "user_tokens" WHERE "user_id" = $1"#).count == 5)
        #expect(AuthTemplates.settingsTests(appName: "Probe").contains("TestApp(Probe.self, repository: repo)"))
        #expect(AuthTemplates.confirmationTests(appName: "Probe").contains("app.mailbox.sentEmails"))
    }

    @Test("New and edit pages share one form component, which the edit view fills from the record's permitted fields")
    func sharedForm() throws {
        let fields = try FieldParser.parse(["title:string", "notes:text?", "done:bool"])
        let form = GeneratorTemplates.formTemplate(name: "BlogPost", fields: fields)
        #expect(form.hasPrefix("<.form action={action} method={method}>"))
        #expect(form.contains(#"<.textarea field={form["notes"]} label="Notes" />"#))
        #expect(form.contains(#"<.input field={form["done"]} label="Done" type="checkbox" />"#))
        #expect(form.contains("<%= submit %>"))
        let new = GeneratorTemplates.newTemplate(name: "BlogPost")
        #expect(new.contains(#"<.blog-post-form values={values} errors={errors} action="/blogPosts" method="post" submit="Create BlogPost" />"#))
        let edit = GeneratorTemplates.editTemplate(name: "BlogPost")
        #expect(edit.contains(#"<.blog-post-form values={values} errors={errors} action={"/blogPosts/\(blogPost.id)"} method="put" submit="Update BlogPost" />"#))
        #expect(!new.contains("<label>") && !edit.contains("<label>"))

        let views = Dictionary(uniqueKeysWithValues: GeneratorTemplates.htmlViews(name: "BlogPost", fields: fields))
        let component = try #require(views["BlogPostForm.swift"])
        #expect(component.contains(#"@ESWTemplate("form.esw")"#))
        #expect(component.contains("struct BlogPostForm: ESWComponent {"))
        #expect(component.contains("static func render(values: [String: String], errors: ValidationErrors, action: String, method: String, submit: String) -> String {"))
        let editView = try #require(views["BlogPostEditView.swift"])
        #expect(editView.contains("self.values = values ?? FormValues(blogPost, BlogPostsContext.permitted).values"))
        #expect(!editView.contains("String(describing:"))

        // ESW capitalizes each segment's first letter and keeps the rest.
        #expect(GeneratorTemplates.componentTag("TodoForm") == "todo-form")
        #expect(GeneratorTemplates.componentTag("URLLinkForm") == "uRLLink-form")
        #expect(GeneratorTemplates.componentTag("Item2BoxForm") == "item2-box-form")
    }

    @Test("An App.swift that can't be saved fails the generator with the lines to add by hand")
    func unsavedApp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let context = ProjectContext(root: root.path, appName: "Probe")
        let listed = ProjectTemplates.appSwift(appName: "Probe", includeDB: true).replacing(
            ProjectTemplates.discoveredMigrations(indent: "    "), with: ProjectTemplates.migrationRegistry(indent: "    "))
        try FileCreator.create([
            ("Package.swift", ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true)),
            ("Sources/Probe/App.swift", listed),
        ], in: root.path)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try ProjectEditor.registeredApp(
            in: context, routes: [#"resources("/posts", PostController.self)"#], migrations: ["CreatePosts()"])
        #expect(app.additions.map(\.kind) == ["routes", "migrations"])
        // A folder where App.swift was: the write fails as it does without permission.
        let blocked = ProjectEditor.AppEdit(path: root.appendingPathComponent("Sources/Probe").path, content: app.content, additions: app.additions)
        let error = try #require(throws: FileCreator.UnsavedApp.self) { try FileCreator.update(blocked, in: root.path) }
        #expect(error.path == "Sources/Probe")
        #expect(error.description.contains("App.swift doesn't list them yet. Add these lines to it:"))
        #expect(error.description.contains(#"  resources("/posts", PostController.self)    (before // roost:routes)"#))
        #expect(error.description.contains("  CreatePosts()    (before // roost:migrations)"))
    }

    @Test("Generated apps require the framework release, not the CLI release")
    func frameworkVersion() {
        let manifest = ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true)
        #expect(manifest.contains(#"swift-roost", from: "\#(RoostCLI.frameworkVersion)")"#))
        #expect(!manifest.contains("RichTerminal"))
        #expect(manifest.contains(#"ESW.git", from: "1.16.0")"#))
    }

    @Test("Generated apps support the macOS release swift-roost requires")
    func macOSPlatform() {
        let manifest = ProjectTemplates.packageSwift(appName: "Probe", includeDB: true, includeESW: true)
        #expect(manifest.contains(".macOS(.v15)"))
    }

    @Test("Reject identifiers that produce invalid Swift or reserved generated fields")
    func identifiers() throws {
        #expect(throws: FieldParserError.self) { try FieldParser.validateTypeName("../Bad") }
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["id:uuid"]) }
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["title:string", "title:text"]) }
        #expect(throws: FieldParserError.self) { try FieldParser.parse(["class:string"]) }
    }
}
