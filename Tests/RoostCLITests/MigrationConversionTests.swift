import Foundation
import Testing
@testable import RoostCLI

@Suite("roost migrate convert")
struct MigrationConversionTests {
    static let sql = [
        "1796836196_create_users.sql": "-- migrate:up\nCREATE TABLE users (id UUID PRIMARY KEY);\n\n-- migrate:down\nDROP TABLE users;\n",
        "1796836197_create_posts.sql": "-- migrate:up\nCREATE TABLE posts (id UUID PRIMARY KEY);\n\n-- migrate:down\nDROP TABLE posts;\n",
    ]

    /// An app as roost 3.4.0 generated it: no registry, SQL in Sources/Migrations.
    private func legacyApp(esw: Bool = true, sql: [String: String] = sql) throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let app = ProjectTemplates.appSwift(appName: "Probe", includeDB: true, includeESW: esw)
            .replacing("\n" + ProjectTemplates.discoveredMigrations(indent: "    ") + "\n", with: "")
        // Without the RoostMigrations plugin, which only apps with a registry use.
        try FileCreator.create([
            ("Package.swift", ProjectTemplates.packageSwift(appName: "Probe", includeDB: false, includeESW: esw)),
            ("Sources/Probe/App.swift", app),
            ("Sources/Migrations/.gitkeep", ""),
        ] + sql.map { ("Sources/Migrations/\($0.key)", $0.value) }, in: root)
        return root
    }

    private func read(_ path: String, in root: String) throws -> String {
        try String(contentsOfFile: (root as NSString).appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String, in root: String) -> Bool {
        FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(path))
    }

    @Test("Moves the SQL unchanged, bundles it, and declares the registry the generators expect", arguments: [true, false])
    func converts(esw: Bool) throws {
        let root = try legacyApp(esw: esw)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let conversion = try MigrationConversion.plan(root: root, appName: "Probe", environment: [:])
        #expect(conversion.ids == ["1796836196_create_users", "1796836197_create_posts"])
        #expect(conversion.steps.map(\.verb) == ["move", "move", "remove", "remove", "update", "update"])
        try conversion.apply()

        for (name, contents) in Self.sql {
            #expect(try read("Sources/Probe/Migrations/SQL/\(name)", in: root) == contents)
        }
        #expect(!exists("Sources/Migrations", in: root))
        #expect(ProjectDiscovery.hasMigrationRegistry(root: root, appName: "Probe"))
        let app = try read("Sources/Probe/App.swift", in: root)
        #expect(app.contains("""
                let database: Database? = Database.postgres(database: "probe")

                var migrations: MigrationRegistry? {
                    MigrationRegistry {
                        SQLMigrations(bundle: .module, directory: "SQL")
                        // roost:migrations
                    }
                }

                let sessionStore
            """))
        let package = try read("Package.swift", in: root)
        let resources = """
                        resources: [
                            .copy("Migrations/SQL"),
                        ]
            """
        #expect(package.contains(esw ? resources + ",\n            plugins: [" : "            ],\n" + resources + "\n        ),"))

        // The generators add to the registry it declares.
        let context = ProjectContext(root: root, appName: "Probe")
        let registered = try ProjectEditor.registeredApp(in: context, routes: [], migrations: ["AddSlugToPosts()"])
        #expect(registered.content.contains("SQLMigrations(bundle: .module, directory: \"SQL\")\n            AddSlugToPosts()\n            // roost:migrations"))

        // A second run refuses: there is a registry.
        #expect(throws: MigrationConversion.Refusal.self) { try MigrationConversion.plan(root: root, appName: "Probe", environment: [:]) }
    }

    @Test("undo puts back every file as it was")
    func undo() throws {
        let root = try legacyApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let package = try read("Package.swift", in: root), app = try read("Sources/Probe/App.swift", in: root)
        let conversion = try MigrationConversion.plan(root: root, appName: "Probe", environment: [:])
        try conversion.apply()
        conversion.undo()
        #expect(try read("Package.swift", in: root) == package)
        #expect(try read("Sources/Probe/App.swift", in: root) == app)
        #expect(exists("Sources/Migrations/.gitkeep", in: root))
        for (name, contents) in Self.sql { #expect(try read("Sources/Migrations/\(name)", in: root) == contents) }
        #expect(!exists("Sources/Probe/Migrations", in: root))
    }

    @Test("An app without SQL files gets an empty registry and no resources")
    func noSQL() throws {
        let root = try legacyApp(sql: [:])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let package = try read("Package.swift", in: root)
        let conversion = try MigrationConversion.plan(root: root, appName: "Probe", environment: [:])
        try conversion.apply()
        #expect(try read("Package.swift", in: root) == package)
        #expect(try read("Sources/Probe/App.swift", in: root).contains("    MigrationRegistry {\n            // roost:migrations\n        }"))
        #expect(!exists("Sources/Migrations", in: root))
    }

    @Test("Refuses what it cannot convert safely, and changes nothing", arguments: [
        ("Sources/Migrations/notes.txt", "Sources/Migrations/notes.txt is not an SQL migration."),
        ("Sources/Migrations/20240101_create_users.sql.bak", "Sources/Migrations/20240101_create_users.sql.bak is not an SQL migration."),
        ("Sources/Migrations/create_users.sql", "Sources/Migrations/create_users.sql is not named <epoch seconds>_<name>.sql, which a registry requires."),
        ("Sources/Probe/Migrations/SQL/1796836196_create_users.sql", "Sources/Probe/Migrations/SQL/ exists and isn't empty; the registry would bundle its files with the migrations."),
    ])
    func refusals(extra: String, message: String) throws {
        let root = try legacyApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileCreator.create(at: extra, in: root, content: "")
        let error = #expect(throws: MigrationConversion.Refusal.self) {
            try MigrationConversion.plan(root: root, appName: "Probe", environment: [:])
        }
        #expect(error?.description == message)
    }

    @Test("Refuses an app without Sources/Migrations, or on a swift-roost without registries")
    func refusesApp() throws {
        let root = try legacyApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try Data(#"{"pins":[{"identity":"swift-roost","state":{"version":"2.2.0"}}]}"#.utf8)
            .write(to: URL(fileURLWithPath: (root as NSString).appendingPathComponent("Package.resolved")))
        let old = #expect(throws: MigrationConversion.Refusal.self) { try MigrationConversion.plan(root: root, appName: "Probe", environment: [:]) }
        #expect(old?.description.contains("swift-roost 2.3.0") == true)
        try FileManager.default.removeItem(atPath: (root as NSString).appendingPathComponent("Package.resolved"))
        try FileManager.default.removeItem(atPath: (root as NSString).appendingPathComponent("Sources/Migrations"))
        let none = #expect(throws: MigrationConversion.Refusal.self) { try MigrationConversion.plan(root: root, appName: "Probe", environment: [:]) }
        #expect(none?.description == "This app has no Sources/Migrations/ to convert.")
    }

    @Test("Adds the resource to an existing resources array, once")
    func existingResources() throws {
        let manifest = """
            .executableTarget(
                name: "Probe",
                dependencies: ["Roost"],
                resources: [
                    .process("Public")
                ],
                swiftSettings: []
            ),
            """
        let updated = try PackageSwiftEdit.addingResource(".copy(\"Migrations/SQL\")", toTarget: "Probe", in: manifest)
        #expect(updated.contains("""
                resources: [
                    .process("Public"),
                    .copy("Migrations/SQL"),
                ],
                swiftSettings: []
            """))
        #expect(try PackageSwiftEdit.addingResource(".copy(\"Migrations/SQL\")", toTarget: "Probe", in: updated) == updated)
        let inline = try PackageSwiftEdit.addingResource(
            ".copy(\"Migrations/SQL\")", toTarget: "Probe",
            in: ".executableTarget(\n    name: \"Probe\",\n    resources: [.process(\"Public\")]\n)")
        #expect(inline.contains(#"resources: [.process("Public"), .copy("Migrations/SQL")]"#))
    }

    @Test("Refuses a Package.swift whose target it cannot find or edit", arguments: [
        #".executableTarget(name: "Probe", dependencies: [])"#,
        #".executableTarget(\n    name: "Other",\n    dependencies: []\n)"#,
        #".executableTarget(\n    name: "Probe",\n    path: "App"\n)"#,
    ])
    func refusesManifest(manifest: String) {
        #expect(throws: MigrationConversion.Refusal.self) {
            try PackageSwiftEdit.addingResource(".copy(\"Migrations/SQL\")", toTarget: "Probe", in: manifest)
        }
    }

    @Test("Without a one-line database, the registry opens the app's struct; without the struct, it's refused")
    func appShapes() throws {
        let app = "import Roost\n\n@main\nstruct Probe: RoostApp {\n  var database: Database? {\n    .postgres(database: \"probe\")\n  }\n}\n"
        let updated = try AppSwiftEdit.addingRegistry(to: app, appName: "Probe", sqlDirectory: "SQL")
        #expect(updated.hasPrefix("import Roost\n\n@main\nstruct Probe: RoostApp {\n  var migrations: MigrationRegistry? {\n    MigrationRegistry {\n      SQLMigrations"))
        #expect(updated.contains("// roost:migrations\n    }\n  }\n\n  var database"))
        #expect(throws: MigrationConversion.Refusal.self) {
            try AppSwiftEdit.addingRegistry(to: "struct Other: RoostApp {\n}\n", appName: "Probe", sqlDirectory: nil)
        }
        let declared = #expect(throws: MigrationConversion.Refusal.self) {
            try AppSwiftEdit.addingRegistry(to: "struct Probe: RoostApp {\n    var migrations: MigrationRegistry { .init {} }\n}\n", appName: "Probe", sqlDirectory: nil)
        }
        #expect(declared?.description.contains("not as 'var migrations: MigrationRegistry?'") == true)
    }

    @Test("Reads the migration IDs from the app's plan")
    func planIDs() {
        let plan = """
            -- Registered migrations (offline), direction: up

            -- 1796836196_create_users
            CREATE TABLE users (id UUID PRIMARY KEY);
            -- TODO: Add your migration SQL here

            -- 1796985780_create_incidents
            CREATE TABLE "incidents" ();
            """
        #expect(Migrate.Convert.migrationIDs(inPlan: plan) == ["1796836196_create_users", "1796985780_create_incidents"])
    }

    @Test("Generators that write SQL point at convert; Swift migrations don't")
    func hint() {
        #expect(FileCreator.includesSQLMigration(["Sources/Probe/Models/Post.swift", "Sources/Migrations/1_create_posts.sql"]))
        #expect(!FileCreator.includesSQLMigration(["Sources/Probe/Migrations/1_create_posts.swift"]))
        #expect(FileCreator.registryHint == "This app keeps SQL migrations. Run 'roost migrate convert' to write them in Swift.")
    }
}
