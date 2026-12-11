import Foundation

/// Moves an app's SQL migrations from `Sources/Migrations/` to a migration registry, for
/// `roost migrate convert`: the files, unchanged, to `Sources/<App>/Migrations/SQL/`, bundled
/// by Package.swift and listed in App.swift with `SQLMigrations(bundle: .module, directory: "SQL")`.
///
/// The filenames stay the same, so their IDs do, and a database that applied them
/// doesn't run them again. ``plan(root:appName:environment:)`` changes nothing, and
/// refuses an app it cannot convert safely; ``apply()`` makes the changes and
/// ``undo()`` reverts them.
struct MigrationConversion {
    /// Why an app cannot be converted, and what to do instead.
    struct Refusal: Error, CustomStringConvertible {
        let description: String
        var takeaways: [String] = []
    }

    struct Edit {
        let path: String
        let original: String
        let updated: String
    }

    static let legacyDirectory = "Sources/Migrations"
    /// Where the SQL files go, relative to the app's target: what Package.swift bundles.
    static let resource = "Migrations/SQL"

    let root: String
    let appName: String
    /// The SQL files' new paths, by their old ones, relative to `root`, in ID order.
    let moves: [(from: String, to: String)]
    /// Files `Sources/Migrations/` holds besides the migrations, which go with it.
    let removals: [(path: String, contents: Data)]
    /// Package.swift, or `nil` when there is nothing to bundle or it bundles the files already.
    let package: Edit?
    let app: Edit

    /// The migration IDs, which the registry must list after the conversion.
    var ids: [String] { moves.map { (($0.from as NSString).lastPathComponent as NSString).deletingPathExtension } }

    var sqlDirectory: String { "Sources/\(appName)/\(Self.resource)" }

    static func plan(
        root: String, appName: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws(Refusal) -> MigrationConversion {
        let manager = FileManager.default
        func full(_ path: String) -> String { (root as NSString).appendingPathComponent(path) }
        let appPath = "Sources/\(appName)/App.swift"
        guard let appSource = try? String(contentsOfFile: full(appPath), encoding: .utf8) else {
            throw Refusal(description: "\(appPath) not found.")
        }
        if ProjectDiscovery.hasMigrationRegistry(root: root, appName: appName) {
            throw Refusal(description: "\(appPath) declares a migration registry already; there is nothing to convert.")
        }
        if let resolved = ProjectDiscovery.resolvedFrameworkVersion(root: root, environment: environment),
           isVersion(resolved, olderThan: "2.3.0") {
            throw Refusal(
                description: "A migration registry needs swift-roost 2.3.0 or later; this app resolved \(resolved).",
                takeaways: ["Run 'swift package update swift-roost', then 'roost migrate convert' again."]
            )
        }
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: full(legacyDirectory), isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Refusal(description: "This app has no \(legacyDirectory)/ to convert.")
        }

        var sql: [String] = []
        var removals: [(String, Data)] = []
        let entries = ((try? manager.contentsOfDirectory(atPath: full(legacyDirectory))) ?? []).sorted()
        for entry in entries {
            let path = "\(legacyDirectory)/\(entry)"
            var isDirectory: ObjCBool = false
            manager.fileExists(atPath: full(path), isDirectory: &isDirectory)
            if !isDirectory.boolValue, [".gitkeep", ".DS_Store"].contains(entry) {
                removals.append((path, manager.contents(atPath: full(path)) ?? Data()))
            } else if !isDirectory.boolValue, entry.hasSuffix(".sql") {
                // Spectro refuses to plan another name, such as Ecto's 20240101120000_create_users.sql.
                guard entry.contains(#/^[0-9]+_.+\.sql$/#) else {
                    throw Refusal(
                        description: "\(path) is not named <epoch seconds>_<name>.sql, which a registry requires.",
                        takeaways: ["Rename it, or move it out of \(legacyDirectory)/, then run 'roost migrate convert' again."]
                    )
                }
                sql.append(entry)
            } else {
                throw Refusal(
                    description: "\(path) is not an SQL migration.",
                    takeaways: ["Move it out of \(legacyDirectory)/, then run 'roost migrate convert' again."]
                )
            }
        }

        let target = "Sources/\(appName)/\(resource)"
        if manager.fileExists(atPath: full(target)), !((try? manager.contentsOfDirectory(atPath: full(target))) ?? []).isEmpty {
            throw Refusal(
                description: "\(target)/ exists and isn't empty; the registry would bundle its files with the migrations.",
                takeaways: ["Move its files elsewhere, then run 'roost migrate convert' again."]
            )
        }

        let updatedApp = try AppSwiftEdit.addingRegistry(to: appSource, appName: appName, sqlDirectory: sql.isEmpty ? nil : "SQL")
        var package: Edit?
        if !sql.isEmpty {
            guard let manifest = try? String(contentsOfFile: full("Package.swift"), encoding: .utf8) else {
                throw Refusal(description: "Package.swift not found.")
            }
            let updated = try PackageSwiftEdit.addingResource(".copy(\"\(resource)\")", toTarget: appName, in: manifest)
            if updated != manifest { package = Edit(path: "Package.swift", original: manifest, updated: updated) }
        }
        return MigrationConversion(
            root: root, appName: appName,
            moves: sql.map { ("\(legacyDirectory)/\($0)", "\(target)/\($0)") },
            removals: removals, package: package,
            app: Edit(path: appPath, original: appSource, updated: updatedApp)
        )
    }

