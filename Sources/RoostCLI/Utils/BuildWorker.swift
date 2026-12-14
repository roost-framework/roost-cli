import Foundation

/// Line protocol with the build service in a separate roost process,
/// with a single outstanding request. Keep diagnostics off the reply pipe so
/// a compiler error larger than the pipe buffer cannot block the worker.
final class BuildWorker {
    struct Unavailable: Error {}
    let plan: SessionPlan
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors: FileHandle

    init(cli: URL, root: String, toolchain: String, plan: SessionPlan, errors: FileHandle) throws {
        self.errors = errors
        self.plan = plan
        process.executableURL = cli
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        process.arguments = ["--roost-build-session", toolchain, plan.manifest, plan.request]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        #if os(macOS)
        // If the worker exits between two saves, the write must fail without killing roost.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw Unavailable() }
        #endif
        try clearErrors()
        try process.run()
        guard try reply(timeout: 30_000) == "ready" else { throw Unavailable() }
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            var fd = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            if poll(&fd, 1, 1_000) <= 0, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
        }
        try? clearErrors()
    }

    func build(root: String) throws -> SwiftBuild.Outcome {
        guard process.isRunning else { throw Unavailable() }
        try clearErrors()
        try input.fileHandleForWriting.write(contentsOf: Data("build\n".utf8))
        let status = try reply(timeout: 600_000)
        try errors.seek(toOffset: 0)
        let data = try errors.readToEnd() ?? Data()
        try clearErrors()
        guard status == "ok" || status == "failed" else { throw Unavailable() }
        let outcome = SwiftBuild.outcome(succeeded: status == "ok", output: data, root: root)
        // A compiler error belongs to the user. An unexplained failure (for
        // example a missing cached task) gets one authoritative SwiftPM build.
        if !outcome.succeeded, !outcome.hasCompilerError { throw Unavailable() }
        return outcome
    }

    private func clearErrors() throws {
        try errors.truncate(atOffset: 0)
        try errors.seek(toOffset: 0)
    }

    private func reply(timeout: Int32) throws -> String {
        let handle = output.fileHandleForReading
        var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var line = Data()
        while line.count < 32 {
            guard poll(&fd, 1, timeout) == 1 else { throw Unavailable() }
            let chunk = handle.availableData
            guard !chunk.isEmpty else { throw Unavailable() }
            line.append(chunk)
            if line.last == 10 { return String(decoding: line.dropLast(), as: UTF8.self) }
        }
        throw Unavailable()
    }
}
