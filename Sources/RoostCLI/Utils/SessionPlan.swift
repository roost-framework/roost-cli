import Foundation

/// Swift Build tracks the contents of existing Swift and ESW files. SwiftPM owns
/// the file list, package graph and plugins, including those in local dependencies.
struct SessionPlan: Equatable {
    struct Invalid: Error {}
    let manifest: String
    let request: String
    private var inputs: [String: Date] = [:]
    private(set) var latestInput = Date.distantPast

    static func == (lhs: SessionPlan, rhs: SessionPlan) -> Bool {
        lhs.request == rhs.request && lhs.inputs == rhs.inputs
    }

    init(root: String, scratch: String, product: String) throws {
        struct Request: Decodable {
            struct Target: Decodable { let guid: String }
            let configuredTargets: [Target]
        }
        let data = scratch + "/out/Intermediates.noindex/XCBuildData"
        let ids = try String(contentsOfFile: data + "/prior-build-descriptions.txt", encoding: .utf8)
        // Swift Build uses 32 hex digits on macOS and 64 on Linux.
        guard let id = ids.split(separator: "\n").last, [32, 64].contains(id.count), id.allSatisfy(\.isHexDigit) else {
            throw Invalid()
        }
        let plan = "\(data)/\(id).xcbuilddata"
        manifest = scratch + "/manifest.pif"
        request = plan + "/build-request.json"
        let targets = try JSONDecoder().decode(Request.self, from: Data(contentsOf: URL(fileURLWithPath: request)))
            .configuredTargets
        guard targets.count == 1, targets[0].guid.hasPrefix("PACKAGE-PRODUCT:"),
              targets[0].guid.hasSuffix(".\(product)") else { throw Invalid() }

        let workspace = scratch + "/workspace-state.json"
        for path in [workspace, manifest, request, plan + "/description.msgpack",
                     plan + "/manifest.json", plan + "/task-store.msgpack"] {
            inputs[path] = try modificationDate(path)
        }
        for package in [root] + (try Self.localPackages(workspace)) {
            try include(package: package)
        }
    }

    private static func localPackages(_ path: String) throws -> [String] {
        struct Workspace: Decodable {
            struct State: Decodable {
                let name: String
                let path: String?
            }
            struct Dependency: Decodable { let state: State }
            struct Object: Decodable { let dependencies: [Dependency] }
            let object: Object
        }
        let workspace = try JSONDecoder().decode(Workspace.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        return try workspace.object.dependencies.compactMap { dependency in
            let state = dependency.state
            if state.name == "sourceControlCheckout" { return nil }
            guard state.name == "fileSystem", let path = state.path, path.hasPrefix("/") else { throw Invalid() }
            return path
        }
    }

    private mutating func include(package: String) throws {
        let files = FileManager.default
        let manifest = package + "/Package.swift"
        let modified = try modificationDate(manifest)
        inputs[manifest] = modified
        latestInput = max(latestInput, modified)
        for name in ["Package.resolved", ".swift-version"] {
            let path = package + "/" + name
            if files.fileExists(atPath: path) { inputs[path] = try modificationDate(path) }
        }
        for directory in ["Sources", "Plugins", ".swiftpm/configuration"] {
            let base = package + "/" + directory
            guard files.fileExists(atPath: base) else { continue }
            for relative in [""] + (try files.subpathsOfDirectory(atPath: base)) {
                let path = relative.isEmpty ? base : base + "/" + relative
                let attrs = try files.attributesOfItem(atPath: path)
                guard let date = attrs[.modificationDate] as? Date else { throw Invalid() }
                latestInput = max(latestInput, date)
                switch attrs[.type] as? FileAttributeType {
                case .typeDirectory:
                    // An atomic save can touch the directory without changing the file list.
                    inputs[path] = .distantPast
                case .typeRegular:
                    let editable = directory == "Sources" && (path.hasSuffix(".swift") || path.hasSuffix(".esw"))
                    inputs[path] = editable ? .distantPast : date
                default: throw Invalid()
                }
            }
        }
    }

    private func modificationDate(_ path: String) throws -> Date {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard let date = attrs[.modificationDate] as? Date else { throw Invalid() }
        return date
    }
}