    /// The changes, in the words that ``apply()`` reports them, relative to `root`.
    var steps: [(verb: String, path: String)] {
        var steps: [(verb: String, path: String)] = moves.map { ("move", "\($0.from) → \($0.to)") }
        steps += removals.map { ("remove", $0.path) }
        steps.append(("remove", "\(Self.legacyDirectory)/"))
        if let package { steps.append(("update", package.path)) }
        steps.append(("update", app.path))
        return steps
    }

    /// Moves the files and writes the edits. On failure, reverts what it did, then throws.
    func apply() throws {
        do {
            let manager = FileManager.default
            if !moves.isEmpty { try manager.createDirectory(atPath: full(sqlDirectory), withIntermediateDirectories: true) }
            for move in moves { try manager.moveItem(atPath: full(move.from), toPath: full(move.to)) }
            for removal in removals { try manager.removeItem(atPath: full(removal.path)) }
            // Only an empty directory is removed: a file that appeared since the plan stays.
            let left = try manager.contentsOfDirectory(atPath: full(Self.legacyDirectory))
            guard left.isEmpty else {
                throw Refusal(description: "\(Self.legacyDirectory)/ holds \(left.sorted().joined(separator: ", ")), which appeared during the conversion.")
            }
            try manager.removeItem(atPath: full(Self.legacyDirectory))
            for edit in [package, app].compactMap({ $0 }) {
                try edit.updated.write(toFile: full(edit.path), atomically: true, encoding: .utf8)
            }
        } catch {
            undo()
            throw error
        }
    }

    /// Puts everything back as ``plan(root:appName:environment:)`` found it. Each step is
    /// tried, whichever came before it failed, as after a failed ``apply()``.
    func undo() {
        let manager = FileManager.default
        for edit in [app, package].compactMap({ $0 }) {
            try? edit.original.write(toFile: full(edit.path), atomically: true, encoding: .utf8)
        }
        try? manager.createDirectory(atPath: full(Self.legacyDirectory), withIntermediateDirectories: true)
        for removal in removals where !manager.fileExists(atPath: full(removal.path)) {
            _ = manager.createFile(atPath: full(removal.path), contents: removal.contents)
        }
        for move in moves where manager.fileExists(atPath: full(move.to)) {
            try? manager.moveItem(atPath: full(move.to), toPath: full(move.from))
        }
        // The directories the conversion created, only when nothing else is in them.
        for directory in [sqlDirectory, "Sources/\(appName)/Migrations"] {
            if (try? manager.contentsOfDirectory(atPath: full(directory)))?.isEmpty == true {
                try? manager.removeItem(atPath: full(directory))
            }
        }
    }

    private func full(_ path: String) -> String { (root as NSString).appendingPathComponent(path) }
}

/// Declares the migration registry in App.swift, in the shape `roost new` writes it.
enum AppSwiftEdit {
    static func addingRegistry(to source: String, appName: String, sqlDirectory: String?) throws(MigrationConversion.Refusal) -> String {
        let byHand = ProjectTemplates.migrationRegistry(indent: "    ", sqlDirectory: sqlDirectory)
        let takeaways = ["Add this to the app's struct in App.swift, then run 'roost migrate plan' to check it:\n\(byHand)"]
        if source.contains(#/(?m)^\s*(public\s+)?(var|let)\s+migrations\b/#) {
            throw .init(
                description: "App.swift declares migrations, but not as 'var migrations: MigrationRegistry?'.",
                takeaways: ["Declare it as 'var migrations: MigrationRegistry?', with the '?', or remove it, then run 'roost migrate convert' again."]
            )
        }
        let declaration = try! Regex("(?m)^([ \\t]*)(public\\s+)?struct\\s+\(NSRegularExpression.escapedPattern(for: appName))\\s*:[^{]*\\bRoostApp\\b[^{]*\\{[ \\t]*\\n")
        let matches = source.matches(of: declaration)
        guard matches.count == 1, let match = matches.first else {
            throw .init(description: "App.swift doesn't declare 'struct \(appName): RoostApp {' as roost expects.", takeaways: takeaways)
        }
        let structIndent = String(source[match.range].prefix { $0 == " " || $0 == "\t" })
        // The members' indentation, from the first member; four spaces in an empty struct.
        let body = source[match.range.upperBound...]
        let firstMember = body.split(separator: "\n", omittingEmptySubsequences: true)
            .first { !$0.allSatisfy(\.isWhitespace) }
            .map { String($0.prefix { $0 == " " || $0 == "\t" }) }
        let indent = firstMember.flatMap { $0.count > structIndent.count ? $0 : nil } ?? structIndent + "    "
        let unit = String(indent.dropFirst(structIndent.count))
        let registry = ProjectTemplates.migrationRegistry(indent: indent, unit: unit, sqlDirectory: sqlDirectory)

        // After `let database` when it fits on one line, as `roost new` writes it; else first in the struct.
        let databaseLine = try! Regex("(?m)^[ \\t]*(public\\s+)?(let|var)\\s+database\\s*:[^\\n]*\\n")
        if let database = body.firstMatch(of: databaseLine),
           source[database.range].prefix(while: { $0 == " " || $0 == "\t" }) == indent, balanced(source[database.range]) {
            return insert(registry, at: database.range.upperBound, in: source, blankBefore: true)
        }
        return insert(registry, at: match.range.upperBound, in: source, blankBefore: false)
    }

