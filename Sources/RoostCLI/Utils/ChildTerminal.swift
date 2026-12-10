import Foundation

/// A pseudo-terminal that a child process writes to, so it buffers its output by line as it
/// does on a real terminal. Through a pipe, `print` output would arrive in blocks, long after it was written.
struct ChildTerminal {
    /// The end the child writes to. Close it once the child runs, or reading never ends.
    let child: FileHandle
    private let parent: Int32

    /// `nil` when the system can't open a pseudo-terminal.
    init?() {
        var parent: Int32 = -1, child: Int32 = -1
        guard openpty(&parent, &child, nil, nil, nil) == 0 else { return nil }
        self.parent = parent
        self.child = FileHandle(fileDescriptor: child, closeOnDealloc: true)
    }

    /// Calls `body` on a new thread with each line the child writes, until the child's end is closed.
    func readLines(_ body: @escaping @Sendable (String) -> Void) {
        let parent = parent
        Thread.detachNewThread {
            var pending: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            // At the end, read returns 0 on macOS and fails with EIO on Linux.
            while case let count = read(parent, &buffer, buffer.count), count > 0 {
                pending += buffer[..<count]
                while let newline = pending.firstIndex(of: 0x0A) {
                    body(Self.text(pending[..<newline]))
                    pending.removeSubrange(...newline)
                }
            }
            if !pending.isEmpty { body(Self.text(pending[...])) }
            close(parent)
        }
    }

    /// A line without the carriage return a terminal adds before each newline.
    private static func text(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.last == 0x0D ? bytes.dropLast() : bytes, as: UTF8.self)
    }
}
