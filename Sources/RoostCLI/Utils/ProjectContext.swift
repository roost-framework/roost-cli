import ArgumentParser
import Foundation
@preconcurrency import Noora

struct ProjectContext {
    let root: String
    let appName: String

    /// A generator replaces App.swift atomically, so lock the stable project directory.
    /// Closing the descriptor releases the lock, including when a command exits early.
    func lockForEditing() throws -> Int32 {
        let fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(fd)
            throw error
        }
        return fd
    }
}

func resolveProject() throws -> ProjectContext {
    guard let root = ProjectDiscovery.findRoot() else {
        RoostUI.noora.error(.alert(
            "No Package.swift found.",
            takeaways: ["Run this command from your project root."]
        ))
        throw ExitCode.failure
    }

    guard let appName = ProjectDiscovery.findAppName(in: root) else {
        RoostUI.noora.error(.alert(
            "Could not determine app name from Package.swift.",
            takeaways: ["Ensure you have an executableTarget or Sources/<AppName>/App.swift."]
        ))
        throw ExitCode.failure
    }

    return ProjectContext(root: root, appName: appName)
}

/// Runs the app's own executable with `arguments`, after starting its dev database.
/// It is built first only when its sources changed since roost last built it, or with `build`.
///
/// - Parameter minimumFramework: The swift-roost release that added the command. Older
///   apps ignore unknown arguments and start the server, so they are stopped here instead.
func runApp(
    _ arguments: [String], database: Bool = true, minimumFramework: String? = nil, build: Bool = false,
    drawn: AppLauncher.Drawing? = nil
) async throws {
    let context = try resolveProject()
    if let minimumFramework { try requireFramework(minimumFramework, for: arguments[0], in: context) }
    if database { try DevDatabase.start(root: context.root, appName: context.appName) }
    let status = try await AppLauncher.run(context, arguments: arguments, drawn: drawn, build: build)
    if status != 0 { throw ExitCode(status) }
}

/// Stops `roost <command>` when the app resolved a swift-roost older than `minimum`, the
/// release that added the app's own command: older apps ignore unknown arguments and start the server.
func requireFramework(_ minimum: String, for command: String, in context: ProjectContext) throws {
    guard let resolved = ProjectDiscovery.resolvedFrameworkVersion(root: context.root),
          isVersion(resolved, olderThan: minimum) else { return }
    RoostUI.noora.error(.alert(
        "roost \(command) needs swift-roost \(minimum) or later; this app resolved \(resolved).",
        takeaways: ["Run \(.command("swift package update swift-roost")), then try again."]
    ))
    throw ExitCode.failure
}

/// `--build`, for the commands that run the app's executable.
struct BuildOptions: ParsableArguments {
    @Flag(name: .long, help: "Build the app even when nothing changed since roost last built it.")
    var build = false
}

/// Compares the numeric parts of two release versions, such as `2.3.0` and `2.4.0`.
func isVersion(_ version: String, olderThan other: String) -> Bool {
    func parts(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
    return parts(version).lexicographicallyPrecedes(parts(other))
}