    /// Inserts `block` as lines of their own at `index`, the start of a line, separated from
    /// the next member by a blank line, and from the line before when `blankBefore`. A blank
    /// line already there serves.
    private static func insert(_ block: String, at index: String.Index, in source: String, blankBefore: Bool) -> String {
        var index = index
        var text = block + "\n\n"
        let nextLine = source[index...].prefix { $0 != "\n" }
        if index < source.endIndex, nextLine.allSatisfy(\.isWhitespace) {
            if blankBefore {
                index = source[index...].firstIndex(of: "\n").map(source.index(after:)) ?? source.endIndex
            } else {
                text = block + "\n"
            }
        } else if blankBefore {
            text = "\n" + text
        }
        return String(source[..<index]) + text + source[index...]
    }

    private static func balanced(_ line: Substring) -> Bool {
        var depth = 0
        for character in line {
            if "([{".contains(character) { depth += 1 }
            if ")]}".contains(character) { depth -= 1 }
        }
        return depth == 0
    }
}

/// Adds a resource to the app's executable target in Package.swift.
enum PackageSwiftEdit {
    /// The arguments of `.target` and `.executableTarget` that follow `resources:`, in order.
    static let argumentsAfterResources = [
        "publicHeadersPath", "packageAccess", "cSettings", "cxxSettings", "swiftSettings", "linkerSettings", "plugins",
    ]

    static func addingResource(_ resource: String, toTarget name: String, in manifest: String) throws(MigrationConversion.Refusal) -> String {
        let byHand = MigrationConversion.Refusal(
            description: "Package.swift's .executableTarget(name: \"\(name)\") isn't laid out as roost expects.",
            takeaways: ["Add 'resources: [\(resource)]' to it, after 'dependencies:', then run 'roost migrate convert' again."]
        )
        let text = Array(manifest)
        guard let target = executableTarget(named: name, in: text) else { throw byHand }
        let arguments = topLevelLabels(in: text, from: target.open + 1, to: target.close)
        if arguments.contains(where: { $0.label == "path" }) {
            throw .init(
                description: "Package.swift gives the \(name) target a path of its own.",
                takeaways: ["Move \(MigrationConversion.legacyDirectory)'s files to Migrations/SQL in the target's directory, add 'resources: [\(resource)]' to the target and 'SQLMigrations(bundle: .module, directory: \"SQL\")' to App.swift's registry by hand."]
            )
        }
        guard let first = arguments.first, first.label == "name", let labelIndent = indentation(before: first.start, in: text) else { throw byHand }
        let targetIndent = indentation(ofLineContaining: target.open, in: text)
        let unit = labelIndent.count > targetIndent.count ? String(labelIndent.dropFirst(targetIndent.count)) : "    "

        if let resources = arguments.first(where: { $0.label == "resources" }) {
            guard let open = text[resources.start..<target.close].firstIndex(of: "["), let close = matching(open, in: text) else { throw byHand }
            let elements = String(text[(open + 1)..<close])
            if elements.contains(resource) { return manifest }
            let trimmed = elements.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return splice(text, open + 1, close, "\n\(labelIndent)\(unit)\(resource),\n\(labelIndent)")
            }
            guard let last = text[(open + 1)..<close].lastIndex(where: { !$0.isWhitespace }) else { throw byHand }
            let comma = text[last] == "," ? "" : ","
            if elements.contains("\n") {
                let itemIndent = indentation(ofLineContaining: last, in: text)
                return splice(text, last + 1, last + 1, "\(comma)\n\(itemIndent)\(resource),")
            }
            return splice(text, last + 1, last + 1, "\(comma) \(resource)")
        }

