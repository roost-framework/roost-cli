import Foundation
import SwiftBuild
import SWBBuildService

// SwiftPM already did the planning. Never invent new signing settings for a cached build.
private struct Delegate: SWBPlanningOperationDelegate {
    func provisioningTaskInputs(
        targetGUID: String, provisioningSourceData: SWBProvisioningTaskInputsSourceData
    ) async -> SWBProvisioningTaskInputs {
        .init(errors: [["description": "Unexpected planning request. Rebuild with SwiftPM."]])
    }

    func executeExternalTool(
        commandLine: [String], workingDirectory: String?, environment: [String: String]
    ) async throws -> SWBExternalToolResult { .deferred }
}

package enum BuildSessionService {
    private static func write(_ message: String, to file: FileHandle = .standardOutput) {
        file.write(Data((message + "\n").utf8))
    }

    package static func main(arguments: [String]) async {
        guard arguments.count == 3 else {
            write("Invalid Swift Build session arguments.", to: .standardError)
            exit(2)
        }
        do {
            try await run(toolchain: arguments[0], manifest: arguments[1], file: URL(fileURLWithPath: arguments[2]))
        } catch {
            write("Swift Build session failed: \(error)", to: .standardError)
            exit(1)
        }
    }

    private static func run(toolchain: String, manifest: String, file: URL) async throws {
        // Reuse SwiftPM's exact description. Replanning from the PIF alone can change
        // the build settings and invalidate every target in the dependency graph.
        var request = try JSONDecoder().decode(SWBBuildRequest.self, from: Data(contentsOf: file))
        request.buildDescriptionID = file.deletingLastPathComponent().deletingPathExtension().lastPathComponent
        let service = try await SWBBuildService(connectionMode: .inProcessStatic(swiftbuildServiceEntryPoint))
        do {
            let (result, diagnostics) = await service.createSession(
                name: manifest, swiftToolchainPath: toolchain,
                resourceSearchPaths: [URL(fileURLWithPath: toolchain).appendingPathComponent("usr/share/pm").path],
                cachePath: nil, inferiorProductsPath: nil, environment: nil
            )
            for diagnostic in diagnostics where diagnostic.kind == .error {
                write(diagnostic.message, to: .standardError)
            }
            let session = try result.get()
            do {
                try await session.loadWorkspace(containerPath: manifest)
                try await session.setSystemInfo(.default())
                write("ready")
                while let line = readLine(), line == "build" {
                    let operation = try await session.createBuildOperation(request: request, delegate: Delegate())
                    for try await event in try await operation.start() {
                        switch event {
                        case .output(let info):
                            FileHandle.standardError.write(info.data)
                        case .diagnostic(let info) where info.kind == .error || info.kind == .warning:
                            write("\(info.kind): \(info.message)", to: .standardError)
                        default:
                            break
                        }
                    }
                    await operation.waitForCompletion()
                    switch operation.state {
                    case .succeeded: write("ok")
                    case .failed: write("failed")
                    default: throw SessionError.unfinishedBuild
                    }
                }
            } catch {
                try? await session.close()
                throw error
            }
            try await session.close()
        } catch {
            await service.close()
            throw error
        }
        await service.close()
    }

    enum SessionError: Error { case unfinishedBuild }
}
