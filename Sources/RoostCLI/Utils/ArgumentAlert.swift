import ArgumentParser
import Foundation
@preconcurrency import Noora

/// A mistake in roost's arguments, drawn on a terminal as the error alerts its commands draw.
///
/// ArgumentParser, and ``CommandSuggestions``, report one as text:
///
///     Error: roost migrate up applies every pending migration and takes no --step.
///     To roll back the newest 2, run: roost migrate down --step 2
///     Usage: roost migrate up [--format <format>] …
///       See 'roost migrate up --help' for more information.
///
/// The first line is the alert's title. Each line after it, up to the usage, is a takeaway,
/// with the command after `run:` set apart, and the help it points to is the last one.
/// Through a pipe, roost prints the text unchanged.
struct ArgumentAlert: Equatable {
    struct Takeaway: Equatable {
        var text: String
        var command: String?
    }

    var title: String
    var takeaways: [Takeaway]

    /// The alert for `report`, or `nil` when it isn't an error report, such as help.
    init?(report: String) {
        var lines = report.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)[...]
        guard let first = lines.popFirst(), first.hasPrefix("Error: ") else { return nil }
        title = String(first.dropFirst("Error: ".count))
        takeaways = []
        while let line = lines.popFirst(), !line.hasPrefix("Usage: ") {
            if let range = line.range(of: "run: ") {
                takeaways.append(Takeaway(text: String(line[..<range.lowerBound]) + "run", command: String(line[range.upperBound...])))
            } else {
                takeaways.append(Takeaway(text: line))
            }
        }
        let see = lines.first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("See '") }
        if let see, let start = see.range(of: "See '"), let end = see.range(of: "' for more information") {
            takeaways.append(Takeaway(text: "For help, run", command: String(see[start.upperBound..<end.lowerBound])))
        }
    }

    /// Draws the alert for `report` on standard error when it is a terminal, and says whether it did.
    @discardableResult
    static func draw(report: String) -> Bool {
        guard isatty(STDERR_FILENO) != 0, let alert = ArgumentAlert(report: report) else { return false }
        RoostUI.status.error(.alert(
            "\(alert.title)",
            takeaways: alert.takeaways.map { takeaway in
                takeaway.command.map { "\(takeaway.text) \(.command($0))" } ?? "\(takeaway.text)"
            }
        ))
        return true
    }
}