        let block = "resources: [\n\(labelIndent)\(unit)\(resource),\n\(labelIndent)],"
        if let next = arguments.first(where: { argumentsAfterResources.contains($0.label) }) {
            guard indentation(before: next.start, in: text) != nil else { throw byHand }
            return splice(text, next.start, next.start, "\(block)\n\(labelIndent)")
        }
        guard let last = text[(target.open + 1)..<target.close].lastIndex(where: { !$0.isWhitespace }) else { throw byHand }
        let comma = text[last] == "," ? "" : ","
        return splice(text, last + 1, last + 1, "\(comma)\n\(labelIndent)\(block.dropLast())")
    }

    /// The parentheses of `.executableTarget(name: "<name>", ...)`.
    private static func executableTarget(named name: String, in text: [Character]) -> (open: Int, close: Int)? {
        let opener = Array(".executableTarget(")
        var index = 0
        while index + opener.count <= text.count {
            if Array(text[index..<(index + opener.count)]) == opener {
                let open = index + opener.count - 1
                if let close = matching(open, in: text) {
                    let labels = topLevelLabels(in: text, from: open + 1, to: close)
                    if let first = labels.first, first.label == "name" {
                        let value = String(text[first.start..<close]).firstMatch(of: #/^name:\s*"([^"]*)"/#)?.output.1
                        if value.map(String.init) == name { return (open, close) }
                    }
                }
            }
            index += 1
        }
        return nil
    }

    /// The labels of the arguments between `start` and `end`, outside nested brackets, strings, and comments.
    private static func topLevelLabels(in text: [Character], from start: Int, to end: Int) -> [(label: String, start: Int)] {
        var labels: [(String, Int)] = []
        var depth = 0
        var expectingLabel = true
        var index = start
        while index < end {
            let character = text[index]
            if let skipped = skipLiteralOrComment(at: index, in: text) {
                index = skipped
                continue
            }
            if "([{".contains(character) { depth += 1; expectingLabel = false }
            else if ")]}".contains(character) { depth -= 1 }
            else if character == ",", depth == 0 { expectingLabel = true }
            else if expectingLabel, depth == 0, character.isLetter {
                var end = index
                while end < text.count, text[end].isLetter || text[end].isNumber || text[end] == "_" { end += 1 }
                var colon = end
                while colon < text.count, text[colon] == " " { colon += 1 }
                if colon < text.count, text[colon] == ":" { labels.append((String(text[index..<end]), index)) }
                expectingLabel = false
                index = end
                continue
            } else if !character.isWhitespace { expectingLabel = false }
            index += 1
        }
        return labels
    }

    /// The index of the bracket that closes the one at `open`.
    private static func matching(_ open: Int, in text: [Character]) -> Int? {
        var depth = 0
        var index = open
        while index < text.count {
            if let skipped = skipLiteralOrComment(at: index, in: text) {
                index = skipped
                continue
            }
            if "([{".contains(text[index]) { depth += 1 }
            if ")]}".contains(text[index]) {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }

    /// The index after a string literal or comment that starts at `index`, if one does.
    private static func skipLiteralOrComment(at index: Int, in text: [Character]) -> Int? {
        let next = index + 1 < text.count ? text[index + 1] : nil
        if text[index] == "/", next == "/" {
            return text[index...].firstIndex(of: "\n") ?? text.count
        }
        if text[index] == "/", next == "*" {
            var end = index + 2
            while end + 1 < text.count, !(text[end] == "*" && text[end + 1] == "/") { end += 1 }
            return min(end + 2, text.count)
        }
        guard text[index] == "\"" else { return nil }
        var end = index + 1
        while end < text.count, text[end] != "\"" {
            end += text[end] == "\\" ? 2 : 1
        }
        return min(end + 1, text.count)
    }

    /// The whitespace from the start of the line to `index`, or `nil` when something else comes first.
    private static func indentation(before index: Int, in text: [Character]) -> String? {
        let lineStart = text[..<index].lastIndex(of: "\n").map { $0 + 1 } ?? 0
        let prefix = text[lineStart..<index]
        return prefix.allSatisfy({ $0 == " " || $0 == "\t" }) ? String(prefix) : nil
    }

    private static func indentation(ofLineContaining index: Int, in text: [Character]) -> String {
        let lineStart = text[..<index].lastIndex(of: "\n").map { $0 + 1 } ?? 0
        return String(text[lineStart...].prefix { $0 == " " || $0 == "\t" })
    }

    private static func splice(_ text: [Character], _ from: Int, _ to: Int, _ insertion: String) -> String {
        String(text[..<from]) + insertion + String(text[to...])
    }
}
