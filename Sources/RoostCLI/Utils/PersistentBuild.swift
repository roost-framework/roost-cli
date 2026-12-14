import Foundation

/// One server owns a separate SwiftPM scratch directory. The ordinary debug binary
/// and its BuildStamp remain available to migrations, tests and other servers.
final class PersistentBuild {
    private let root: String
    private let product: String
    private let scratch: String
    private let cli: URL
    private let toolchain: String
    private let lock: FileHandle
    private var worker: BuildWorker?
    private var disabled = false

    var binaryPath: String { "\(scratch)/debug/\(product)" }
    let extraWatchPaths: [String]

    static func prepare(root: String, product: String, preference: Bool?, verbose: Bool) -> PersistentBuild? {
        guard preference != false, !verbose else { return nil }
        func fallback(_ reason: String) -> PersistentBuild? {
            if preference == true { RoostUI.log("\(reason) Using regular SwiftPM builds.", .warning) }
            return nil
        }
        #if canImport(RoostBuildSession)
        guard #available(macOS 15, *), let cli = Bundle.main.executableURL?.resolvingSymlinksInPath(),
              let toolchain = try? currentToolchain(root: root) else {
            return fallback("The selected Swift toolchain does not support persistent builds.")
        }
        guard let session = PersistentBuild(root: root, product: product, cli: cli, toolchain: toolchain) else {
            return fallback("The persistent build directory is unavailable or already in use.")
        }
        RoostUI.log("Preparing \(product) with SwiftPM in .build/roost/session.")
        return session
        #else
        return fallback("This CLI was built without Swift Build support.")
        #endif
    }

    static func currentToolchain(root: String) throws -> String? {
        struct Info: Decodable {
            struct Paths: Decodable { let runtimeResourcePath: String }
            let swiftCompilerTag: String
            let paths: Paths
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["swift", "-print-target-info"]
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let info = try JSONDecoder().decode(Info.self, from: output)
        let suffix = "/usr/lib/swift"
        guard supports(tag: info.swiftCompilerTag), info.paths.runtimeResourcePath.hasSuffix(suffix) else { return nil }
        let prefix = String(info.paths.runtimeResourcePath.dropLast(suffix.count))
        return prefix.isEmpty ? "/" : prefix
    }

    static func supports(tag: String) -> Bool {
        #if !canImport(RoostBuildSession)
        false
        #elseif compiler(>=6.4.2)
        tag == "swift-6.4.2-RELEASE" || tag == "swift-6.4.3-RELEASE"
        #elseif compiler(>=6.4.1)
        tag == "swift-6.4.1-RELEASE"
        #else
        tag == "swift-6.4.0-RELEASE"
        #endif
    }

    init?(root: String, product: String, cli: URL, toolchain: String) {
        // SwiftPM caches absolute module paths. Keep the same spelling through
        // symlinked directories such as /tmp and /private/tmp on macOS.
        guard let resolved = realpath(root, nil) else { return nil }
        defer { free(resolved) }
        let root = String(cString: resolved)
        self.root = root
        self.product = product
        self.cli = cli
        self.toolchain = toolchain
        scratch = root + "/.build/roost/session"
        let files = FileManager.default
        do {
            try files.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        } catch { return nil }
        // The child inherits the locked descriptor as stderr. Even if the CLI exits
        // during a build, another session must wait until the child has also exited.
        let fd = open(scratch + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
        let environment = ProcessInfo.processInfo.environment
        var checkouts = [environment["ROOST_FRAMEWORK_PATH"], environment["ROOST_ESW_PATH"]].compactMap { $0 }
        if let ecosystem = environment["ROOST_ECOSYSTEM_PATH"] {
            checkouts += ["swift-roost", "Roost", "Nexus", "Spectro", "esw"].map { ecosystem + "/" + $0 }
        }
        let base = URL(fileURLWithPath: root, isDirectory: true)
        extraWatchPaths = Set(checkouts.map {
            URL(fileURLWithPath: $0, relativeTo: base).resolvingSymlinksInPath().appendingPathComponent("Sources").path
        }).filter { files.fileExists(atPath: $0) }.sorted()
    }

    func build() -> SwiftBuild.Outcome {
        if let worker {
            if worker.plan == (try? SessionPlan(root: root, scratch: scratch, product: product)) {
                do {
                    let result = try worker.build(root: root)
                    if (!result.succeeded || FileManager.default.isExecutableFile(atPath: binaryPath)),
                       worker.plan == (try? SessionPlan(root: root, scratch: scratch, product: product)) {
                        return result
                    }
                } catch {
                    disable("The Swift Build session stopped responding.")
                }
            }
            if !disabled { RoostUI.log("Build inputs changed. Refreshing the plan with SwiftPM.") }
        }
        worker = nil
        let started = Date()
        let result = SwiftBuild.run(product, in: root, verbose: false, scratch: scratch)
        guard result.succeeded, !disabled else { return result }
        do {
            guard try Self.currentToolchain(root: root) == toolchain else {
                disable("The selected Swift toolchain changed.")
                return result
            }
            let next = try SessionPlan(root: root, scratch: scratch, product: product)
            // A file added while SwiftPM was planning may be missing from its graph.
            guard next.latestInput < started else { return result }
            worker = try BuildWorker(cli: cli, root: root, toolchain: toolchain, plan: next, errors: lock)
            RoostUI.log("Persistent Swift Build session ready.")
        } catch {
            disable("Could not load the SwiftPM plan.")
        }
        return result
    }

    private func disable(_ reason: String) {
        disabled = true
        RoostUI.log("\(reason) Continuing with SwiftPM in the server's build directory.", .warning)
    }
}
