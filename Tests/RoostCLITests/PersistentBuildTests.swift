import ArgumentParser
import Foundation
import Testing
@testable import RoostCLI

@Suite("Persistent development builds")
struct PersistentBuildTests {
    @Test("The session is automatic while watching and can be disabled")
    func arguments() throws {
        #expect(try Server.parse([]).persistentBuild == nil)
        #expect(try Build.parse(["--watch"]).persistentBuild == nil)
        #expect(try Server.parse(["--no-persistent-build"]).persistentBuild == false)
        #expect(try Build.parse(["--watch", "--no-persistent-build"]).persistentBuild == false)
        #expect(try Server.parse(["--persistent-build"]).persistentBuild == true)
        #expect(try Build.parse(["--watch", "--persistent-build"]).persistentBuild == true)
        #expect(throws: (any Error).self) { try Build.parse(["--persistent-build"]) }
        #expect(throws: (any Error).self) { try Build.parse(["--migrate"]) }
        #expect(try !Server.parse([]).migrate)
        #expect(try Server.parse(["--migrate"]).migrate)
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        var scratch: String { root + "/.build/roost/session" }
        var framework: String { root + "/Framework" }
        var data: String { scratch + "/out/Intermediates.noindex/XCBuildData" }
        let id: String
        var cached: String { data + "/\(id).xcbuilddata" }
        var request: String { cached + "/build-request.json" }

        init(id: String = String(repeating: "a", count: 32)) throws {
            self.id = id
            let workspace = """
                {"object":{"dependencies":[{"state":{"name":"sourceControlCheckout"}},
                {"state":{"name":"fileSystem","path":"\(framework)"}}]}}
                """
            try FileCreator.create([
                ("Package.swift", ""), ("Package.resolved", ""), ("Sources/App/App.swift", ""),
                ("Sources/App/layout.esw", ""), ("Sources/App/Migrations/SQL/init.sql", ""),
                ("Framework/Package.swift", ""), ("Framework/Sources/Framework/Controller.swift", ""),
                ("Framework/Plugins/Generator/Plugin.swift", ""),
                (".build/roost/session/manifest.pif", ""),
                (".build/roost/session/workspace-state.json", workspace),
            ], in: root)
            try FileCreator.create([
                ("prior-build-descriptions.txt", id + "\n"),
                ("\(id).xcbuilddata/build-request.json", #"{"configuredTargets":[{"guid":"PACKAGE-PRODUCT:app_App.App"}]}"#),
                ("\(id).xcbuilddata/description.msgpack", ""),
                ("\(id).xcbuilddata/manifest.json", ""),
                ("\(id).xcbuilddata/task-store.msgpack", ""),
            ], in: data)
        }

        func plan() throws -> SessionPlan {
            try SessionPlan(root: root, scratch: scratch, product: "App")
        }

        func remove() { try? FileManager.default.removeItem(atPath: root) }
    }

    @Test("Content edits and atomic saves reuse the plan, adding or removing inputs invalidates it")
    func files() throws {
        let app = try Fixture()
        defer { app.remove() }
        let plan = try app.plan()
        for relative in ["Sources/App/App.swift", "Sources/App/layout.esw", "Framework/Sources/Framework/Controller.swift"] {
            let path = app.root + "/" + relative
            try "edit".write(toFile: path, atomically: true, encoding: .utf8)
            #expect(try plan == app.plan())
        }
        let extra = app.framework + "/Sources/Framework/New.swift"
        try "extra".write(toFile: extra, atomically: true, encoding: .utf8)
        #expect(try plan != app.plan())
        try FileManager.default.removeItem(atPath: extra)
        #expect(try plan == app.plan())
        try FileManager.default.removeItem(atPath: app.root + "/Sources/App/layout.esw")
        #expect(try plan != app.plan())
    }

    @Test("Package, plugin and resource edits require SwiftPM", arguments: [
        "Package.swift", "Package.resolved", "Framework/Package.swift", "Framework/Plugins/Generator/Plugin.swift",
        "Sources/App/Migrations/SQL/init.sql", ".build/roost/session/manifest.pif",
    ])
    func invalidation(path: String) throws {
        let app = try Fixture()
        defer { app.remove() }
        let plan = try app.plan()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: app.root + "/" + path)
        #expect(try plan != app.plan())
    }

