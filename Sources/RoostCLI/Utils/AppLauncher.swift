import Dispatch
import Foundation
@preconcurrency import Noora

/// Builds the app quietly when its sources changed, then runs its executable directly,
/// as `spectro migrate` does, for `roost migrate`, `roost db`, and `roost routes`.
///
/// `swift run --quiet` is not used: SwiftPM 6.4 then hides the compiler's errors, and it
/// still prints dependency resolution. Building with captured output shows nothing on
/// success and everything SwiftPM printed when the build fails. ``BuildStamp`` decides
/// whether the executable roost built last is still current.
enum AppLauncher {
    /// How long a build runs before the user is told that the app is being built.
    static let buildNotice: Duration = .seconds(2)

    /// What a launch draws on the terminal.
    enum Drawing {
        /// `App migrate`'s stream.
        case migrations
        /// `App db`'s lines, and the stream of the migrations `setup` and `reset` run.
        case database
    }

    /// Returns the exit status as a shell reports it (128 + N for signal N).
    ///
    /// - Parameters:
    ///   - drawn: Ask the app for JSON Lines and draw them.
    ///   - environment: Variables set for the app on top of roost's own.
    ///   - build: Build even when the executable is current.
    static func run(
        _ context: ProjectContext, arguments: [String], drawn: Drawing? = nil,
        environment: [String: String] = [:], build: Bool = false
    ) async throws -> Int32 {
        // Through a pipe, roost's own lines are buffered: write them before the app writes its own.
        // `nil` flushes every stream: Glibc's `stdout` is a mutable global, which Swift 6 rejects.
        fflush(nil)
        let executable: String
        switch try await built(context, force: build) {
        case .failed(let status): return status
        case .executable(let path): executable = path
        }
        let process = process(executable, arguments: arguments, in: context, environment: environment)
        guard let drawn else { return try await launch(process) }
        return try await launchDrawn(process, drawn)
    }

    /// Builds the app when needed, as ``run(_:arguments:drawn:environment:build:)`` does, then
    /// runs it with its standard output captured and returned once it exits. Its standard
    /// error passes through. A failed build returns its status and no output.
    static func output(_ context: ProjectContext, arguments: [String], build: Bool = false) async throws -> (status: Int32, output: Data) {
        fflush(nil)
        let executable: String
        switch try await built(context, force: build) {
        case .failed(let status): return (status, Data())
        case .executable(let path): executable = path
        }
        let process = process(executable, arguments: arguments, in: context)
        let output = Pipe()
        process.standardOutput = output
        let read = chunks(of: output.fileHandleForReading)
        let status = try await launch(process) { _ in
            // Only the child may hold the write end, so reading ends when it exits.
            try? output.fileHandleForWriting.close()
        }
        var data = Data()
        for await chunk in read { data.append(chunk) }
        return (status, data)
    }

