import Foundation
import Testing
@testable import RoostCLI

private let tagged: Paint = { tone, text in "<\(tone):\(text)>" }
private let root = "/work/app"

@Suite("Build output")
struct BuildOutputTests {
    /// What Swift 6.4 printed for a package with three errors and a warning, colours included.
    /// The two compiler command lines, of several thousand characters each, are cut short.
    private let sample = """
        Building for debugging...
        [Planning deferred tasks]
        [21 / 29]
        error: SwiftCompile normal arm64 /work/app/Sources/Sample/Other.swift failed with a nonzero exit code. Command line:     cd /work
            builtin-SwiftPerFileCompile Other.swift
        /work/app/Sources/Sample/Other.swift:3:16: \u{1B}[1;31merror: \u{1B}[1;39mcannot convert return expression of type 'Int' to return type 'String'\u{1B}[0;0m
        \u{1B}[0;36m1 |\u{1B}[0;0m struct Other {
        \u{1B}[0;36m2 |\u{1B}[0;0m     func go() -> String {
        \u{1B}[0;36m3 |\u{1B}[0;0m         return \u{1B}[4;39m42\u{1B}[0;0m
          \u{1B}[0;36m|\u{1B}[0;0m                `- \u{1B}[1;31merror: \u{1B}[1;39mcannot convert return expression of type 'Int' to return type 'String'\u{1B}[0;0m
        \u{1B}[0;36m4 |\u{1B}[0;0m     }
        \u{1B}[0;36m5 |\u{1B}[0;0m }
        Failed frontend command:
        /toolchain/usr/bin/swift-frontend -frontend -c -primary-file /work/app/Sources/Sample/Other.swift /work/app/Sources/Sample/main.swift -emit-dependenci …
        error: SwiftCompile normal arm64 /work/app/Sources/Sample/main.swift failed with a nonzero exit code. Command line:     cd /work
            builtin-SwiftPerFileCompile main.swift
        /work/app/Sources/Sample/main.swift:6:5: \u{1B}[1;33mwarning: \u{1B}[1;39m'oldThing()' is deprecated: use newThing()\u{1B}[0;0m [#\u{1B}]8;;https://docs.swift.org/compiler/documentation/diagnostics/deprecated-declaration\u{1B}\\DeprecatedDeclaration\u{1B}]8;;\u{1B}\\]
         \u{1B}[0;36m4 |\u{1B}[0;0m func run() {
         \u{1B}[0;36m5 |\u{1B}[0;0m     let unused = 3
         \u{1B}[0;36m6 |\u{1B}[0;0m     oldThing()
           \u{1B}[0;36m|\u{1B}[0;0m     `- \u{1B}[1;33mwarning: \u{1B}[1;39m'oldThing()' is deprecated: use newThing()\u{1B}[0;0m [#\u{1B}]8;;https://docs.swift.org/compiler/documentation/diagnostics/deprecated-declaration\u{1B}\\DeprecatedDeclaration\u{1B}]8;;\u{1B}\\]
         \u{1B}[0;36m7 |\u{1B}[0;0m     missingFunction()
         \u{1B}[0;36m8 |\u{1B}[0;0m     let count: Int = "three"

        /work/app/Sources/Sample/main.swift:7:5: \u{1B}[1;31merror: \u{1B}[1;39mcannot find 'missingFunction' in scope\u{1B}[0;0m
         \u{1B}[0;36m5 |\u{1B}[0;0m     let unused = 3
         \u{1B}[0;36m6 |\u{1B}[0;0m     oldThing()
         \u{1B}[0;36m7 |\u{1B}[0;0m     \u{1B}[4;39mmissingFunction\u{1B}[0;0m()
           \u{1B}[0;36m|\u{1B}[0;0m     `- \u{1B}[1;31merror: \u{1B}[1;39mcannot find 'missingFunction' in scope\u{1B}[0;0m
         \u{1B}[0;36m8 |\u{1B}[0;0m     let count: Int = "three"
         \u{1B}[0;36m9 |\u{1B}[0;0m }

        /work/app/Sources/Sample/main.swift:8:22: \u{1B}[1;31merror: \u{1B}[1;39mcannot convert value of type 'String' to specified type 'Int'\u{1B}[0;0m
         \u{1B}[0;36m6 |\u{1B}[0;0m     oldThing()
         \u{1B}[0;36m7 |\u{1B}[0;0m     missingFunction()
         \u{1B}[0;36m8 |\u{1B}[0;0m     let count: Int = \u{1B}[4;39m"three"\u{1B}[0;0m
           \u{1B}[0;36m|\u{1B}[0;0m                      `- \u{1B}[1;31merror: \u{1B}[1;39mcannot convert value of type 'String' to specified type 'Int'\u{1B}[0;0m
         \u{1B}[0;36m9 |\u{1B}[0;0m }
        \u{1B}[0;36m10 |\u{1B}[0;0m run()

        [#DeprecatedDeclaration]: <https://docs.swift.org/compiler/documentation/diagnostics/deprecated-declaration>
        Failed frontend command:
        /toolchain/usr/bin/swift-frontend -frontend -c /work/app/Sources/Sample/Other.swift -primary-file /work/app/Sources/Sample/main.swift -emit-dependenci …
        error: Build failed
        """

