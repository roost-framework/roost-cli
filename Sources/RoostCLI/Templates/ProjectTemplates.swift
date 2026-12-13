import Foundation

enum ProjectTemplates {
    static func appTests(appName: String) -> String {
        """
        import Testing
        import RoostTest
        @testable import \(appName)

        @Test("The app responds through its real middleware")
        func welcome() async throws {
            let app = try await TestApp(\(appName).self, database: .some(nil))
            let response = try await app.get("/")
            #expect(response.status.code == 200)
            #expect(try await app.unroutedLinks(in: response).isEmpty)
            #expect(response.text.contains("Welcome to \(appName)"))
        }
        """
    }

    // MARK: - Package.swift

    static func packageSwift(appName: String, includeDB: Bool, includeESW: Bool) -> String {
        var deps = """
                frameworkDependency,
        """

        var targetDeps = """
                    .product(name: "Roost", package: "swift-roost"),
        """

        let testDeps = """
                    .product(name: "RoostTest", package: "swift-roost"),
        """

        // ESW plugin requires a direct dependency — SPM does not allow
        // referencing build-tool plugins from transitive dependencies.
        var plugins: [String] = []
        if includeESW {
            targetDeps += """

                    .product(name: "ESW", package: "esw"),
            """
            deps += """

                    eswDependency,
            """
            plugins.append(#".plugin(name: "ESWBuildPlugin", package: "esw"),"#)
        }
        // Lists the files in Sources/<App>/Migrations/ as `MigrationRegistry.discovered`.
        if includeDB {
            plugins.append(#".plugin(name: "RoostMigrations", package: "swift-roost"),"#)
        }

        let pluginsBlock = plugins.isEmpty ? "" : ",\n            plugins: [\n"
            + plugins.map { "                \($0)\n" }.joined() + "            ]"

        return """
        // swift-tools-version: 6.3

        import PackageDescription
        import Foundation

        // Set this only when developing the framework repositories together.
        let ecosystem = ProcessInfo.processInfo.environment["ROOST_ECOSYSTEM_PATH"]
        let frameworkPath = ProcessInfo.processInfo.environment["ROOST_FRAMEWORK_PATH"]
            ?? ecosystem.map { root in
                let checkout = "\\(root)/swift-roost"
                return FileManager.default.fileExists(atPath: "\\(checkout)/Package.swift") ? checkout : "\\(root)/Roost"
            }
        let frameworkDependency: Package.Dependency = frameworkPath.map {
            .package(name: "swift-roost", path: $0)
        } ?? .package(url: "https://github.com/roost-framework/swift-roost", from: "\(RoostCLI.frameworkVersion)")
        let eswPath = ProcessInfo.processInfo.environment["ROOST_ESW_PATH"]
            ?? ecosystem.map { "\\($0)/esw" }
        let eswDependency: Package.Dependency = eswPath.map {
            .package(name: "esw", path: $0)
        } ?? .package(url: "https://github.com/roost-framework/ESW.git", from: "1.16.0")

        let package = Package(
            name: "\(appName)",
            platforms: [
                .macOS(.v15),
            ],
            dependencies: [
        \(deps)
            ],
            targets: [
                .executableTarget(
                    name: "\(appName)",
                    dependencies: [
        \(targetDeps)
                    ]\(pluginsBlock)
                ),
                .testTarget(
                    name: "\(appName)Tests",
                    dependencies: [
                        "\(appName)",
        \(testDeps)
                    ]
                ),
            ]
        )
        """
    }

    // MARK: - App.swift

    /// App.swift's migrations in a new app: `.discovered`, which swift-roost's RoostMigrations plugin
    /// fills with every file in `Sources/<App>/Migrations/` and the SQL bundled from `Migrations/SQL`.
    /// A generator only writes the migration's file.
    static func discoveredMigrations(indent: String) -> String {
        "\(indent)/// Every migration in Migrations/, which the RoostMigrations plugin lists.\n"
            + "\(indent)var migrations: MigrationRegistry? { .discovered }"
    }

    /// A migration registry that lists the Swift migrations in `Sources/<App>/Migrations/` by hand,
    /// and to which the generators add theirs at the `// roost:migrations` marker, as `roost new`
    /// wrote it before ``discoveredMigrations(indent:)``. `sqlDirectory` adds the SQL files bundled
    /// from `Migrations/<sqlDirectory>`, as `roost migrate convert` does.
    ///
    /// Each line starts with `indent`, and nests by `unit`.
    static func migrationRegistry(indent: String, unit: String = "    ", sqlDirectory: String? = nil) -> String {
        let sql = sqlDirectory.map { ["SQLMigrations(bundle: .module, directory: \"\($0)\")"] } ?? []
        let lines = ["var migrations: MigrationRegistry? {", "\(unit)MigrationRegistry {"]
            + (sql + ["// roost:migrations"]).map { unit + unit + $0 }
            + ["\(unit)}", "}"]
        return lines.map { indent + $0 }.joined(separator: "\n")
    }

    static func appSwift(appName: String, includeDB: Bool, includeESW: Bool = true) -> String {
        let dbName = appName
            .replacing(#/([a-z])([A-Z])/#) { "\($0.output.1)_\($0.output.2)" }
            .lowercased()

        let dbLine = includeDB
            ? """

                let database: Database? = Database.postgres(database: "\(dbName)")

            \(discoveredMigrations(indent: "    "))

            """
            : ""
        let layout = includeESW ? """

            var layout: HTMLLayout? {
                { conn, title, content in LayoutView(conn: conn, title: title, content: content).render() }
            }

        """ : ""

        return """
        import Roost

        @main
        struct \(appName): RoostApp {\(dbLine)
            let sessionStore: (any SessionStore)? = CookieSessionStore()

            var services: [any Service] {
                [
                    // roost:services
                ]
            }
        \(layout)

            var plugs: [Plug] {
                [requestId(), roost_requestLogger(), roost_staticFiles()] + \(includeESW ? "browserPlugs()" : "[bodyParser()]") + [
                    // roost:plugs
                ]
            }

            @RouteBuilder var routes: [Route] {
                // roost:routes
                GET("/", PageController.self, .home)
            }
        }
        """
    }

    // MARK: - PageController.swift

    static func pageController(appName: String) -> String {
        """
        import Roost

        struct PageController: Controller {
            enum Action: String, ControllerAction {
                case home
            }

            static func action(_ action: Action) -> Plug {
                switch action {
                case .home: home
                }
            }

            static func home(_ conn: Connection) async throws -> Connection {
                try conn.json(value: ["message": "Welcome to \(appName)"])
            }
        }
        """
    }

    // MARK: - CSS Mode

    enum CSSMode {
        case none
        case pico
        case tailwind
    }

    // MARK: - layout.esw

    static let layoutView = """
    import Roost

    @ESWTemplate("layout.esw")
    struct LayoutView {
        let conn: Connection
        let title: String
        let content: String
    }
    """

    static func layoutESW(appName: String, cssMode: CSSMode = .none) -> String {
        let picoLink = """
                <link rel="stylesheet" href="/css/pico.min.css">

        """
        let appCSSLink = """
                <link rel="stylesheet" href="/css/app.css">

        """

        let cssLinks: String
        switch cssMode {
        case .none:
            cssLinks = ""
        case .pico:
            cssLinks = picoLink + appCSSLink
        case .tailwind:
            cssLinks = appCSSLink
        }

        let themeAttr = cssMode == .pico ? #" data-theme="light""# : ""

        return """
        <!DOCTYPE html>
        <html lang="en"\(themeAttr)>
        <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title><%= title %> — \(appName)</title>
            \(cssLinks.isEmpty ? "" : cssLinks.trimmingCharacters(in: .newlines))
        </head>
        <body>
            \(cssMode == .pico ? #"<main class="container">"# : "<main>")
                <% if let message = conn.flash.info { %>
                <Core.flash message={message} />
                <% } %>
                <% if let message = conn.flash.error { %>
                <Core.flash message={message} error={true} />
                <% } %>
                <%== content %>
            </main>
        </body>
        </html>
        """
    }

    // MARK: - Pico CSS

    static let picoAppCSS = """
    dialog > article > header {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 1rem;
    }

    dialog button[command="close"] {
        margin: 0;
        padding: .5rem .75rem;
        border-color: currentColor;
        background: transparent;
        color: var(--pico-secondary);
    }

    dialog > article > form:last-child,
    dialog > article > form > button:last-child {
        margin-bottom: 0;
    }

    """

    // MARK: - Tailwind input CSS

    /// Tailwind v4 scans the project, including .esw and .hesw templates, for class names.
    static let tailwindInputCSS = """
    @import "tailwindcss";
    """

    // MARK: - .gitignore

    static let gitignore = """
    .DS_Store
    .env
    .env.local
    .build/
    .swiftpm/
    Package.resolved
    *.xcodeproj
    xcuserdata/
    DerivedData/
    """

    // MARK: - .swift-format

    static let swiftFormat = """
    {
      "version": 1,
      "lineLength": 120,
      "indentation": {
        "spaces": 4
      },
      "respectsExistingLineBreaks": true,
      "lineBreakBeforeControlFlowKeywords": false,
      "lineBreakBeforeEachArgument": true,
      "lineBreakBeforeEachGenericRequirement": false,
      "prioritizeKeepingFunctionOutputTogether": true,
      "indentConditionalCompilationBlocks": true,
      "indentSwitchCaseLabels": false,
      "fileScopedDeclarationPrivacy": {
        "accessLevel": "private"
      },
      "multiElementCollectionTrailingCommas": true
    }
    """
}
