import ArgumentParser
import Foundation

/// Finds the word a mistyped command was meant to be, as git and cargo do.
enum Suggestion {
    /// The candidate closest to `word`, or `nil` when none is close enough to be what was meant.
    ///
    /// A candidate is close when a few edits turn `word` into it, one for each three
    /// letters of the shorter and at least one, as `rolback` for `rollback`, or when the
    /// two start alike, as `migrat` or `migrations` and `migrate`.
    static func closest(to word: String, in candidates: [String]) -> String? {
        let word = word.lowercased()
        let close = candidates.compactMap { candidate -> (candidate: String, distance: Int, prefix: Int)? in
            let lowered = candidate.lowercased()
            let distance = editDistance(word, lowered)
            let prefix = zip(word, lowered).prefix { $0 == $1 }.count
            let near = distance <= max(1, min(word.count, lowered.count) / 3)
            // Four letters in common, or all of a short word: `gen` for `generate`.
            let sharesStart = prefix >= min(4, word.count, lowered.count) && prefix >= 3
            return near || sharesStart ? (candidate, distance, prefix) : nil
        }
        return close.min { ($0.distance, -$0.prefix) < ($1.distance, -$1.prefix) }?.candidate
    }

    /// The optimal string alignment distance: insertions, deletions, substitutions, and
    /// swaps of two neighbouring letters, as in `statsu` for `status`, each count as one.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { table[i][0] = i }
        for j in 0...b.count { table[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                table[i][j] = min(table[i - 1][j] + 1, table[i][j - 1] + 1, table[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    table[i][j] = min(table[i][j], table[i - 2][j - 2] + 1)
                }
            }
        }
        return table[a.count][b.count]
    }
}

/// Catches a mistyped subcommand before ArgumentParser parses the arguments.
///
/// ArgumentParser reports `roost migrations` as an unexpected argument without naming
/// `migrate`, and `roost migrations --help` prints the root help as if nothing were wrong.
enum CommandSuggestions {
    struct UnknownCommand: Error, CustomStringConvertible {
        /// The commands before the unknown word, as in `roost gen`.
        let path: [String]
        let word: String
        /// The name the suggestion is known by, and the command it stands for when that is an alias.
        let suggestion: (name: String, command: String?)?

        var description: String {
            let kind = path.count > 1 ? "\(path.dropFirst().joined(separator: " ")) command" : "command"
            var message = "Unknown \(kind) '\(word)'."
            if let (name, command) = suggestion {
                message += " Did you mean '\(name)'\(command.map { " (\($0))" } ?? "")?"
            }
            return message
        }

        /// The message, usage, and pointer to help, laid out like ArgumentParser's own errors.
        var report: String {
            let command = path.joined(separator: " ")
            return "Error: \(self)\nUsage: \(command) <subcommand>\n  See '\(command) --help' for more information.\n"
        }
    }

    /// Checks each word that names a subcommand, under `root`, and rewrites `<group> help
    /// [<command>]` as `help <group> [<command>]`, which ArgumentParser understands.
    ///
    /// The first word after a command with subcommands, unless it is an option, must name
    /// one of them: roost's default subcommands, such as `migrate up`, take no arguments.
    /// Options, and what follows a command without subcommands, are left to ArgumentParser.
    static func check(_ arguments: [String], root: any ParsableCommand.Type) throws(UnknownCommand) -> [String] {
        // `roost help migrations` names the command that `roost migrations` would.
        let asksForHelp = arguments.first == "help"
        var command = root
        var path = [root._commandName]
        var index = asksForHelp ? 1 : 0
        while index < arguments.count, !command.configuration.subcommands.isEmpty {
            let word = arguments[index]
            if word.hasPrefix("-") || (asksForHelp && word == "help") { break }
            if word == "help" {
                return try check(["help"] + arguments[..<index] + arguments[(index + 1)...], root: root)
            }
            let subcommands = command.configuration.subcommands
            guard let next = subcommands.first(where: { $0._commandName == word || $0.configuration.aliases.contains(word) }) else {
                throw UnknownCommand(path: path, word: word, suggestion: suggestion(for: word, among: subcommands))
            }
            command = next
            path.append(next._commandName)
            index += 1
        }
        return arguments
    }

    /// The visible subcommand, or alias, closest to `word`.
    static func suggestion(for word: String, among subcommands: [any ParsableCommand.Type]) -> (name: String, command: String?)? {
        let visible = subcommands.filter { $0.configuration.shouldDisplay }
        var names: [(name: String, command: String?)] = []
        for command in visible {
            names.append((command._commandName, nil))
            names += command.configuration.aliases.map { ($0, command._commandName) }
        }
        guard let closest = Suggestion.closest(to: word, in: names.map(\.name)) else { return nil }
        return names.first { $0.name == closest }
    }
}