    @Test func findsDiagnosticsInARealFailure() {
        let found = BuildOutput.diagnostics(in: sample)
        #expect(found.map(\.severity) == [.error, .warning, .error, .error])
        #expect(found.map(\.message) == [
            "cannot convert return expression of type 'Int' to return type 'String'",
            "'oldThing()' is deprecated: use newThing()",
            "cannot find 'missingFunction' in scope",
            "cannot convert value of type 'String' to specified type 'Int'",
        ])
        #expect(found.map(\.line) == [3, 6, 7, 8])
        #expect(found.map(\.column) == [16, 5, 5, 22])
        #expect(found[0].path == "/work/app/Sources/Sample/Other.swift")
        #expect(found[0].excerpt == [
            "1 | struct Other {",
            "2 |     func go() -> String {",
            "3 |         return 42",
            "  |                `- error: cannot convert return expression of type 'Int' to return type 'String'",
            "4 |     }",
            "5 | }",
        ])
        #expect(found[3].excerpt.last == "10 | run()")
    }

    @Test func reportsErrorsFirstWithRelativePaths() {
        let output = """
            [3/7] Compiling App Post.swift
            \(root)/Sources/App/Post.swift:4:9: warning: variable 'x' was never used
            2 | func f() {
            4 |     var x = 1
              |         `- warning: variable 'x' was never used

            \(root)/Sources/App/Home.swift:9:5: error: cannot find 'render' in scope
            9 |     render()
              |     `- error: cannot find 'render' in scope
            \(root)/Sources/App/Views.swift:2:6: note: did you mean 'renderer'?
            2 | func renderer() {}
            error: emit-module command failed with exit code 1 (use -v to see invocation)
            """
        let found = BuildOutput.diagnostics(in: output)
        #expect(BuildOutput.report(found, root: root, paint: tagged) == [
            "<danger:error:> cannot find 'render' in scope",
            "  <muted:Sources/App/Home.swift:9:5>",
            "  9 |     render()",
            "    |     `- error: cannot find 'render' in scope",
            "  Sources/App/Views.swift:2:6: note: did you mean 'renderer'?",
            "  2 | func renderer() {}",
            "",
            "<warning:warning:> variable 'x' was never used",
            "  <muted:Sources/App/Post.swift:4:9>",
        ])
        #expect(BuildOutput.count(found, root: root) == "1 error, 1 warning")
    }

    @Test func reportsTheTemplateInsteadOfItsBuildLink() throws {
        let manager = FileManager.default
        let app = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let links = app.appendingPathComponent(".build/ESWSourceLinks")
        try manager.createDirectory(at: links, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: app) }
        let link = links.appendingPathComponent("posts+form.esw")
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: app.path + "/Views/posts/form.esw")
        let diagnostics = BuildOutput.diagnostics(in: "\(link.path):7:3: error: unknown input")
        let report = BuildOutput.report(diagnostics, root: app.path, paint: tagged)
        #expect(report.contains { $0.contains("Views/posts/form.esw:7:3") })
    }

    @Test func keepsOneCopyOfARepeatedDiagnostic() {
        let diagnostic = """
            \(root)/Sources/App/Home.swift:9:5: error: cannot find 'render' in scope
            9 |     render()
              |     `- error: cannot find 'render' in scope

            """
        let found = BuildOutput.diagnostics(in: diagnostic + "error: emit-module command failed\n" + diagnostic)
        #expect(found.count == 1)
        #expect(found[0].excerpt.count == 2)
    }

    @Test func leavesOutWarningsTheAuthorCannotFix() {
        let output = """
            \(root)/.build/checkouts/Nexus/Sources/Nexus/Plug.swift:1:1: warning: deprecated
            /work/swift-roost/Sources/Roost/Jobs.swift:1:1: warning: deprecated
            \(root)/.build/checkouts/Nexus/Sources/Nexus/Plug.swift:2:1: error: broken
            """
        let found = BuildOutput.diagnostics(in: output)
        #expect(found.count == 3)
        #expect(BuildOutput.warnings(in: found, root: root).isEmpty)
        #expect(BuildOutput.count(found, root: root) == "1 error")
        #expect(BuildOutput.report(found, root: root, paint: tagged).first == "<danger:error:> broken")
        #expect(BuildOutput.count([], root: root) == nil)
    }

    @Test func tailLeavesOutProgressAndCommandLines() {
        let output = """
            Building for debugging...
            [12/14] Linking App
            warning: Stale file '/work/app/.build/x' is located outside of the allowed root paths.
            Undefined symbols for architecture arm64:
              "_missing", referenced from:
            ld: symbol(s) not found for architecture arm64
            \(String(repeating: "x", count: 400))
            error: Build failed
            """
        #expect(BuildOutput.tail(of: output) == [
            "Undefined symbols for architecture arm64:",
            "  \"_missing\", referenced from:",
            "ld: symbol(s) not found for architecture arm64",
        ])
        #expect(BuildOutput.diagnostics(in: output).isEmpty)
    }

    @Test func readsProgressLines() {
        #expect(BuildOutput.progress("[12/340] Compiling App Post.swift") == "12/340")
        #expect(BuildOutput.progress("[21 / 29]") == "21/29")
        #expect(BuildOutput.progress("[Planning deferred tasks]") == nil)
        #expect(BuildOutput.progress("Building for debugging...") == nil)
    }

    @Test func plainRemovesColoursAndLinks() {
        let coloured = "\u{1B}[1;31merror: \u{1B}[1;39mbroken\u{1B}[0;0m [#\u{1B}]8;;https://example.com\u{1B}\\Group\u{1B}]8;;\u{1B}\\]"
        #expect(BuildOutput.plain(coloured) == "error: broken [#Group]")
    }
}
