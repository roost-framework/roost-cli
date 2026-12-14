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

    @Flag(name: .long, inversion: .prefixedNo, help: "Reuse Swift Build across edits when supported (default).")
    var persistentBuild: Bool?

    @Flag(name: .long, help: "Apply pending migrations once before serving.")
    var migrate = false

    func validate() throws {
        if persistentBuild != nil && !watch { throw ValidationError("--persistent-build requires --watch.") }
        if migrate && !watch { throw ValidationError("--migrate requires --watch.") }
    }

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
        let name = ProjectDiscovery.findAppName(in: cwd) ?? (cwd as NSString).lastPathComponent
        if let tailwindBinary = Self.tailwindBinary(in: cwd) {
            struct Failed: Error {}
            do {
                try await RoostUI.status.progressStep(
                    message: "Compiling Tailwind CSS", successMessage: "Compiled Tailwind CSS",
                    errorMessage: "Compiling Tailwind CSS failed", showSpinner: true
                ) { _ in if !Self.compileTailwind(tailwindBinary, in: cwd) { throw Failed() } }
            } catch {
                RoostUI.noora.error(.alert(
                    "Tailwind CSS did not compile Public/css/input.css.",
                    takeaways: ["Fix the error it printed above, then run \(.command("roost build")) again."]
                ))
                throw ExitCode.failure
            }
        }

        let build: SwiftBuild.Outcome
        if verbose {
            build = SwiftBuild.run(name, in: cwd, verbose: true)
        } else {
            build = await SwiftBuild.step(name, in: cwd)
            build.printReport()
        }
        guard build.succeeded else {
            RoostUI.noora.error(.alert(
                "\(Self.failure(build))",
                takeaways: ["Fix \(build.count == nil ? "what swift build reported" : "the errors above"), then run \(.command("roost build")) again."]
            ))
            throw ExitCode.failure
        }
        if verbose {
            RoostUI.noora.success(.alert("Built \(.primary(name))\(build.count.map { " with \($0)" } ?? "")."))
        } else if let count = build.count {
            print(RoostUI.paint(.muted, "Built with \(count)."))
        }
    }

    /// Runs Tailwind once over `Public/css/input.css`, and returns whether it succeeded.
    private static func compileTailwind(_ binary: String, in cwd: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-i", "Public/css/input.css", "-o", "Public/css/app.css", "--minify"]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        // Tailwind prints its banner and timing on standard error; only a failure's message matters.
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do { try process.run() } catch { return false }
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 { FileHandle.standardError.write(message) }
        return process.terminationStatus == 0
    }

    // MARK: - Watch Mode

    private func runWatchMode(cwd: String) async throws {
        guard let root = ProjectDiscovery.findRoot(from: cwd),
              let appName = ProjectDiscovery.findAppName(in: root)
        else {
            RoostUI.noora.error(.alert("Could not find Roost project"))
            throw ExitCode.failure
        }

        let processManager = ProcessManager()

        // Before the SIGINT handler, so Ctrl+C still stops a slow container start.
        let defaults = try DevelopmentEnvironment.read(root: root)
        let environment = ProcessInfo.processInfo.environment.merging(defaults) { inherited, _ in inherited }
        try DevDatabase.start(root: root, appName: appName, environment: environment)

        let session = PersistentBuild.prepare(
            root: root, product: appName, preference: persistentBuild, verbose: verbose
        )
        let watcher = FileWatcher(
            paths: [(root as NSString).appendingPathComponent("Sources")] + (session?.extraWatchPaths ?? []),
            extensions: ["swift", "esw", "hesw", "heex"]
        )
        let reuse = session == nil && !verbose && BuildStamp.isCurrent(root: root, product: appName)
        let binaryPath: String
        if let session {
            binaryPath = session.binaryPath
        } else if reuse {
            binaryPath = BuildStamp.executablePath(root: root, product: appName)
        } else {
            binaryPath = try ProcessManager.binaryPath(product: appName, root: root)
        }

        let explicitPort = self.port ?? environment["ROOST_PORT"].flatMap(Int.init)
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

        // The first build, under a progress step as `roost migrate` builds, before the server writes anything.
        let tailwind = Self.tailwindBinary(in: cwd)
        let build: SwiftBuild.Outcome
        if let tailwind, !Self.compileTailwind(tailwind, in: cwd) {
            build = SwiftBuild.Outcome(succeeded: false)
        } else if let session {
            build = session.build()
            build.printReport()
        } else if reuse {
            RoostUI.log("Reusing the current build of \(appName).")
            build = SwiftBuild.Outcome(succeeded: true)
        } else if verbose {
            build = SwiftBuild.run(appName, in: cwd, verbose: true)
        } else {
            build = await SwiftBuild.step(appName, in: cwd)
            build.printReport()
        }

        if migrate {
            guard build.succeeded else {
                RoostUI.log(Self.failure(build), .danger)
                throw ExitCode.failure
            }
            try processManager.migrate(binary: binaryPath, root: root, environment: environment)
        }
        if build.succeeded {
            if let count = build.count { RoostUI.log("Built with \(count).", .warning) }
            if let tailwind { processManager.startTailwind(binary: tailwind, cwd: cwd) }
            processManager.startServer(binary: binaryPath, port: port, cwd: root, defaults: defaults)
            RoostUI.log("Serving \(appName) at \(RoostUI.paint(.info, "http://127.0.0.1:\(port)")). Watching Sources/ for changes; Ctrl+C stops.")
        } else {
            RoostUI.log("\(Self.failure(build)) Fix it and save: roost rebuilds and starts the server.", .danger)
        }

        watcher.start(afterSuccessfulBuild: build.succeeded) { changedFiles in
            let names = changedFiles.map { $0.replacingOccurrences(of: cwd + "/", with: "") }
            RoostUI.log("\(names.count == 1 ? names[0] : "\(names.count) files") changed. Rebuilding \(appName)...")
            let rebuildStart = CFAbsoluteTimeGetCurrent()

            let rebuild = self.runBuildSync(appName, cwd: cwd, session: session)
            let rebuildDuration = CFAbsoluteTimeGetCurrent() - rebuildStart

            if rebuild.succeeded {
                processManager.stopServer()
                processManager.startServer(binary: binaryPath, port: port, cwd: root, defaults: defaults)
                RoostUI.log("\(Self.completion(rebuild, appName: appName, seconds: rebuildDuration)) Server restarted.", .success)
            } else {
                RoostUI.log(
                    "\(Self.failure(rebuild)) The previous server is still running; fix the error and save to retry.",
                    .danger)
            }
            return rebuild.succeeded
        }
    }

    /// `Rebuilt Shop with 1 warning [4.2s].`
    static func completion(_ build: SwiftBuild.Outcome, appName: String, seconds: Double) -> String {
        "Rebuilt \(appName)\(build.count.map { " with \($0)" } ?? "") [\(String(format: "%.1f", seconds))s]."
    }

    /// `Build failed: 2 errors, 1 warning.`
    static func failure(_ build: SwiftBuild.Outcome) -> String {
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

    /// A rebuild, which shows SwiftPM's step count on a line of its own: the server may write
    /// its log meanwhile, which a spinner would draw over.
    private func runBuildSync(_ appName: String, cwd: String, session: PersistentBuild?) -> SwiftBuild.Outcome {
        if let tailwindBinary = Self.tailwindBinary(in: cwd), !Self.compileTailwind(tailwindBinary, in: cwd) {
            return SwiftBuild.Outcome(succeeded: false)
        }
        let build = session?.build() ?? SwiftBuild.run(appName, in: cwd, verbose: verbose)
        build.printReport()
        return build
    }
}
