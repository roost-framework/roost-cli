import ArgumentParser
import Foundation

/// Project defaults for the development server. Values are data, never shell commands.
enum DevelopmentEnvironment {
    static func read(root: String) throws -> [String: String] {
        let file = URL(fileURLWithPath: root).appendingPathComponent(".env.development")
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let text = try String(contentsOf: file, encoding: .utf8)
        var values: [String: String] = [:]
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let entry = line.trimmingCharacters(in: .whitespaces)
            if entry.isEmpty || entry.hasPrefix("#") { continue }
            let pair = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0].wholeMatch(of: #/[a-zA-Z_][a-zA-Z_0-9]*/#) != nil,
                  !pair[1].contains("\0") else {
                throw ValidationError(".env.development line \(index + 1) must be KEY=value")
            }
            values[String(pair[0])] = String(pair[1])
        }
        // An explicitly exported value, including an empty one, always wins.
        return values.filter { ProcessInfo.processInfo.environment[$0.key] == nil }
    }
}
