import Foundation
import Testing
@testable import RoostCLI

@Suite("Skipping the build of an unchanged app")
struct BuildStampTests {
    /// An app with a source file and the executable a build would leave, all an hour old.
    private func builtApp(manifest: String = "// swift-tools-version: 6.3\n") throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileCreator.create([
            ("Package.swift", manifest),
            ("Sources/App/App.swift", "@main struct App {}\n"),
            (".build/debug/App", ""),
        ], in: root)
        let hourAgo = Date().addingTimeInterval(-3600)
        for path in ["Package.swift", "Sources/App/App.swift", "Sources/App", "Sources", ".build/debug/App"] {
            try setTime(hourAgo, of: path, in: root)
        }
        return root
    }

    private func setTime(_ date: Date, of path: String, in root: String) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: (root as NSString).appendingPathComponent(path))
    }

    @Test("Without a stamp, the app is built")
    func noStamp() throws {
        let root = try builtApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(!BuildStamp.isCurrent(root: root, product: "App", environment: [:]))
    }

    @Test("After roost's build, nothing changed means no build")
    func unchanged() throws {
        let root = try builtApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        BuildStamp.record(root: root, product: "App", started: Date().addingTimeInterval(-60), environment: [:])
        #expect(BuildStamp.isCurrent(root: root, product: "App", environment: [:]))
    }

    @Test("A changed, added, or removed source, Package.swift, or Package.resolved means a build",
          arguments: ["Sources/App/App.swift", "Sources/App/New.swift", "Sources/App/Migrations/SQL/1_x.sql", "Package.swift", "Package.resolved", "remove"])
    func changed(path: String) throws {
        let root = try builtApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        BuildStamp.record(root: root, product: "App", started: Date().addingTimeInterval(-60), environment: [:])
        let full = (root as NSString).appendingPathComponent(path)
        if path == "remove" {
            try FileManager.default.removeItem(atPath: (root as NSString).appendingPathComponent("Sources/App/App.swift"))
        } else {
            try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try "changed".write(toFile: full, atomically: false, encoding: .utf8)
        }
        #expect(!BuildStamp.isCurrent(root: root, product: "App", environment: [:]))
    }

    @Test("A save during the build still requires a rebuild at server startup")
    func savedDuringBuild() throws {
        let root = try builtApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let started = Date().addingTimeInterval(-60)
        try setTime(started.addingTimeInterval(1), of: "Sources/App/App.swift", in: root)
        BuildStamp.record(root: root, product: "App", started: started, environment: [:])
        #expect(!BuildStamp.isCurrent(root: root, product: "App", environment: [:]))
    }

    @Test("An executable rebuilt after roost's build, by swift build run by hand, means a build")
    func rebuiltByHand() throws {
        let root = try builtApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        BuildStamp.record(root: root, product: "App", started: Date().addingTimeInterval(-60), environment: [:])
        try setTime(Date().addingTimeInterval(60), of: ".build/debug/App", in: root)
        #expect(!BuildStamp.isCurrent(root: root, product: "App", environment: [:]))
    }

    @Test("A missing executable means a build")
    func missingExecutable() throws {
        let root = try builtApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        BuildStamp.record(root: root, product: "App", started: Date().addingTimeInterval(-60), environment: [:])
        try FileManager.default.removeItem(atPath: (root as NSString).appendingPathComponent(".build/debug/App"))
        #expect(!BuildStamp.isCurrent(root: root, product: "App", environment: [:]))
    }

    @Test("A local checkout means a build every time, and its build leaves no stamp", arguments: BuildStamp.checkoutVariables)
    func localCheckoutVariable(variable: String) throws {
        let root = try builtApp()
        defer { try? FileManager.default.removeItem(atPath: root) }
        BuildStamp.record(root: root, product: "App", started: Date().addingTimeInterval(-60), environment: [:])
        #expect(!BuildStamp.isCurrent(root: root, product: "App", environment: [variable: "/src/roost"]))
        BuildStamp.record(root: root, product: "App", started: Date(), environment: [variable: "/src/roost"])
        #expect(!BuildStamp.isCurrent(root: root, product: "App", environment: [:]))
    }

    @Test("A dependency named by a literal path is local; the generated manifest's variables are not")
    func localPathDependency() throws {
        let local = try builtApp(manifest: #"dependencies: [.package(name: "swift-roost", path: "../swift-roost")]"#)
        let generated = try builtApp(manifest: ProjectTemplates.packageSwift(appName: "App", includeDB: true, includeESW: true))
        defer {
            try? FileManager.default.removeItem(atPath: local)
            try? FileManager.default.removeItem(atPath: generated)
        }
        #expect(BuildStamp.usesLocalPackages(root: local, environment: [:]))
        #expect(!BuildStamp.usesLocalPackages(root: generated, environment: [:]))
    }
}
