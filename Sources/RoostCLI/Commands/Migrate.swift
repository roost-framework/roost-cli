import ArgumentParser
import Foundation
@preconcurrency import Noora

struct Migrate: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "migrate",
        abstract: "Apply, roll back, and inspect the app's database migrations",
        discussion: """
            Runs the app's own migrate command, so migrations use the server's database configuration. \
            roost checks the arguments first, and builds the app only when its sources changed since roost last built it.

              roost migrate                     apply pending migrations
              roost migrate status              list them, applied or pending
              roost migrate down                roll back the newest migration
              roost migrate rollback --step 2   roll back the two newest
              roost migrate down --all          roll back every migration
              roost migrate plan                print their SQL, offline
              roost migrate convert             move SQL migrations to Swift

            On a terminal, up, down, and status are drawn as they run; --format text or json prints the app's own output instead.
            """,
        subcommands: [Up.self, Down.self, RollbackCommand.self, Status.self, Plan.self, Convert.self],
        defaultSubcommand: Up.self
    )

    enum Format: String, CaseIterable, ExpressibleByArgument {
        case text, json
    }

    /// Spectro's credential options, which replace the configured user, password, and database.
    struct Credentials: ParsableArguments {
        @Option(name: .long, help: "Connect as this user instead of the configured one.")
        var username: String?

        @Option(name: .long, help: "Connect with this password instead of the configured one.")
        var password: String?

        @Option(name: .long, help: "Use this database instead of the configured one.")
        var database: String?

        /// Each option given, with the variable the app reads in its place.
        var given: [(option: String, variable: String, value: String)] {
            [("--username", "DB_USER", username), ("--password", "DB_PASSWORD", password), ("--database", "DB_NAME", database)]
                .compactMap { option, variable, value in value.map { (option, variable, $0) } }
        }

        var arguments: [String] { given.flatMap { [$0.option, $0.value] } }
    }

    struct Up: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Apply pending migrations, oldest first"
        )

        @Option(name: .long, help: "Print the app's text, or JSON Lines, instead of drawing the migrations.")
        var format: Format?

        @OptionGroup var credentials: Credentials
        @OptionGroup var options: BuildOptions

        /// Rollback's options, read only to say where they belong: `up` applies every pending migration.
        @Option(name: .long, help: .private)
        var step: Int?

        @Flag(name: .long, help: .private)
        var all = false

        func validate() throws {
            if let step {
                throw ValidationError("""
                    roost migrate up applies every pending migration and takes no --step. \
                    To roll back the newest \(step == 1 ? "migration" : "\(step)"), run: roost migrate down --step \(step)
                    """)
            }
            if all {
                throw ValidationError("""
                    roost migrate up applies every pending migration and takes no --all. \
                    To roll back every migration, run: roost migrate down --all
                    """)
            }
        }

        func run() async throws {
            try await Migrate.launch(["up"], format: format, credentials: credentials, options: options)
        }
    }

    /// What `down` and `rollback` take.
    struct Rollback: ParsableArguments {
        @Option(name: .long, help: "How many of the newest migrations to roll back. 0 rolls back none.")
        var step: Int?

        @Flag(name: .long, help: "Roll back every applied migration.")
        var all = false

        @Option(name: .long, help: "Print the app's text, or JSON Lines, instead of drawing the migrations.")
        var format: Format?

        @OptionGroup var credentials: Credentials
        @OptionGroup var options: BuildOptions

        func validate() throws {
            if all, step != nil { throw ValidationError("Pass --step or --all, not both.") }
            if let step, step < 0 { throw ValidationError("--step takes 0 or more, not \(step).") }
        }

        /// The count is passed for the newest migration too: Spectro's own `down` without
        /// `--step` rolls back every one, which only swift-roost's rewriting prevents.
        var arguments: [String] {
            all ? ["down", "--all"] : ["down", "--step", String(step ?? 1)]
        }

        func run() async throws {
            try await Migrate.launch(arguments, format: format, credentials: credentials, options: options)
        }
    }

    struct Down: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Roll back the newest migration, the newest N with --step N, or all with --all"
        )

        @OptionGroup var rollback: Rollback

        func run() async throws { try await rollback.run() }
    }

    /// `down` under Ecto's name. Not an alias: shells complete only subcommands' own names.
    struct RollbackCommand: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "rollback",
            abstract: "The same as down, under Ecto's name"
        )

        @OptionGroup var rollback: Rollback

        func run() async throws { try await rollback.run() }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the migrations and whether each is applied"
        )

        @Option(name: .long, help: "Print the app's table, or JSON Lines, instead of drawing it.")
        var format: Format?

        @OptionGroup var credentials: Credentials
        @OptionGroup var options: BuildOptions

        func run() async throws {
            try await Migrate.launch(["status"], format: format, credentials: credentials, options: options)
        }
    }

    struct Plan: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the SQL of the registered migrations, without a database"
        )

        enum Direction: String, CaseIterable, ExpressibleByArgument {
            case up, down
        }

        @Option(name: .long, help: "Print only this migration, by its full ID, such as 1796836196_create_users.")
        var migration: String?

        @Option(name: .long, help: "up, the default, or down for the rollback SQL, newest first.")
        var direction: Direction?

        @OptionGroup var options: BuildOptions

        func run() async throws {
            let arguments = ["plan"] + (migration.map { ["--migration", $0] } ?? []) + (direction.map { ["--direction", $0.rawValue] } ?? [])
            try await Migrate.launch(arguments, credentials: nil, options: options, database: false)
        }
    }

    /// Runs `<App> migrate <arguments>` after checking that the app's command takes them.
    ///
    /// The format is passed as `SPECTRO_MIGRATION_FORMAT`, which the app reads without a
    /// registry as well, where `--format` is not an option.
    static func launch(
        _ arguments: [String], format: Format? = nil, credentials: Credentials?, options: BuildOptions, database: Bool = true
    ) async throws {
        let context = try resolveProject()
        let verb = arguments[0]
        if !ProjectDiscovery.hasMigrationRegistry(root: context.root, appName: context.appName) {
            let problem = verb == "plan" ? "roost migrate plan" : credentials?.given.first.map(\.option)
            if let problem {
                RoostUI.noora.error(.alert(
                    "\(problem) needs a migration registry, and this app keeps SQL migrations in Sources/Migrations/.",
                    takeaways: (credentials?.given.first.map { ["Set \(.command($0.variable)) instead."] } ?? [])
                        + ["Run \(.command("roost migrate convert")) to list them in a registry."]
                ))
                throw ExitCode.validationFailure
            }
        }
        if database { try DevDatabase.start(root: context.root, appName: context.appName) }
        // Only a terminal is drawn on; pipes, files, CI, and a chosen format get the app's output unchanged.
        let drawn: AppLauncher.Drawing? = format == nil && verb != "plan" && isatty(STDOUT_FILENO) != 0 ? .migrations : nil
        let status = try await AppLauncher.run(
            context, arguments: ["migrate"] + arguments + (credentials?.arguments ?? []), drawn: drawn,
            environment: format.map { [MigrationLine.formatVariable: $0.rawValue] } ?? [:], build: options.build
        )
        if status != 0 { throw ExitCode(status) }
    }
}
