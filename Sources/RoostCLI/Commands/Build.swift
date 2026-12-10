import ArgumentParser
import Foundation
import CoreFoundation
@preconcurrency import Noora

struct Build: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Build the Roost project (compiles Tailwind CSS if configured, then runs swift build)"
    )

    @Flag(name: .long, help: "Watch for file changes and rebuild automatically")
    var watch: Bool = false

    @Option(name: .long, help: "Port to run the server on (watch mode only)")
    var port: Int?

    @Flag(name: .long, help: "Show everything swift build prints, not only the errors and warnings in your code")
    var verbose: Bool = false

    func run() async throws {
        let cwd = ProjectDiscovery.findRoot() ?? FileManager.default.currentDirectoryPath

        if watch {
            try await runWatchMode(cwd: cwd)
        } else {
            try await runBuild(cwd: cwd)
        }
    }

    // MARK: - Standard Build

    private func runBuild(cwd: String) async throws {
        // If Tailwind is configured, compile CSS first
        if let tailwindBinary = Self.tailwindBinary(in: cwd) {
            RoostUI.noora.info(.alert("Compiling Tailwind CSS..."))

            let tailwindProcess = Process()
            tailwindProcess.executableURL = URL(fileURLWithPath: tailwindBinary)
            tailwindProcess.arguments = [
                "-i", "Public/css/input.css",
                "-o", "Public/css/app.css",
                "--minify",
            ]
            tailwindProcess.currentDirectoryURL = URL(fileURLWithPath: cwd)

            try tailwindProcess.run()
            tailwindProcess.waitUntilExit()

            guard tailwindProcess.terminationStatus == 0 else {
                RoostUI.noora.error(.alert(
                    "Tailwind CSS compilation failed.",
                    takeaways: ["Check Public/css/input.css for errors."]
                ))
                throw ExitCode.failure
            }

            RoostUI.noora.success(.alert("Tailwind CSS compiled"))
        }

        // Run swift build
        RoostUI.noora.info(.alert("Running \(.command("swift build"))..."))

        let build = SwiftBuild.run(in: cwd, verbose: verbose)
        guard build.succeeded else {
            RoostUI.noora.error(.alert("Build failed\(build.count.map { ": \($0)" } ?? "")"))
            throw ExitCode.failure
        }

        RoostUI.noora.success(.alert("Build succeeded\(build.count.map { " with \($0)" } ?? "")"))
    }

    // MARK: - Watch Mode

    private func runWatchMode(cwd: String) async throws {
        guard let root = ProjectDiscovery.findRoot(from: cwd),
              let appName = ProjectDiscovery.findAppName(in: root)
        else {
            RoostUI.noora.error(.alert("Could not find Roost project"))
            throw ExitCode.failure
        }

        let binaryPath = try ProcessManager.binaryPath(product: appName, root: root)
        let processManager = ProcessManager()

        // Before the SIGINT handler, so Ctrl+C still stops a slow container start.
        try DevDatabase.start(root: root, appName: appName)

        let explicitPort = self.port ?? ProcessInfo.processInfo.environment["ROOST_PORT"].flatMap(Int.init)
        let port = explicitPort ?? Self.freePort(from: 8080)
        if port != explicitPort ?? 8080 {
            RoostUI.log("Port 8080 is in use; using \(port).", .warning)
        }

        // Handle Ctrl+C cleanly via DispatchSource
        signal(SIGINT, SIG_IGN)
        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigintSource.setEventHandler {
            print("")
            RoostUI.log("Shutting down...")
            processManager.stopAll()
            Foundation.exit(0)
        }
        sigintSource.resume()

        // A terminal without ROOST_FRAMEWORK_PATH builds against the release, with nothing else to show it.
        if let framework = ProjectDiscovery.frameworkSource(root: root) {
            RoostUI.log("Framework: \(framework)")
        }

        // Initial build
        RoostUI.log("Building...")
        let startTime = CFAbsoluteTimeGetCurrent()
        let build = runBuildSync(cwd: cwd)
        let duration = CFAbsoluteTimeGetCurrent() - startTime

        if build.succeeded {
            RoostUI.log(Self.completion(build, seconds: duration), .success)

            // Start Tailwind watch if configured
            if let tailwindBinary = Self.tailwindBinary(in: cwd) {
                processManager.startTailwind(binary: tailwindBinary, cwd: cwd)
            }

            // Start server
            processManager.startServer(binary: binaryPath, port: port, cwd: root)
            RoostUI.log("Server started on http://127.0.0.1:\(port)")
        } else {
            RoostUI.log("\(Self.failure(build)) Watching for changes to retry...", .danger)
        }

        // Watch for changes
        let sourcesDir = (cwd as NSString).appendingPathComponent("Sources")
        RoostUI.log("Watching for changes...")

        let watcher = FileWatcher(
            paths: [sourcesDir],
            extensions: ["swift", "esw", "hesw", "heex"],
            debounceInterval: 0.3
        ) { changedFiles in
            for file in changedFiles {
                let relative = file.replacingOccurrences(of: cwd + "/", with: "")
                RoostUI.log("Changed: \(relative)")
            }

            RoostUI.log("Rebuilding...")
            let rebuildStart = CFAbsoluteTimeGetCurrent()

            let rebuild = self.runBuildSync(cwd: cwd)
            let rebuildDuration = CFAbsoluteTimeGetCurrent() - rebuildStart

            if rebuild.succeeded {
                RoostUI.log(Self.completion(rebuild, seconds: rebuildDuration), .success)
                processManager.stopServer()
                processManager.startServer(binary: binaryPath, port: port, cwd: root)
                RoostUI.log("Server restarted.")
            } else {
                RoostUI.log(
                    "\(Self.failure(rebuild)) The previous server is still running. Fix the error and save to retry.",
                    .danger)
            }
        }

        watcher.start() // Blocks until process exits
    }

    /// `Build complete with 1 warning. (4.2s)`
    private static func completion(_ build: SwiftBuild.Outcome, seconds: Double) -> String {
        "Build complete\(build.count.map { " with \($0)" } ?? ""). (\(String(format: "%.1f", seconds))s)"
    }

    /// `Build failed: 2 errors, 1 warning.`
    private static func failure(_ build: SwiftBuild.Outcome) -> String {
        "Build failed\(build.count.map { ": \($0)" } ?? "")."
    }

    // MARK: - Port

    /// The first port from `start` that nothing on 127.0.0.1 accepts connections on.
    static func freePort(from start: Int) -> Int {
        (start..<start + 100).first { port in
            guard let fd = Platform.connectLoopback(port) else { return true }
            close(fd)
            return false
        } ?? start
    }

    // MARK: - Tailwind

    /// The project's Tailwind binary, when it also has a `Public/css/input.css` entry point.
    private static func tailwindBinary(in cwd: String) -> String? {
        let binary = (cwd as NSString).appendingPathComponent(".build/tailwindcss")
        let input = (cwd as NSString).appendingPathComponent("Public/css/input.css")
        guard FileManager.default.fileExists(atPath: binary),
              let css = try? String(contentsOfFile: input, encoding: .utf8) else { return nil }
        if css.contains("@tailwind base") {
            RoostUI.log("Public/css/input.css uses Tailwind v3 directives, which Tailwind v4 ignores. Replace them with: @import \"tailwindcss\";", .warning)
        }
        return binary
    }

    // MARK: - Synchronous Build Helper

    private func runBuildSync(cwd: String) -> SwiftBuild.Outcome {
        // Tailwind compilation if configured
        if let tailwindBinary = Self.tailwindBinary(in: cwd) {
            let tw = Process()
            tw.executableURL = URL(fileURLWithPath: tailwindBinary)
            tw.arguments = ["-i", "Public/css/input.css", "-o", "Public/css/app.css", "--minify"]
            tw.currentDirectoryURL = URL(fileURLWithPath: cwd)
            do {
                try tw.run()
                tw.waitUntilExit()
                if tw.terminationStatus != 0 { return SwiftBuild.Outcome(succeeded: false) }
            } catch {
                return SwiftBuild.Outcome(succeeded: false)
            }
        }

        return SwiftBuild.run(in: cwd, verbose: verbose)
    }
}
