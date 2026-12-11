import Foundation
@preconcurrency import Noora

/// What a piece of terminal text means, which decides its colour.
enum Tone: Sendable {
    case danger, warning, success, info, muted, brand
}

/// Colours text for a tone. The identity leaves output without escape sequences.
typealias Paint = @Sendable (Tone, String) -> String

enum RoostUI {
    static let theme = Theme(
        primary: "F97316",
        secondary: "FB923C",
        muted: "6B7280",
        accent: "F59E0B",
        danger: "EF4444",
        success: "10B981",
        info: "3B82F6",
        selectedRowText: "FFFFFF",
        selectedRowBackground: "7C2D12"
    )

    static let noora = Noora(theme: theme)

    /// Draws a launched app's migration progress on standard output.
    ///
    /// It leaves signal handling alone: `roost migrate` forwards signals to the app.
    static let child = Noora(theme: theme, terminal: Terminal(signalBehavior: .none))

    /// Progress on standard error, for steps around another program's standard output.
    ///
    /// It leaves signal handling alone: `roost migrate` forwards signals to the build.
    static let status = Noora(
        theme: theme,
        terminal: Terminal(isInteractive: isatty(STDERR_FILENO) != 0,
                           isColored: isatty(STDERR_FILENO) != 0 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil,
                           signalBehavior: .none),
        standardPipelines: StandardPipelines(output: StandardErrorPipeline())
    )

    /// Colours `text` with the theme, or returns it unchanged when standard output has no colours.
    ///
    /// It formats with ``child``, which leaves signal handling alone: `roost server` handles
    /// Ctrl+C itself to stop the app, and ``noora`` would replace that handler when first used.
    static let paint: Paint = { tone, text in
        let styled: TerminalText =
            switch tone {
            case .danger: "\(.danger(text))"
            case .warning: "\(.accent(text))"
            case .success: "\(.success(text))"
            case .info: "\(.info(text))"
            case .muted: "\(.muted(text))"
            case .brand: "\(.primary(text))"
            }
        return child.format(styled)
    }

    /// A change to a file, aligned as Rails and Phoenix generators print theirs:
    /// `  create  Sources/Shop/Models/Post.swift`. The verb is padded before it is coloured.
    static func change(_ verb: String, _ path: String, _ tone: Tone, paint: Paint = RoostUI.paint) -> String {
        "  \(paint(tone, verb.padding(toLength: 8, withPad: " ", startingAt: 0)))\(path)"
    }

    /// Prints a line of `roost server`'s own, which its `[roost]` prefix sets apart from the app's output.
    static func log(_ message: String, _ tone: Tone? = nil) {
        print("\(paint(.brand, "[roost]")) \(tone.map { paint($0, message) } ?? message)")
    }
}
