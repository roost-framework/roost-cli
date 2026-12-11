import Foundation

/// Draws the lines `App db` prints, such as `Created database shop_dev.`, as roost's steps.
enum DatabaseOutput {
    /// `line`, without its newline, as a step: `✔︎ Created database shop_dev`. A line `App db`
    /// doesn't print, or one of a later release, is returned unchanged.
    static func format(_ line: String, paint: Paint) -> String {
        let check = "✔︎"
        for done in ["Created database ", "Dropped database ", "Seeded "] where line.hasPrefix(done) && line.hasSuffix(".") {
            return "\(paint(.success, check)) \(done)\(paint(.brand, String(line.dropFirst(done.count).dropLast())))"
        }
        // Nothing to do: the database is already as asked.
        for suffix in [" already exists.", " does not exist."] where line.hasPrefix("Database ") && line.hasSuffix(suffix) {
            return paint(.muted, "\(check) \(line.dropLast())")
        }
        return line
    }

    /// Writes text the app printed outside its migration stream, line by line.
    static func write(_ data: Data) {
        var text = String(decoding: data, as: UTF8.self)
        let newline = text.hasSuffix("\n")
        if newline { text.removeLast() }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { format(String($0), paint: RoostUI.paint) }
        FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + (newline ? "\n" : "")).utf8))
    }
}
