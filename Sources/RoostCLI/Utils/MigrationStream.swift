import Foundation
@preconcurrency import Noora

/// One line of the JSON Lines stream that an app's `migrate up`, `down` and `status`
/// write with `SPECTRO_MIGRATION_FORMAT=json`, from Spectro 4.1 on (protocol 1, defined
/// in Spectro's docs/MIGRATIONS.md). Decoded here so roost-cli does not depend on Spectro.
enum MigrationLine: Decodable, Equatable {
    enum Direction: String, Decodable { case up, down }
    enum Status: String, Decodable { case pending, completed, failed }

    static let formatVariable = "SPECTRO_MIGRATION_FORMAT"
    static let protocolVersion = 1

    case begin(protocol: Int, command: String)
    case started(id: String, direction: Direction)
    case finished(id: String, direction: Direction, durationMs: Int)
    case summary(command: String, count: Int, durationMs: Int)
    case migration(id: String, status: Status, registered: Bool)
    /// A type from a later protocol, which readers skip.
    case unknown

    private enum Key: String, CodingKey {
        case type, `protocol`, command, id, direction, durationMs, count, status, registered
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .type) {
        case "begin":
            self = .begin(protocol: try c.decode(Int.self, forKey: .protocol), command: try c.decode(String.self, forKey: .command))
        case "started":
            self = .started(id: try c.decode(String.self, forKey: .id), direction: try c.decode(Direction.self, forKey: .direction))
        case "finished":
            self = .finished(id: try c.decode(String.self, forKey: .id), direction: try c.decode(Direction.self, forKey: .direction),
                             durationMs: try c.decode(Int.self, forKey: .durationMs))
        case "summary":
            self = .summary(command: try c.decode(String.self, forKey: .command), count: try c.decode(Int.self, forKey: .count),
                            durationMs: try c.decode(Int.self, forKey: .durationMs))
        case "migration":
            self = .migration(id: try c.decode(String.self, forKey: .id), status: try c.decode(Status.self, forKey: .status),
                              registered: try c.decode(Bool.self, forKey: .registered))
        default:
            self = .unknown
        }
    }
}

/// Splits an app's migration output into stream lines and text to pass through.
///
/// The output is a stream only if its first line is a protocol 1 `begin` line. Otherwise,
/// as from an app on an older Spectro or one that prints an error first, every byte
/// passes through unchanged as it arrives. Within a stream, a line that does not decode
/// passes through as text, and a line of an unknown type is skipped.
///
/// With `prelude`, as for `App db setup`, which creates the database before it migrates,
/// the stream may start on a later line: each line before it is text of its own.
struct MigrationStreamReader {
    enum Item: Equatable {
        case line(MigrationLine)
        case text(Data)
    }

    /// A first line longer than this is not a `begin` line; stop holding output back.
    static let firstLineLimit = 64 * 1024

    private enum State { case undecided, stream, text }
    private var state = State.undecided
    private var buffer = Data()
    private let prelude: Bool

    init(prelude: Bool = false) { self.prelude = prelude }

    /// Consumes a chunk of output and returns what is complete so far.
    mutating func feed(_ chunk: Data) -> [Item] {
        switch state {
        case .text:
            return chunk.isEmpty ? [] : [.text(chunk)]
        case .undecided:
            buffer.append(chunk)
            var items: [Item] = []
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                guard let begin = Self.decode(buffer[buffer.startIndex..<newline]),
                      case .begin(MigrationLine.protocolVersion, _) = begin else {
                    guard prelude else { return passThrough() }
                    items.append(.text(Data(buffer[buffer.startIndex...newline])))
                    buffer = Data(buffer[buffer.index(after: newline)...])
                    continue
                }
                state = .stream
                let rest = Data(buffer[buffer.index(after: newline)...])
                buffer = Data()
                return items + [.line(begin)] + feed(rest)
            }
            return buffer.count > Self.firstLineLimit ? items + passThrough() : items
        case .stream:
            buffer.append(chunk)
            var items: [Item] = []
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(buffer[buffer.startIndex...newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                if let item = Self.classify(line) { items.append(item) }
            }
            return items
        }
    }

    /// Returns what remains once the output has ended.
    mutating func finish() -> [Item] {
        defer { buffer = Data() }
        guard !buffer.isEmpty else { return [] }
        switch state {
        case .undecided, .text: return [.text(buffer)]
        case .stream: return Self.classify(buffer).map { [$0] } ?? []
        }
    }

    private mutating func passThrough() -> [Item] {
        state = .text
        defer { buffer = Data() }
        return [.text(buffer)]
    }

    private static func decode(_ line: Data) -> MigrationLine? {
        var trimmed = line
        if trimmed.last == UInt8(ascii: "\n") { trimmed.removeLast() }
        if trimmed.last == UInt8(ascii: "\r") { trimmed.removeLast() }
        return try? JSONDecoder().decode(MigrationLine.self, from: trimmed)
    }

    /// A stream line, nothing for an unknown type, or the line itself as text.
    private static func classify(_ line: Data) -> Item? {
        switch decode(line) {
        case .unknown: nil
        case let decoded?: .line(decoded)
        case nil: .text(line)
        }
    }
}

