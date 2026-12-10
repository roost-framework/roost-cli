import Dispatch
import Foundation
@preconcurrency import Noora

/// Builds the app quietly, then runs its executable directly, as `spectro migrate` does.
///
/// `swift run --quiet` is not used: SwiftPM 6.4 then hides the compiler's errors, and it
/// still prints dependency resolution. Building with captured output shows nothing on
/// success and everything SwiftPM printed when the build fails.
enum MigrationLauncher {
    /// How long a build runs before the user is told that the app is being built.
    static let buildNotice: Duration = .seconds(2)

    /// Returns the exit status as a shell reports it (128 + N for signal N).
    static func run(_ context: ProjectContext, arguments: [String], drawn: Bool) async throws -> Int32 {
        let root = URL(fileURLWithPath: context.root)
        // Through a pipe, roost's own lines are buffered: write them before the app writes its own.
        // `nil` flushes every stream: Glibc's `stdout` is a mutable global, which Swift 6 rejects.
        fflush(nil)
        let build = try await captured(["swift", "build", "--product", context.appName], in: root) { process in
            await showProgress(of: process, product: context.appName)
        }
        guard build.status == 0 else {
            FileHandle.standardError.write(build.output)
            return build.status
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try ProcessManager.binaryPath(product: context.appName, root: context.root))
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.environment = ProcessInfo.processInfo.environment
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        return try await drawn ? launchDrawn(process) : launch(process)
    }

    /// Asks the app for JSON Lines and draws them; other output passes through.
    ///
    /// The app's standard error is held until it exits, then written unchanged:
    /// lines written under a spinner would be erased when the spinner redraws.
    private static func launchDrawn(_ process: Process) async throws -> Int32 {
        process.environment?[MigrationLine.formatVariable] = "json"
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let held = chunks(of: errors.fileHandleForReading)
        let status = try await launch(process) { _ in
            // Only the child may hold the write ends, so reading ends when it exits.
            try? output.fileHandleForWriting.close()
            try? errors.fileHandleForWriting.close()
            await MigrationStreamRenderer.render(chunks(of: output.fileHandleForReading))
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
    private static func captured(
        _ command: [String], in directory: URL, whileRunning: @escaping @Sendable (Process) async -> Void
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
            try process.run()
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