    @Test("Accept both Swift Build description lengths and reject malformed IDs")
    func descriptions() throws {
        let app = try Fixture(id: String(repeating: "b", count: 64))
        defer { app.remove() }
        #expect(try app.plan().request == app.request)
        let pointer = app.data + "/prior-build-descriptions.txt"
        for id in ["", String(repeating: "c", count: 63), String(repeating: "z", count: 64)] {
            try id.write(toFile: pointer, atomically: true, encoding: .utf8)
            #expect(throws: SessionPlan.Invalid.self) { try app.plan() }
        }
    }

    @Test("An unknown request or missing description cannot be reused")
    func invalidCache() throws {
        let app = try Fixture()
        defer { app.remove() }
        #expect(throws: SessionPlan.Invalid.self) {
            try SessionPlan(root: app.root, scratch: app.scratch, product: "OtherApp")
        }
        try FileManager.default.removeItem(atPath: app.cached + "/description.msgpack")
        #expect(throws: (any Error).self) { try app.plan() }
    }

    @Test("A second server cannot write to the active build directory")
    func exclusiveAccess() throws {
        let app = try Fixture()
        defer { app.remove() }
        func session() -> PersistentBuild? {
            PersistentBuild(root: app.root, product: "App", cli: URL(fileURLWithPath: "/unused"), toolchain: "")
        }
        var owner = session()
        #expect(owner?.binaryPath.hasSuffix("/.build/roost/session/debug/App") == true)
        #expect(session() == nil)
        owner = nil
        #expect(session() != nil)
    }

    @Test("Startup migrations use the server binary and propagate its failure")
    func migrations() throws {
        let app = try Fixture()
        defer { app.remove() }
        let binary = app.root + "/Probe"
        try """
            #!/bin/sh
            test "$*" = "migrate up" || exit 1
            test "$SPECTRO_MIGRATION_FORMAT" = text || exit 2
            test "$DB_NAME" = example || exit 3
            exit 27
            """.write(toFile: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary)
        #expect(throws: ExitCode(27)) {
            try ProcessManager().migrate(binary: binary, root: app.root, environment: ["DB_NAME": "example"])
        }
    }

    @Test("The worker reports a source error once, accepts a fix and rejects an unexplained failure")
    func diagnostics() throws {
        let app = try Fixture()
        defer { app.remove() }
        let script = app.root + "/worker.sh"
        try """
            #!/bin/sh
            test "$1" = "--roost-build-session" || exit 1
            echo ready
            read -r command
            echo "\(app.root)/Sources/App/App.swift:1:1: error: invalid type" >&2
            echo failed
            read -r command
            echo ok
            read -r command
            echo "missing build description" >&2
            echo failed
            """.write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)
        let errors = URL(fileURLWithPath: app.root + "/diagnostics")
        try Data().write(to: errors)
        let worker = try BuildWorker(
            cli: URL(fileURLWithPath: script), root: app.root, toolchain: "/toolchain",
            plan: app.plan(), errors: FileHandle(forUpdating: errors)
        )
        let failure = try worker.build(root: app.root)
        #expect(!failure.succeeded)
        #expect(failure.count == "1 error")
        #expect(failure.report.contains { $0.contains("invalid type") })
        let repaired = try worker.build(root: app.root)
        #expect(repaired.succeeded)
        #expect(repaired.report.isEmpty)
        #expect(throws: BuildWorker.Unavailable.self) { try worker.build(root: app.root) }
    }
}