/// Draws an app's migration stream with Noora, as `spectro migrate` does.
///
/// Text that is not part of the stream is written to standard output unchanged, in order.
enum MigrationStreamRenderer {
    /// Holds the stream's items so a progress step can wait for the line that ends it.
    private final class Feed {
        private var chunks: AsyncStream<Data>.Iterator
        private var reader: MigrationStreamReader
        private var queue: [MigrationStreamReader.Item] = []
        private var ended = false

        init(_ chunks: AsyncStream<Data>, prelude: Bool) {
            self.chunks = chunks.makeAsyncIterator()
            reader = MigrationStreamReader(prelude: prelude)
        }

        func next() async -> MigrationStreamReader.Item? {
            while queue.isEmpty {
                if ended { return nil }
                if let chunk = await chunks.next() { queue += reader.feed(chunk) }
                else { ended = true; queue += reader.finish() }
            }
            return queue.removeFirst()
        }

        func pushBack(_ items: [MigrationStreamReader.Item]) { queue = items + queue }
    }

    private struct StreamEnded: Error {}

    private struct Row { let id: String; let status: MigrationLine.Status; let registered: Bool }

    /// - Parameters:
    ///   - prelude: Draw a stream that starts after lines of text, as ``MigrationStreamReader`` reads it.
    ///   - text: Writes the output that isn't part of the stream.
    static func render(
        _ chunks: AsyncStream<Data>, prelude: Bool = false,
        text write: (Data) -> Void = { FileHandle.standardOutput.write($0) }
    ) async {
        let noora = RoostUI.child
        let feed = Feed(chunks, prelude: prelude)
        var rows: [Row] = []
        while let item = await feed.next() {
            switch item {
            case .text(let data):
                write(data)
            case .line(.started(let id, let direction)):
                let (doing, done) = direction == .up ? ("Applying", "Applied") : ("Rolling back", "Rolled back")
                var held: [MigrationStreamReader.Item] = []
                // The step ends with this migration's finished line; anything else waits until then.
                try? await noora.progressStep(
                    message: "\(doing) \(id)", successMessage: "\(done) \(id)",
                    errorMessage: "\(doing) \(id) failed", showSpinner: true
                ) { _ in
                    while let next = await feed.next() {
                        if case .line(.finished(let finished, _, _)) = next, finished == id { return }
                        held.append(next)
                    }
                    throw StreamEnded()
                }
                feed.pushBack(held)
            // Only a run that succeeded ends with a summary: a status that failed draws no table.
            case .line(.summary("status", _, _)):
                drawStatus(rows, with: noora)
            case .line(.summary(let name, let count, let milliseconds)):
                let up = name == "up"
                if count == 0 {
                    noora.info(.alert(up ? "No pending migrations." : "No migrations to roll back."))
                } else {
                    let migrations = count == 1 ? "1 migration" : "\(count) migrations"
                    noora.success(.alert("\(up ? "Applied" : "Rolled back") \(migrations) in \(format(milliseconds))"))
                }
            case .line(.migration(let id, let status, let registered)):
                rows.append(Row(id: id, status: status, registered: registered))
            case .line(.begin), .line(.finished), .line(.unknown):
                break
            }
        }
    }

    private static func drawStatus(_ rows: [Row], with noora: Noora) {
        guard !rows.isEmpty else {
            noora.info(.alert("No migrations registered or applied.",
                              takeaways: ["Run \(.command("roost gen migration <name>")) to create one"]))
            return
        }
        // The ID already holds the name; leaving out a name column keeps IDs whole in narrow terminals.
        let missing = rows.filter { !$0.registered }.count
        var headers: [TableCellStyle] = [.primary("Version"), .primary("Status")]
        if missing > 0 { headers.append(.primary("Note")) }
        let table: [StyledTableRow] = rows.map { row in
            let label = row.status.rawValue.capitalized
            let cell: TableCellStyle = switch row.status {
            case .completed: .success(label)
            // Noora draws `.warning` cells in the danger colour; pending is the summary's accent.
            case .pending: .accent(label)
            case .failed: .danger(label)
            }
            guard missing > 0 else { return [.plain(row.id), cell] }
            return [.plain(row.id), cell, row.registered ? .plain("") : .danger("missing from this app")]
        }
        noora.table(headers: headers, rows: table)
        let completed = rows.filter { $0.status == .completed }.count
        let pending = rows.filter { $0.status == .pending }.count
        let failed = rows.filter { $0.status == .failed }.count
        let summary: TerminalText = "\(rows.count) total: \(.success("\(completed) applied")), \(.accent("\(pending) pending")), \(.danger("\(failed) failed"))"
        if missing == 0 {
            noora.info(.alert(summary))
        } else {
            noora.info(.alert(summary, takeaways: ["\(.danger("\(missing) recorded \(missing == 1 ? "ID is" : "IDs are") missing from this app"))"]))
        }
    }

    private static func format(_ milliseconds: Int) -> String {
        milliseconds < 1000 ? "\(milliseconds) ms" : String(format: "%.1f s", Double(milliseconds) / 1000)
    }
}
