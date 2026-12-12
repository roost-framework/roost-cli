import ArgumentParser
import Foundation
@preconcurrency import Noora

extension Migrate {
    struct Convert: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move the app's SQL migrations to a migration registry, to write new ones in Swift",
            discussion: """
                For an app created before roost 3.5.0, which keeps SQL migrations in Sources/Migrations/. convert:

                  - moves the SQL files, unchanged, to Sources/<App>/Migrations/SQL/
                  - bundles them: resources: [.copy("Migrations/SQL")] in Package.swift
                  - lists them in App.swift's var migrations: MigrationRegistry?

                The files keep their names, so their IDs stay the same, and a database that applied them \
                doesn't run them again. roost then builds the app and checks that the registry lists the same \
                migrations; if the app doesn't build, or the list differs, it puts everything back. \
                Afterwards the generators write Swift migrations, which run after the SQL ones.
                """
        )

        @Flag(name: .long, help: "Print what would change, and change nothing.")
        var dryRun = false

        func run() async throws {
            let context = try resolveProject()
            let lock = try context.lockForEditing()
            defer { close(lock) }
            let conversion: MigrationConversion
            do throws(MigrationConversion.Refusal) {
                conversion = try MigrationConversion.plan(root: context.root, appName: context.appName)
            } catch {
                RoostUI.noora.error(.alert("\(error.description)", takeaways: error.takeaways.map { "\($0)" }))
                throw ExitCode.failure
            }
            if dryRun {
                for step in conversion.steps { print(Self.line(step, tone: .info)) }
                print(RoostUI.paint(.muted, "Nothing changed. Run 'roost migrate convert' to make these changes."))
                return
            }
            try conversion.apply()
            for step in conversion.steps { print(Self.line(step, tone: .success)) }
            try await verify(conversion, in: context)
        }

        /// Builds the app and compares the IDs its registry lists with the files' names.
        /// Puts the app back as it was when either fails.
        private func verify(_ conversion: MigrationConversion, in context: ProjectContext) async throws {
            func revert(_ message: String, _ takeaways: [String]) -> ExitCode {
                conversion.undo()
                RoostUI.noora.error(.alert("\(message) roost put the app back as it was.", takeaways: takeaways.map { "\($0)" }))
                return ExitCode.failure
            }
            fflush(nil)
            guard case .executable(let executable) = try await AppLauncher.built(context, force: true) else {
                throw revert("\(context.appName) doesn't build with the registry.",
                             ["Fix the errors above, which may predate the conversion, then run 'roost migrate convert' again."])
            }
            let plan = try await AppLauncher.captured([executable, "migrate", "plan"], in: URL(fileURLWithPath: context.root))
            let output = String(decoding: plan.output, as: UTF8.self)
            let listed = Self.migrationIDs(inPlan: output)
            guard plan.status == 0 else {
                FileHandle.standardError.write(plan.output)
                throw revert("'\(context.appName) migrate plan' failed with the registry.", ["Its output is above."])
            }
            guard listed == conversion.ids else {
                let missing = Set(conversion.ids).subtracting(listed).sorted(), extra = Set(listed).subtracting(conversion.ids).sorted()
                throw revert("The registry doesn't list the migrations that Sources/Migrations/ held.",
                             (missing.isEmpty ? [] : ["Missing: \(missing.joined(separator: ", "))"])
                                 + (extra.isEmpty ? [] : ["Not in Sources/Migrations/: \(extra.joined(separator: ", "))"]))
            }
            let count = listed.count == 1 ? "1 migration" : "\(listed.count) migrations"
            RoostUI.noora.success(.alert(
                "\(.primary(context.appName)) lists its migrations in a registry: the same \(count), with the same IDs.",
                takeaways: [
                    "\(.command("roost migrate status")) shows them against the database.",
                    "\(.command("roost gen migration AddSlugToPosts")) and the other generators now write Swift migrations.",
                ]
            ))
        }

        /// A change, as Rails and Phoenix generators print theirs: `  move    <from> → <to>`.
        static func line(_ step: (verb: String, path: String), tone: Tone) -> String {
            RoostUI.change(step.verb, step.path, tone)
        }

        /// The IDs that `<App> migrate plan` prints, each on a line of its own as `-- <id>`.
        static func migrationIDs(inPlan output: String) -> [String] {
            output.split(separator: "\n").compactMap { line in
                line.wholeMatch(of: #/-- ([0-9]+_\S+)/#).map { String($0.output.1) }
            }
        }
    }
}
