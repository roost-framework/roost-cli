import ArgumentParser
import Foundation

struct Setup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "setup", abstract: "Install optional tools in this project", subcommands: [SetupTailwind.self]
    )
}

struct SetupTailwind: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tailwind", abstract: "Install Tailwind and switch the generated layout from Pico CSS"
    )

    func run() async throws {
        let project = try resolveProject()
        try await Self.install(in: project.root, appName: project.appName)
        RoostUI.log("Tailwind is ready. Run roost build or roost server to compile Public/css/app.css.")
    }

    static func install(in root: String, appName: String, newProject: Bool = false) async throws {
        let files = FileManager.default
        let layout = URL(fileURLWithPath: root).appendingPathComponent("Sources/\(appName)/Views/layout.esw")
        guard files.fileExists(atPath: layout.path) else {
            throw ValidationError("Tailwind needs a project with Views/layout.esw.")
        }
        let old = try String(contentsOf: layout, encoding: .utf8)
        let pico = #"<link rel="stylesheet" href="/css/pico.min.css">"#
        let link = #"<link rel="stylesheet" href="/css/app.css">"#
        var updated = old.replacingOccurrences(of: pico, with: "")
        if !updated.contains("/css/app.css") {
            guard let head = updated.range(of: "</head>") else {
                throw ValidationError("Add the /css/app.css stylesheet to Views/layout.esw before running setup.")
            }
            updated.insert(contentsOf: link + "\n    ", at: head.lowerBound)
        }
        let input = "Public/css/input.css"
        let needsInput = !files.fileExists(atPath: "\(root)/\(input)")
        var css = ProjectTemplates.tailwindInputCSS
        let output = "\(root)/Public/css/app.css"
        if needsInput && files.fileExists(atPath: output) {
            // The next build overwrites app.css. Preserve hand-written styles in the source.
            let previous = try String(contentsOfFile: output, encoding: .utf8)
            if previous.trimmingCharacters(in: .whitespacesAndNewlines) != ProjectTemplates.picoAppCSS {
                css += "\n\n" + previous
            }
        }

        let binary = "\(root)/.build/tailwindcss"
        if !files.isExecutableFile(atPath: binary) {
            let url = URL(string: "https://github.com/tailwindlabs/tailwindcss/releases/download/\(Platform.tailwindVersion)/\(Platform.tailwindBinaryName)")!
            if await New.download("the Tailwind CSS CLI", from: url, to: binary, as: ".build/tailwindcss",
                                  manually: ["then make it executable"]) {
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)
            } else if !newProject {
                throw ExitCode.failure
            }
        }
        if needsInput { try FileCreator.create(at: input, in: root, content: css) }
        if old != updated { try updated.write(to: layout, atomically: true, encoding: .utf8) }
        if updated.contains("/css/pico.min.css") {
            RoostUI.log("Your custom Pico stylesheet link remains in Views/layout.esw. Review it before building.", .warning)
        }
    }
}
