import Foundation
import Testing
@testable import RoostCLI

@Suite("Dev server")
struct DevServerTests {
    @Test("The default build shares SwiftPM's output, explicit engines keep their own directory")
    func buildSystem() throws {
        let standard = try Build.parse([])
        #expect(SwiftBuild(system: standard.buildSystem).arguments == ["swift", "build"])
        for system in ["native", "swiftbuild"] {
            let server = try Server.parse(["--build-system", system])
            let watch = try Build.parse(["--watch", "--build-system", system])
            #expect(server.buildSystem == watch.buildSystem)
            #expect(SwiftBuild(system: server.buildSystem).arguments == [
                "swift", "build", "--build-system", system, "--scratch-path", ".build/roost-\(system)",
            ])
        }
        #expect(throws: (any Error).self) { try Server.parse(["--build-system", "unknown"]) }
    }

    /// Listens on a port the system picks and never accepts, which the kernel still
    /// completes connections for. Close the returned socket.
    private func listener() throws -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, streamSocket, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        try #require(listening)
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    @Test("roost server skips a port that is already listening")
    func portFallback() throws {
        let (fd, busy) = try listener()
        defer { close(fd) }
        #expect(Build.freePort(from: busy) != busy)
    }

    @Test("A port that accepts connections without speaking Postgres is not ready")
    func postgresProbe() throws {
        let (fd, port) = try listener()
        defer { close(fd) }
        #expect(!DevDatabase.postgresAnswers(on: port))
    }

    @Test("DATABASE_URL turns the container off for apps that read it")
    func databaseURL() {
        let url = ["DATABASE_URL": "postgres://db.example.com/app"]
        #expect(DevDatabase.usesDatabaseURL(url, framework: "3.1.0"))
        #expect(DevDatabase.usesDatabaseURL(url, framework: "3.2.4"))
        #expect(DevDatabase.usesDatabaseURL(url, framework: nil))
        #expect(!DevDatabase.usesDatabaseURL(url, framework: "3.0.0"))
        #expect(!DevDatabase.usesDatabaseURL([:], framework: "3.1.0"))
    }

    @Test("Each app keeps the same Postgres port across runs")
    func stablePostgresPort() {
        #expect(DevDatabase.hostPort("TodoApp") == DevDatabase.hostPort("todoapp"))
        #expect((15432..<16432).contains(DevDatabase.hostPort("TodoApp")))
    }
}

@Suite("App commands")
struct AppCommandTests {
    @Test("gen dockerfile names the image in lowercase, and the database steps only for an app with one")
    func dockerfileSteps() {
        #expect(GenDockerfile.imageName("TodoApp") == "todoapp")
        let withDatabase = GenDockerfile.steps(appName: "TodoApp", hasDatabase: true, readsDatabaseURL: true).map { $0.plain() }
        #expect(withDatabase.count == 4)
        #expect(withDatabase[0].contains("docker build -t todoapp ."))
        #expect(withDatabase[1].contains("DATABASE_URL"))
        #expect(withDatabase[2].contains("docker run --rm --env-file prod.env todoapp db setup"))
        #expect(withDatabase[3].contains("docker run -p 8080:8080 --env-file prod.env todoapp"))
        let older = GenDockerfile.steps(appName: "TodoApp", hasDatabase: true, readsDatabaseURL: false).map { $0.plain() }
        #expect(!older[1].contains("DATABASE_URL"))
        let withoutDatabase = GenDockerfile.steps(appName: "TodoApp", hasDatabase: false, readsDatabaseURL: true).map { $0.plain() }
        #expect(withoutDatabase.count == 3)
        #expect(!withoutDatabase.joined().contains("DB_"))
        #expect(!withoutDatabase.joined().contains("ROOST_SECRET_KEY_BASE"))
        // An app whose sessions live in a cookie needs the cookie's key in production.
        let cookies = GenDockerfile.steps(appName: "TodoApp", hasDatabase: true, readsDatabaseURL: true, usesCookieSessions: true)
        #expect(cookies[1].plain().contains("ROOST_SECRET_KEY_BASE"))
        #expect(ProjectTemplates.appSwift(appName: "Probe", includeDB: true).contains("CookieSessionStore()"))
    }

    @Test("The image holds the binary's resource bundles, where a migration registry reads bundled SQL, and Sources/Migrations")
    func dockerfilePayload() {
        let dockerfile = DockerfileTemplates.dockerfile(appName: "TodoApp")
        #expect(dockerfile.components(separatedBy: "--mount=type=cache,id=TodoApp-swift63,target=/app/.build,sharing=locked").count == 3)
        #expect(DockerfileTemplates.dockerignore().contains(".env.*"))
        #expect(dockerfile.contains(#"find "$bin" -maxdepth 1 -name '*.resources' -exec cp -a {} /release/ \; && \"#))
        #expect(dockerfile.contains("if [ -d Sources/Migrations ]; then cp -a Sources/Migrations/. /release/Sources/Migrations/; fi"))
    }

