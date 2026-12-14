import Foundation

/// A compiler diagnostic found in what `swift build` printed.
struct BuildDiagnostic: Equatable {
    enum Severity: String {
        case error, warning
    }

    var severity: Severity
    var path: String
    var line: Int
    var column: Int
    var message: String
    /// The code excerpt and the notes the compiler printed under the diagnostic.
    var excerpt: [String] = []
}

/// Reads `swift build`'s output, which mixes compiler diagnostics with SwiftPM's
/// own lines: progress, the failed command lines, and warnings about its build directory.
enum BuildOutput {
    /// The diagnostics in `output`, each one once, in the order the compiler printed them.
    static func diagnostics(in output: String) -> [BuildDiagnostic] {
        var diagnostics: [BuildDiagnostic] = []
        // Whether the lines that follow belong to the last diagnostic, or to one that was dropped as a repeat.
        var open = false, repeated = false
        for line in plain(output).split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if let header = header(line) {
                if let severity = BuildDiagnostic.Severity(rawValue: header.kind) {
                    let diagnostic = BuildDiagnostic(
                        severity: severity, path: header.path, line: header.line, column: header.column,
                        message: header.message)
                    repeated = diagnostics.contains { $0.sameLocation(as: diagnostic) }
                    if !repeated { diagnostics.append(diagnostic) }
                    open = true
                } else if open, !repeated {
                    // A note belongs to the diagnostic above it.
                    diagnostics[diagnostics.count - 1].excerpt.append(line)
                }
            } else if open, isExcerpt(line) {
                if !repeated { diagnostics[diagnostics.count - 1].excerpt.append(line) }
            } else {
                open = false
            }
        }
        return diagnostics
    }

    /// The lines to show for a build: errors with their excerpt, then warnings without it.
    ///
    /// Paths are relative to `root`. Warnings from outside `root` and from
    /// `.build/checkouts` are left out, because the app's author can't fix them.
    static func report(_ diagnostics: [BuildDiagnostic], root: String, paint: Paint) -> [String] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        func relative(_ text: String) -> String { text.replacingOccurrences(of: prefix, with: "") }
        // A shared template basename gets a unique link for Swift's #fileID.
        // Show the app file that the developer can edit.
        func source(_ path: String) -> String {
            if path.contains("/ESWSourceLinks/"),
               let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                return relative(target)
            }
            return relative(path)
        }
        var lines: [String] = []
        for error in diagnostics where error.severity == .error {
            lines.append("\(paint(.danger, "error:")) \(error.message)")
            lines.append("  \(paint(.muted, source(error.path) + ":\(error.line):\(error.column)"))")
            lines += error.excerpt.map { "  " + relative($0) }
            lines.append("")
        }
        for warning in warnings(in: diagnostics, root: root) {
            lines.append("\(paint(.warning, "warning:")) \(warning.message)")
            lines.append("  \(paint(.muted, source(warning.path) + ":\(warning.line):\(warning.column)"))")
        }
        return lines
    }

    /// The warnings in the app's own code.
    static func warnings(in diagnostics: [BuildDiagnostic], root: String) -> [BuildDiagnostic] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return diagnostics.filter {
            $0.severity == .warning && $0.path.hasPrefix(prefix)
                && !$0.path.hasPrefix(prefix + ".build/checkouts/")
                && !$0.path.hasPrefix(prefix + ".build/roost/session/checkouts/")
        }
    }

    /// One line that counts the errors and warnings, such as `2 errors, 1 warning`. `nil` without any.
    static func count(_ diagnostics: [BuildDiagnostic], root: String) -> String? {
        func counted(_ count: Int, _ noun: String) -> String? {
            count == 0 ? nil : "\(count) \(noun)\(count == 1 ? "" : "s")"
        }
        let parts = [
            counted(diagnostics.count { $0.severity == .error }, "error"),
            counted(warnings(in: diagnostics, root: root).count, "warning"),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// The end of a failed build's output, for a failure without a compiler diagnostic, such as a linker error.
    ///
    /// It leaves out progress lines and the command lines SwiftPM prints, which run to thousands of characters.
    static func tail(of output: String, lines count: Int = 15) -> [String] {
        let kept = plain(output).split(separator: "\n").map(String.init).filter { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return !text.isEmpty && text.count <= 300 && !text.hasPrefix("[") && !text.hasPrefix("Building for")
                && !text.hasPrefix("Failed frontend command") && !text.hasPrefix("warning: Stale file")
                && text != "error: Build failed"
        }
        return Array(kept.suffix(count))
    }

    /// The step count of a SwiftPM progress line, such as `12/340` for `[12/340] Compiling App Post.swift`.
    static func progress(_ line: Substring) -> String? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let steps = line[line.index(after: line.startIndex)..<close].split(separator: "/")
        guard steps.count == 2, let done = Int(steps[0].trimmingCharacters(in: .whitespaces)),
            let total = Int(steps[1].trimmingCharacters(in: .whitespaces))
        else { return nil }
        return "\(done)/\(total)"
    }

    /// `text` without the escape sequences that colour it or make part of it a link.
    static func plain(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var scalars = text.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            guard scalar == "\u{1B}" else {
                result.append(scalar)
                continue
            }
            switch scalars.next() {
            case "[":
                // A control sequence ends with a letter.
                while let next = scalars.next(), !(0x40...0x7E).contains(next.value) {}
            case "]":
                // An operating system command, which links use, ends with BEL or with ESC and a backslash.
                while let next = scalars.next(), next != "\u{07}" {
                    if next == "\u{1B}" {
                        _ = scalars.next()
                        break
                    }
                }
            default:
                break
            }
        }
        return String(result)
    }

    /// The parts of a `path:line:column: kind: message` line.
    private static func header(_ line: String) -> (path: String, line: Int, column: Int, kind: String, message: String)? {
        let found = ["error", "warning", "note"].compactMap { kind in
            line.range(of: ": \(kind): ").map { (kind: kind, marker: $0) }
        }.sorted { $0.marker.lowerBound < $1.marker.lowerBound }
        for (kind, marker) in found {
            let location = line[..<marker.lowerBound].split(separator: ":", omittingEmptySubsequences: false)
            guard location.count >= 3, let column = Int(location[location.count - 1]),
                let number = Int(location[location.count - 2])
            else { continue }
            let path = location.dropLast(2).joined(separator: ":")
            guard !path.isEmpty else { continue }
            var message = String(line[marker.upperBound...])
            // Swift ends some messages with the diagnostic's group, as in `[#DeprecatedDeclaration]`.
            if message.hasSuffix("]"), let group = message.range(of: " [#", options: .backwards) {
                message = String(message[..<group.lowerBound])
            }
            return (path, number, column, kind, message)
        }
        return nil
    }

    /// Whether `line` is part of a code excerpt: an optional line number, then `|`.
    private static func isExcerpt(_ line: String) -> Bool {
        var rest = line.drop(while: { $0 == " " })
        let digits = rest.prefix(while: \.isNumber)
        rest = rest.dropFirst(digits.count)
        if !digits.isEmpty, rest.first == " " { rest = rest.dropFirst() }
        return rest.first == "|"
    }
}

extension BuildDiagnostic {
    /// Whether `other` is the same diagnostic, which the compiler can print once for each step that met it.
    fileprivate func sameLocation(as other: BuildDiagnostic) -> Bool {
        severity == other.severity && path == other.path && line == other.line && column == other.column
            && message == other.message
    }
}
