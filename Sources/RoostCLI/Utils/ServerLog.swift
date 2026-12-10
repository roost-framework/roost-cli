import Foundation

/// Colours the lines a Roost app writes with swift-log's default handler:
/// `2026-12-10T16:02:11+0100 info roost.request : status=200 [Roost] GET / → 200 in 1.2ms`.
enum ServerLog {
    /// `line` with its level coloured, its timestamp, label and metadata dimmed, and the
    /// status of a request line coloured. A line in another format is returned unchanged.
    static func format(_ line: String, paint: Paint) -> String {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let tone = tone(ofLevel: parts[1]), parts[0].first?.isNumber == true,
            parts[0].contains("T")
        else { return line }
        let rest = parts[2]
        let quiet = parts[1] == "trace" || parts[1] == "debug"
        var formatted = "\(paint(.muted, String(parts[0]))) \(tone.map { paint($0, String(parts[1])) } ?? String(parts[1])) "
        // The message follows the source, as in ` [Roost] `; the label and metadata come before it.
        if let source = sourceEnd(in: rest) {
            let message = String(rest[source...])
            formatted += paint(.muted, String(rest[..<source]))
            formatted += quiet ? paint(.muted, message) : status(in: message, paint: paint)
        } else {
            formatted += quiet ? paint(.muted, String(rest)) : String(rest)
        }
        return formatted
    }

    /// The colour of a swift-log level: `.some(nil)` for a level left uncoloured, `nil` for a word that isn't a level.
    private static func tone(ofLevel level: Substring) -> Tone?? {
        switch level {
        case "trace", "debug": .some(.muted)
        case "info", "notice": .some(.info)
        case "warning": .some(.warning)
        case "error", "critical": .some(.danger)
        default: nil
        }
    }

    /// Where the message starts in `label : metadata [Source] message`.
    private static func sourceEnd(in rest: Substring) -> Substring.Index? {
        var search = rest.startIndex..<rest.endIndex
        while let open = rest.range(of: " [", range: search) {
            if let close = rest.range(of: "] ", range: open.upperBound..<rest.endIndex),
                !rest[open.upperBound..<close.lowerBound].contains(" ")
            {
                return close.upperBound
            }
            search = open.upperBound..<rest.endIndex
        }
        return nil
    }

    /// `message` with the status of `… → 200 in 1.2ms` coloured.
    private static func status(in message: String, paint: Paint) -> String {
        guard let arrow = message.range(of: " → ", options: .backwards) else { return message }
        let code = message[arrow.upperBound...].prefix(3)
        guard code.count == 3, let status = Int(code), message[arrow.upperBound...].dropFirst(3).hasPrefix(" in ") else {
            return message
        }
        let tone: Tone =
            switch status {
            case ..<300: .success
            case ..<400: .info
            case ..<500: .warning
            default: .danger
            }
        let end = message.index(arrow.upperBound, offsetBy: 3)
        return message[..<arrow.upperBound] + paint(tone, String(code)) + message[end...]
    }
}