    @Test("Commands added in a newer framework stop apps that resolved an older one")
    func frameworkVersion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ProjectDiscovery.resolvedFrameworkVersion(root: root.path, environment: [:]) == nil)
        try """
            {"pins": [
              {"identity": "nexus", "kind": "remoteSourceControl", "state": {"revision": "a", "version": "9.0.0"}},
              {"identity": "swift-roost", "kind": "remoteSourceControl", "state": {"revision": "b", "version": "2.3.0"}}
            ], "version": 3}
            """.write(to: root.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)
        #expect(ProjectDiscovery.resolvedFrameworkVersion(root: root.path, environment: [:]) == "2.3.0")
        #expect(ProjectDiscovery.resolvedFrameworkVersion(root: root.path, environment: ["ROOST_FRAMEWORK_PATH": "../swift-roost"]) == nil)
        #expect(ProjectDiscovery.frameworkSource(root: root.path, environment: [:]) == "swift-roost 2.3.0")
        #expect(ProjectDiscovery.frameworkSource(root: root.path, environment: ["ROOST_FRAMEWORK_PATH": "../swift-roost"]) == "the checkout at ../swift-roost")
        #expect(ProjectDiscovery.frameworkSource(root: root.path, environment: ["ROOST_ECOSYSTEM_PATH": "/code"]) == "the checkout at /code/Roost")
        #expect(isVersion("2.3.0", olderThan: "2.4.0"))
        #expect(isVersion("2.3.10", olderThan: "2.4.0"))
        #expect(!isVersion("2.4.0", olderThan: "2.4.0"))
        #expect(!isVersion("2.10.0", olderThan: "2.4.0"))
        #expect(!isVersion("3.0", olderThan: "2.4.0"))
    }
}

extension DevServerTests {
    @Test func developmentDefaultsAreLiteralAndDoNotDiscloseInvalidLines() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try DevelopmentEnvironment.read(root: root.path).isEmpty)
        let file = root.appendingPathComponent(".env.development")
        try "# local\r\n\r\nROOST_EXAMPLE_TEST=a=b#c$HOME\r\nPATH=wrong\r\nROOST_EMPTY_TEST=\r\n"
            .write(to: file, atomically: true, encoding: .utf8)
        let values = try DevelopmentEnvironment.read(root: root.path)
        #expect(values["ROOST_EXAMPLE_TEST"] == "a=b#c$HOME")
        #expect(values["ROOST_EMPTY_TEST"] == "")
        #expect(values["PATH"] == nil)
        try "# comment\n\nBAD KEY=secret".write(to: file, atomically: true, encoding: .utf8)
        #expect {
            try DevelopmentEnvironment.read(root: root.path)
        } throws: { error in
            let message = String(describing: error)
            return message.contains("line 3") && !message.contains("secret")
        }
    }

    @Test func tailwindPreservesTheLayoutAndEditedCSSOnRepeatedSetup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        for directory in ["Sources/Shop/Views", ".build", "Public/css"] {
            try files.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        let layout = root.appendingPathComponent("Sources/Shop/Views/layout.esw")
        let css = root.appendingPathComponent("Public/css/input.css")
        let original = ProjectTemplates.layoutESW(appName: "Shop", cssMode: .pico) + "<!-- custom -->"
        try original.write(to: layout, atomically: true, encoding: .utf8)
        try "a { color: red }".write(to: root.appendingPathComponent("Public/css/app.css"), atomically: true, encoding: .utf8)
        #expect(files.createFile(atPath: root.path + "/.build/tailwindcss", contents: Data(), attributes: [.posixPermissions: 0o755]))
        try await SetupTailwind.install(in: root.path, appName: "Shop")
        let result = try String(contentsOf: layout, encoding: .utf8)
        #expect(!result.contains("pico.min.css"))
        #expect(result.contains("<!-- custom -->"))
        #expect(result.components(separatedBy: "/css/app.css").count == 2)
        let source = try String(contentsOf: css, encoding: .utf8)
        #expect(source.contains("tailwindcss") && source.contains("a { color: red }"))
        try "edited".write(to: css, atomically: true, encoding: .utf8)
        try await SetupTailwind.install(in: root.path, appName: "Shop")
        #expect(try String(contentsOf: layout, encoding: .utf8) == result)
        #expect(try String(contentsOf: css, encoding: .utf8) == "edited")
    }
}