    private static func process(
        _ executable: String, arguments: [String], in context: ProjectContext, environment: [String: String] = [:]
    ) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: context.root)
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        return process
    }

    enum Build {
        case executable(String)
        /// The build failed, with this exit status, after its output was written to standard error.
        case failed(Int32)
    }

    /// Builds the app unless the executable roost built last is current, and returns its path.
    static func built(_ context: ProjectContext, force: Bool = false) async throws -> Build {
        if !force, BuildStamp.isCurrent(root: context.root, product: context.appName) {
            return .executable(BuildStamp.executablePath(root: context.root, product: context.appName))
        }
        let started = Date()
        let build = try await captured(["swift", "build", "--product", context.appName], in: URL(fileURLWithPath: context.root)) { process in
            await showProgress(of: process, product: context.appName)
        }
        guard build.status == 0 else {
            reportFailure(String(decoding: build.output, as: UTF8.self), context: context)
            return .failed(build.status)
        }
        BuildStamp.record(root: context.root, product: context.appName, started: started)
        return .executable(try ProcessManager.binaryPath(product: context.appName, root: context.root))
    }

    /// Writes a failed build's errors to standard error as `roost build` shows them, or the
    /// end of what SwiftPM printed when it names none.
    private static func reportFailure(_ output: String, context: ProjectContext) {
        let diagnostics = BuildOutput.diagnostics(in: output)
        let lines = diagnostics.contains { $0.severity == .error }
            ? BuildOutput.report(diagnostics, root: SwiftBuild.base(of: diagnostics, root: context.root), paint: RoostUI.paint)
            : BuildOutput.tail(of: output)
        let hint = RoostUI.paint(.muted, "Run 'swift build --product \(context.appName)' for everything SwiftPM printed.")
        FileHandle.standardError.write(Data((lines + [hint]).map { $0 + "\n" }.joined().utf8))
    }

    /// Asks the app for JSON Lines and draws them; other output passes through.
    ///
    /// The app's standard error is held until it exits, then written unchanged:
    /// lines written under a spinner would be erased when the spinner redraws.
    private static func launchDrawn(_ process: Process, _ drawing: Drawing) async throws -> Int32 {
        process.environment?[MigrationLine.formatVariable] = "json"
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let held = chunks(of: errors.fileHandleForReading)
        let status = try await launch(process) { _ in
            // Only the child may hold the write ends, so reading ends when it exits.
            try? output.fileHandleForWriting.close()
            try? errors.fileHandleForWriting.close()
            let output = chunks(of: output.fileHandleForReading)
            switch drawing {
            case .migrations: await MigrationStreamRenderer.render(output)
            case .database: await MigrationStreamRenderer.render(output, prelude: true, text: DatabaseOutput.write)
            }
        }
        for await chunk in held { FileHandle.standardError.write(chunk) }
        return status
    }

    /// Reads a file handle on its own thread, yielding data as it arrives until end of file.
    private static func chunks(of handle: FileHandle) -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        Thread.detachNewThread {
            while case let data = handle.availableData, !data.isEmpty { continuation.yield(data) }
            continuation.finish()
        }
        return stream
    }

    /// Runs a command with its output and errors captured in a temporary file.
    ///
    /// A file, unlike a pipe, cannot fill up and stall the command while it is not read.
    static func captured(
        _ command: [String], in directory: URL, whileRunning: @escaping @Sendable (Process) async -> Void = { _ in }
    ) async throws -> (status: Int32, output: Data) {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("roost-build-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: log.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: log.path])
        }
        defer { try? FileManager.default.removeItem(at: log) }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        let status = try await launch(process, whileRunning: whileRunning)
        return (status, try Data(contentsOf: log))
    }

    /// Shows a progress step on standard error once a build outlasts ``buildNotice``.
    private static func showProgress(of process: Process, product: String) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: buildNotice)
        while process.isRunning, clock.now < deadline { try? await Task.sleep(for: .milliseconds(25)) }
        guard process.isRunning else { return }
        struct BuildFailed: Error {}
        try? await RoostUI.status.progressStep(
            message: "Building \(product)", successMessage: "Built \(product)",
            errorMessage: "Building \(product) failed", showSpinner: true
        ) { _ in
            while process.isRunning { try await Task.sleep(for: .milliseconds(25)) }
            if process.terminationReason != .exit || process.terminationStatus != 0 { throw BuildFailed() }
        }
    }

    /// Runs a process with SIGINT and SIGTERM forwarded to it.
    private static func launch(
        _ process: Process, whileRunning: (@Sendable (Process) async -> Void)? = nil
    ) async throws -> Int32 {
        // A signal that arrived between two children stops the launch here.
        if let pending = signals.attach(process) { return 128 + pending }
        defer { signals.detach() }
        let (terminations, terminated) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { child in
            terminated.yield(child.terminationReason == .uncaughtSignal ? 128 + child.terminationStatus : child.terminationStatus)
            terminated.finish()
        }
        do {
            // Swift's Linux worker threads block signals, and Process passes that mask on;
            // the child must receive the signals forwarded to it.
            var emptyMask = sigset_t()
            var previousMask = sigset_t()
            sigemptyset(&emptyMask)
            pthread_sigmask(SIG_SETMASK, &emptyMask, &previousMask)
            defer { pthread_sigmask(SIG_SETMASK, &previousMask, nil) }
            // Select Foundation's synchronous overload while this thread's signal mask is active.
            let start: () throws -> Void = process.run
            try start()
        }
        signals.started()
        await whileRunning?(process)
        for await status in terminations { return status }
        return process.terminationStatus
    }

    private static let signals = SignalForwarder()
}

/// Forwards SIGINT and SIGTERM to the process group of the child being launched.
///
/// Foundation starts a Process in its own process group, so the child does not receive
/// a terminal's Ctrl+C itself. Installed once and never removed: on Linux, libdispatch
/// installs its handler only for the first source of a signal.
// `lock` guards `child` and `pending`: the handlers run on `queue`, launches elsewhere.
private final class SignalForwarder: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Process?
    private var pending: Int32?
    private var sources: [any DispatchSourceSignal] = []

    init() {
        // Caught dispositions reset on exec; SIG_IGN would be inherited by the
        // Linux child and make forwarded termination signals ineffective.
        signal(SIGINT) { _ in }
        signal(SIGTERM) { _ in }
        let queue = DispatchQueue(label: "roost.migrate-signals")
        sources = [SIGINT, SIGTERM].map { number -> any DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { self.received(number) }
            source.resume()
            return source
        }
    }

    private func received(_ number: Int32) {
        lock.withLock {
            if let child, child.isRunning { kill(-child.processIdentifier, number) }
            else if pending == nil { pending = number }
        }
    }

    /// Targets `process`, or returns a signal that arrived while no child was running.
    func attach(_ process: Process) -> Int32? {
        lock.withLock {
            if let pending { return pending }
            child = process
            return nil
        }
    }

    /// Delivers a signal that arrived while the attached child was being spawned.
    func started() {
        lock.withLock {
            if let pending, let child, child.isRunning { kill(-child.processIdentifier, pending) }
        }
    }

    func detach() { lock.withLock { child = nil } }
}
