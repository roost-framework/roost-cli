import Foundation

/// Runs `swift build` for `roost build` and `roost server`, and shows the compiler's
/// diagnostics without the rest of what SwiftPM prints.
enum SwiftBuild {
    struct Outcome: Sendable {
        var succeeded: Bool
        /// The errors and warnings shown, as in `2 errors, 1 warning`. `nil` without any.
        var count: String?
        /// The diagnostics to print, or the end of SwiftPM's output when a build failed without one.
        var report: [String] = []
        var hasCompilerError = false

        func printReport() {
            for line in report { print(line) }
            // Through a pipe these lines are buffered: write them before the caller reports on standard error.
            fflush(nil)
        }
    }

    /// Builds the package in `root`, and returns the report to print.
    ///
    /// `verbose` leaves the terminal to `swift build`, which then prints everything itself.
    /// `progress` receives the step count, such as `12/340`, as SwiftPM prints it; without
    /// it, a terminal shows the count on a line of its own.
    static func run(
        _ product: String, in root: String, verbose: Bool, scratch: String? = nil, progress: ((String) -> Void)? = nil
    ) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", "build"] + (scratch.map { ["--scratch-path", $0, "--product", product] } ?? [])
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        let pipe = Pipe()
        if !verbose {
            process.standardOutput = pipe
            process.standardError = pipe
        }
        let started = Date()
        do {
            try process.run()
        } catch {
            RoostUI.log("Could not run swift build: \(error.localizedDescription)", .danger)
            return Outcome(succeeded: false)
        }
        // Both output modes wait for SwiftPM before returning. Share successful builds
        // with the next server, migration, database or routes command.
        defer {
            if scratch == nil, process.terminationStatus == 0 {
                BuildStamp.record(root: root, product: product, started: started)
            }
        }
        guard !verbose else {
            process.waitUntilExit()
            return Outcome(succeeded: process.terminationStatus == 0)
        }

        // Only the build may hold the write end, so reading ends when it exits.
        try? pipe.fileHandleForWriting.close()
        let live = progress == nil && isatty(STDOUT_FILENO) != 0
        var output = Data()
        while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
            output += chunk
            let lines = String(decoding: chunk, as: UTF8.self).split(separator: "\n")
            if let step = lines.reversed().lazy.compactMap(BuildOutput.progress).first {
                if let progress { progress(step) } else if live { show(RoostUI.paint(.muted, "  Building \(step)")) }
            }
        }
        if live { show("") }
        process.waitUntilExit()
        let succeeded = process.terminationStatus == 0

        return outcome(succeeded: succeeded, output: output, root: root)
    }

    static func outcome(succeeded: Bool, output: Data, root: String) -> Outcome {
        let text = String(decoding: output, as: UTF8.self)
        let diagnostics = BuildOutput.diagnostics(in: text)
        let base = base(of: diagnostics, root: root)
        var report = BuildOutput.report(diagnostics, root: base, paint: RoostUI.paint)
        let hasCompilerError = diagnostics.contains { $0.severity == .error }
        if !succeeded, !hasCompilerError {
            report += BuildOutput.tail(of: text)
            report.append(RoostUI.paint(.muted, "Run again with --verbose for everything swift build printed."))
        }
        return Outcome(succeeded: succeeded, count: BuildOutput.count(diagnostics, root: base),
                       report: report, hasCompilerError: hasCompilerError)
    }

    /// Builds `product` under a progress step on standard error, as `roost migrate` builds the
    /// app: `✔ Built Shop [4.2s]`, or `⨯ Building Shop failed`. The report is left to print.
    static func step(_ product: String, in root: String, rebuild: Bool = false) async -> Outcome {
        struct Failed: Error { let outcome: Outcome }
        let (doing, done) = rebuild ? ("Rebuilding", "Rebuilt") : ("Building", "Built")
        // Off a terminal, Noora prints each update on a line of its own: leave the count out there.
        let counting = isatty(STDERR_FILENO) != 0
        do {
            return try await RoostUI.status.progressStep(
                message: "\(doing) \(product)", successMessage: "\(done) \(product)",
                errorMessage: "\(doing) \(product) failed", showSpinner: true
            ) { update in
                let outcome = run(product, in: root, verbose: false, progress: counting ? { update("\(doing) \(product) \($0)") } : nil)
                if !outcome.succeeded { throw Failed(outcome: outcome) }
                return outcome
            }
        } catch let failed as Failed {
            return failed.outcome
        } catch {
            return Outcome(succeeded: false)
        }
    }

    /// The path the compiler names `root` by in `diagnostics`: its real path, which a
    /// symbolic link in `root` hides, or `root` itself.
    static func base(of diagnostics: [BuildDiagnostic], root: String) -> String {
        let real = realpath(root, nil).map { path in
            defer { free(path) }
            return String(cString: path)
        }
        return [real, root].compactMap { $0 }.first { base in
            diagnostics.contains { $0.path.hasPrefix(base + "/") }
        } ?? root
    }

    /// Replaces the terminal's current line with `text`, and leaves the cursor on it.
    private static func show(_ text: String) {
        print("\r\u{1B}[2K\(text)", terminator: "")
        // `nil` flushes every stream: Glibc's `stdout` is a mutable global, which Swift 6 rejects.
        fflush(nil)
    }
}
