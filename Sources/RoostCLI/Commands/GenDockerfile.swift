import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenDockerfile: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "dockerfile",
        abstract: "Generate a multi-stage Dockerfile and .dockerignore for production deployment"
    )

    func run() async throws {
        let context = try resolveProject()

        let dockerfilePath = (context.root as NSString).appendingPathComponent("Dockerfile")
        let dockerignorePath = (context.root as NSString).appendingPathComponent(".dockerignore")

        // Check for existing files
        var skipped = false

        if FileManager.default.fileExists(atPath: dockerfilePath) {
            RoostUI.noora.warning(.alert("Dockerfile already exists — skipping."))
            skipped = true
        } else {
            try FileCreator.create(
                at: "Dockerfile",
                in: context.root,
                content: DockerfileTemplates.dockerfile(appName: context.appName)
            )
        }

        if FileManager.default.fileExists(atPath: dockerignorePath) {
            RoostUI.noora.warning(.alert(".dockerignore already exists — skipping."))
            skipped = true
        } else {
            try FileCreator.create(
                at: ".dockerignore",
                in: context.root,
                content: DockerfileTemplates.dockerignore()
            )
        }

        let hasDatabase = FileManager.default.fileExists(atPath: ProjectDiscovery.migrationsDir(root: context.root))
        let readsURL = DevDatabase.readsDatabaseURL(framework: ProjectDiscovery.resolvedFrameworkVersion(root: context.root))
        let steps = Self.steps(appName: context.appName, hasDatabase: hasDatabase, readsDatabaseURL: readsURL)
        if skipped {
            RoostUI.noora.info(.alert("To build and run the image", takeaways: steps))
        } else {
            RoostUI.noora.success(.alert("Docker files generated", takeaways: steps))
        }
    }

    /// Docker takes image names in lowercase only.
    static func imageName(_ appName: String) -> String { appName.lowercased() }

    /// What to run after generating: build the image, give the app its settings,
    /// prepare the database once, and start it.
    static func steps(appName: String, hasDatabase: Bool, readsDatabaseURL: Bool) -> [TerminalText] {
        let image = imageName(appName)
        let database = readsDatabaseURL
            ? "DATABASE_URL, or DB_HOST, DB_PORT, DB_USER, DB_PASSWORD and DB_NAME"
            : "DB_HOST, DB_PORT, DB_USER, DB_PASSWORD and DB_NAME"
        var steps: [TerminalText] = ["Build the image: \(.command("docker build -t \(image) ."))"]
        steps.append(
            hasDatabase
                ? "Put the app's settings in a file such as prod.env: ROOST_URL, its public address, which links in emails need, and \(database)"
                : "Put the app's settings in a file such as prod.env: ROOST_URL, its public address, which links in emails need")
        if hasDatabase {
            steps.append(
                "Create the database and run its migrations, once: \(.command("docker run --rm --env-file prod.env \(image) db setup"))")
        }
        steps.append("Start the app: \(.command("docker run -p 8080:8080 --env-file prod.env \(image)"))")
        return steps
    }
}
