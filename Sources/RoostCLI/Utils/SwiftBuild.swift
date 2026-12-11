import Foundation

/// Runs `swift build` for `roost build` and `roost server`, and shows the compiler's
/// diagnostics without the rest of what SwiftPM prints.
enum SwiftBuild {
    struct Outcome {
        var succeeded: Bool
        /// The errors and warnings shown, as in `2 errors, 1 warning`. `nil` without any.
        var count: String?
    }

    /// Builds the package in `root`.
    ///
    /// `verbose` leaves the terminal to `swift build`, which then prints everything itself.
    static func run(in root: String, verbose: Bool) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", "build"]
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        let pipe = Pipe()
        if !verbose {
            process.standardOutput = pipe
            process.standardError = pipe
        }
        do {
            try process.run()
        } catch {
            RoostUI.log("Could not run swift build: \(error.localizedDescription)", .danger)
            return Outcome(succeeded: false)
        }
        guard !verbose else {
            process.waitUntilExit()
            return Outcome(succeeded: process.terminationStatus == 0)
        }

        // Only the build may hold the write end, so reading ends when it exits.
        try? pipe.fileHandleForWriting.close()
        let live = isatty(STDOUT_FILENO) != 0
        var output = Data()
        while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
            output += chunk
            let lines = String(decoding: chunk, as: UTF8.self).split(separator: "\n")
            if live, let step = lines.reversed().lazy.compactMap(BuildOutput.progress).first {
                show(RoostUI.paint(.muted, "  Building \(step)"))
            }
        }
        if live { show("") }
        process.waitUntilExit()
        let succeeded = process.terminationStatus == 0

        let text = String(decoding: output, as: UTF8.self)
        let diagnostics = BuildOutput.diagnostics(in: text)
        let base = base(of: diagnostics, root: root)
        for line in BuildOutput.report(diagnostics, root: base, paint: RoostUI.paint) { print(line) }
        if !succeeded, !diagnostics.contains(where: { $0.severity == .error }) {
            for line in BuildOutput.tail(of: text) { print(line) }
            print(RoostUI.paint(.muted, "Run again with --verbose for everything swift build printed."))
        }
        // Through a pipe these lines are buffered: write them before the caller reports on standard error.
        fflush(nil)
        return Outcome(succeeded: succeeded, count: BuildOutput.count(diagnostics, root: base))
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
