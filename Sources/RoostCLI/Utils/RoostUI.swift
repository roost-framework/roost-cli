import Foundation
@preconcurrency import Noora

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
}
