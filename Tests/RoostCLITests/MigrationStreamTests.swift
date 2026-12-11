import Foundation
import Testing
@testable import RoostCLI

@Suite("Migration stream reader")
struct MigrationStreamTests {
    typealias Item = MigrationStreamReader.Item

    /// Feeds `text` in chunks of `size` bytes and returns everything the reader produced.
    private func read(_ text: String, chunk size: Int = .max, prelude: Bool = false) -> [Item] {
        var reader = MigrationStreamReader(prelude: prelude)
        let bytes = Array(text.utf8)
        var items: [Item] = []
        var start = 0
        while start < bytes.count {
            let end = min(bytes.count, start + size)
            items += reader.feed(Data(bytes[start..<end]))
            start = end
        }
        return items + reader.finish()
    }

    private func lines(_ lines: String...) -> String { lines.joined(separator: "\n") + "\n" }

    private func text(_ items: [Item]) -> String {
        items.map { if case .text(let data) = $0 { String(decoding: data, as: UTF8.self) } else { "<line>" } }.joined()
    }

    @Test("An up stream decodes line by line, however the output is chunked", arguments: [1, 7, 4096])
    func up(size: Int) {
        let output = lines(
            #"{"type":"begin","protocol":1,"command":"up"}"#,
            #"{"type":"started","id":"1700000000_a","direction":"up"}"#,
            #"{"type":"finished","id":"1700000000_a","direction":"up","durationMs":12}"#,
            #"{"type":"summary","command":"up","count":1,"durationMs":20}"#
        )
        #expect(read(output, chunk: size) == [
            .line(.begin(protocol: 1, command: "up")), .line(.started(id: "1700000000_a", direction: .up)),
            .line(.finished(id: "1700000000_a", direction: .up, durationMs: 12)),
            .line(.summary(command: "up", count: 1, durationMs: 20)),
        ])
    }

    @Test("A down stream decodes, CRLF line ends included")
    func down() {
        let output = [
            #"{"type":"begin","protocol":1,"command":"down"}"#,
            #"{"type":"started","id":"1700000000_a","direction":"down"}"#,
            #"{"type":"finished","id":"1700000000_a","direction":"down","durationMs":3}"#,
            #"{"type":"summary","command":"down","count":1,"durationMs":4}"#,
        ].joined(separator: "\r\n") + "\r\n"
        #expect(read(output) == [
            .line(.begin(protocol: 1, command: "down")), .line(.started(id: "1700000000_a", direction: .down)),
            .line(.finished(id: "1700000000_a", direction: .down, durationMs: 3)),
            .line(.summary(command: "down", count: 1, durationMs: 4)),
        ])
    }

    @Test("A status stream decodes each migration, with or without appliedAt")
    func status() {
        let output = lines(
            #"{"type":"begin","protocol":1,"command":"status"}"#,
            #"{"type":"migration","id":"1700000000_a","status":"completed","registered":true,"appliedAt":"2023-11-14T22:13:20.500Z"}"#,
            #"{"type":"migration","id":"1700000001_b","status":"pending","registered":true}"#,
            #"{"type":"migration","id":"1690000000_gone","status":"completed","registered":false,"appliedAt":"2023-07-22T04:26:40Z"}"#,
            #"{"type":"summary","command":"status","count":3,"durationMs":9}"#
        )
        #expect(read(output) == [
            .line(.begin(protocol: 1, command: "status")),
            .line(.migration(id: "1700000000_a", status: .completed, registered: true)),
            .line(.migration(id: "1700000001_b", status: .pending, registered: true)),
            .line(.migration(id: "1690000000_gone", status: .completed, registered: false)),
            .line(.summary(command: "status", count: 3, durationMs: 9)),
        ])
    }

    @Test("Output whose first line is not begin passes through unchanged", arguments: [1, 5, 4096])
    func notBegin(size: Int) {
        let output = "Migrations applied.\n"
            + #"{"type":"summary","command":"up","count":1,"durationMs":20}"# + "\nwith a partial line"
        let items = read(output, chunk: size)
        #expect(text(items) == output)
        #expect(!items.contains { if case .line = $0 { true } else { false } })
    }

    @Test("A begin line of another protocol version is text")
    func otherProtocol() {
        let output = lines(#"{"type":"begin","protocol":2,"command":"up"}"#, "Applied.")
        #expect(text(read(output)) == output)
    }

    @Test("Unknown line types are skipped and unknown keys ignored")
    func unknown() {
        let output = lines(
            #"{"type":"begin","protocol":1,"command":"up","app":"Todo"}"#,
            #"{"type":"progress","percent":50}"#,
            #"{"type":"summary","command":"up","count":0,"durationMs":1,"extra":true}"#
        )
        #expect(read(output) == [
            .line(.begin(protocol: 1, command: "up")), .line(.summary(command: "up", count: 0, durationMs: 1)),
        ])
    }

    @Test("A line that does not decode mid-stream, and a truncated last line, pass through as text")
    func malformed() {
        let output = lines(
            #"{"type":"begin","protocol":1,"command":"up"}"#, "not json at all", #"{"type":"started"}"#
        ) + #"{"type":"finished","id":"1700"#
        #expect(read(output, chunk: 3) == [
            .line(.begin(protocol: 1, command: "up")),
            .text(Data("not json at all\n".utf8)),
            .text(Data((#"{"type":"started"}"# + "\n").utf8)),
            .text(Data(#"{"type":"finished","id":"1700"#.utf8)),
        ])
    }

    @Test("Empty output produces nothing")
    func empty() {
        #expect(read("").isEmpty)
    }

    @Test("A long first line without a newline stops being held back")
    func longFirstLine() {
        var reader = MigrationStreamReader()
        let chunk = Data(repeating: UInt8(ascii: "x"), count: MigrationStreamReader.firstLineLimit + 1)
        #expect(reader.feed(chunk) == [.text(chunk)])
        #expect(reader.feed(Data("\n".utf8)) == [.text(Data("\n".utf8))])
    }

    @Test("With a prelude, as for db setup, each line before the stream is text of its own", arguments: [1, 5, 4096])
    func prelude(size: Int) {
        let output = lines(
            "Created database shop_dev.",
            #"{"type":"begin","protocol":1,"command":"up"}"#,
            #"{"type":"summary","command":"up","count":0,"durationMs":1}"#,
            "Seeded shop_dev from Seeds/dev.sql."
        )
        #expect(read(output, chunk: size, prelude: true) == [
            .text(Data("Created database shop_dev.\n".utf8)),
            .line(.begin(protocol: 1, command: "up")), .line(.summary(command: "up", count: 0, durationMs: 1)),
            .text(Data("Seeded shop_dev from Seeds/dev.sql.\n".utf8)),
        ])
        // Without one, the same output is not a stream.
        #expect(text(read(output, chunk: size)) == output)
    }

    @Test("With a prelude, output that never starts a stream is all text, line by line")
    func preludeOnly() {
        let output = lines("Database shop_dev already exists.", "Applied 1700000000_a") + "no newline"
        #expect(read(output, chunk: 4, prelude: true) == [
            .text(Data("Database shop_dev already exists.\n".utf8)), .text(Data("Applied 1700000000_a\n".utf8)),
            .text(Data("no newline".utf8)),
        ])
    }
}
