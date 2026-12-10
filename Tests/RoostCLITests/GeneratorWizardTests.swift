import Foundation
import Testing
@testable import RoostCLI

/// Answers the wizard's questions from a script, as someone at the terminal would.
final class ScriptedPrompter: Prompter {
    private var answers: [String]
    private(set) var questions: [String] = []
    private(set) var rejections: [String] = []
    private(set) var said: [String] = []

    init(_ answers: [String]) {
        self.answers = answers
    }

    var unanswered: [String] { answers }

    private func next(_ question: String) -> String? {
        questions.append(question)
        guard !answers.isEmpty else {
            Issue.record("No answer left for '\(question)'")
            return nil
        }
        return answers.removeFirst()
    }

    func ask(_ question: String, hint: String?, check: @escaping (String) -> String?) -> String {
        while let answer = next(question) {
            guard let failure = check(answer) else { return answer }
            rejections.append(failure)
        }
        return ""
    }

    /// As in the terminal: type to filter the options, then Enter takes the first one left.
    func choose<Value>(_ question: String, hint: String?, filter: Bool, options: [Choice<Value>]) -> Value {
        let answer = next(question) ?? ""
        guard let choice = options.first(where: { answer.isEmpty || $0.label.localizedCaseInsensitiveContains(answer) }) else {
            Issue.record("No option of '\(question)' contains '\(answer)'")
            return options[0].value
        }
        return choice.value
    }

    func confirm(_ question: String, default answer: Bool) -> Bool {
        guard let reply = next(question), !reply.isEmpty else { return answer }
        return reply == "y"
    }

    func say(_ text: String) {
        said.append(text)
    }
}

@Suite("Generator wizard")
struct GeneratorWizardTests {
    let app = GeneratorWizard.Project(models: ["Monitor", "User", "UserToken"], hasLayout: true)

    @Test("Answers become the one-line gen schema command")
    func schemaCommand() throws {
        let prompter = ScriptedPrompter([
            "check", "Monitor", "Check",
            "monitor", "", "", "delete",
            "status", "string", "",
            "latency_ms", "int", "optional",
            "", "",
            "y",
        ])
        let answers = try #require(GeneratorWizard(prompter: prompter, project: app).schema())
        #expect(answers == .init(name: "Check", fields: ["monitor:reference:cascade", "status:string", "latency_ms:int?"]))
        #expect(answers.command("roost gen schema") == "roost gen schema Check monitor:reference:cascade status:string 'latency_ms:int?'")
        #expect(prompter.rejections.count == 2)
        #expect(prompter.unanswered.isEmpty)
        // Each stage says where it is among the steps.
        #expect(prompter.said.filter { $0.contains("roost gen schema  ") } == [
            "\nroost gen schema  [Model] › Fields › Preview",
            "\nroost gen schema  Model › [Fields] › Preview",
            "\nroost gen schema  Model › Fields › [Preview]",
        ])
        let recap = try #require(prompter.said.first { $0.contains("table:") })
        #expect(recap.contains(#""monitor_id" UUID NOT NULL REFERENCES "monitors"("id") ON DELETE CASCADE"#))
        #expect(recap.contains("latencyMs: Int?"))
        _ = try GenSchema.parse(answers.arguments)
    }

    @Test("Declining to generate returns nothing")
    func decline() {
        let prompter = ScriptedPrompter(["Check", "", "n"])
        #expect(GeneratorWizard(prompter: prompter, project: app).schema() == nil)
        #expect(prompter.said.last == "Nothing generated.")
    }

    @Test("A reference to another model is renamed after it")
    func referenceToOtherModel() throws {
        let prompter = ScriptedPrompter(["Post", "owner", "ref", "User", "", "", "", "", "y"])
        let answers = try #require(GeneratorWizard(prompter: prompter, project: app).schema())
        #expect(answers.fields == ["user:reference"])
        #expect(prompter.said.contains { $0.contains("the field is user") })
    }

    @Test("A reference to a model not generated yet keeps its name, without asking for the model")
    func referenceToMissingModel() throws {
        let prompter = ScriptedPrompter(["Post", "account_id", "", "optional", "", "", "", "y"])
        let answers = try #require(GeneratorWizard(prompter: prompter, project: .init(models: [], hasLayout: true)).schema())
        #expect(answers.fields == ["account_id:reference?"])
        #expect(!prompter.questions.contains { $0.contains("point to") })
    }

    @Test("A field name is asked again when it is taken, reserved or not an identifier")
    func fieldNames() throws {
        let prompter = ScriptedPrompter(["Tag", "label", "", "list", "label", "created_at", "Label", "count", "int", "", "", "", "y"])
        let answers = try #require(GeneratorWizard(prompter: prompter, project: app).schema())
        #expect(answers.fields == ["label:string[]", "count:int"])
        #expect(prompter.rejections.count == 3)
        #expect(answers.command("roost gen schema") == "roost gen schema Tag 'label:string[]' count:int")
    }

    @Test("Resource answers add the output, --bare and --scope options")
    func resourceOptions() throws {
        let json = ScriptedPrompter(["Todo", "title", "", "", "", "", "JSON", "y", "y"])
        let answers = try #require(GeneratorWizard(prompter: json, project: app).resource())
        #expect(answers.arguments == ["Todo", "title:string", "--json", "--scope", "user_id"])
        #expect(json.said.contains { $0.contains(#""user_id" UUID NOT NULL REFERENCES "users"("id")"#) })
        let command = try GenResource.parse(answers.arguments)
        #expect(command.json && command.scope == "user_id")

        let bare = ScriptedPrompter(["Todo", "", "HTML pages", "n", "n", "y"])
        #expect(GeneratorWizard(prompter: bare, project: app).resource()?.options == ["--bare"])
    }

    @Test("roost gen alone offers the generators, and typing a name leaves that one")
    func generatorMenu() {
        for generator in GeneratorWizard.Generator.allCases {
            let prompter = ScriptedPrompter([generator.rawValue])
            #expect(GeneratorWizard(prompter: prompter, project: app).generator() == generator)
            #expect(GeneratorWizard.Generator.allCases.filter { $0.label.localizedCaseInsensitiveContains(generator.rawValue) } == [generator])
        }
    }

    @Test("Each generator asks only for the options its command takes")
    func flows() throws {
        // A live resource writes its actions out and can belong to the signed-in user.
        let live = ScriptedPrompter(["Check", "status", "", "", "", "", "y", "y"])
        let liveAnswers = try #require(GeneratorWizard(prompter: live, project: app).answers(for: .live))
        #expect(liveAnswers.arguments == ["Check", "status:string", "--scope", "user_id"])
        #expect(liveAnswers.command("roost gen live") == "roost gen live Check status:string --scope user_id")
        #expect(!live.questions.contains { $0.contains("serve") || $0.contains("seven actions") })
        #expect(live.said.contains("\nroost gen live  Model › Fields › [Options] › Preview"))
        _ = try GenLive.parse(liveAnswers.arguments)

        // HTML pages can leave their actions to @Resource, and take no scope.
        let html = ScriptedPrompter(["Check", "", "n", "y"])
        let htmlAnswers = try #require(GeneratorWizard(prompter: html, project: app).answers(for: .html))
        #expect(htmlAnswers.arguments == ["Check", "--bare"])
        #expect(!html.questions.contains { $0.contains("signed-in") })
        _ = try GenHTML.parse(htmlAnswers.arguments)

        // A JSON API has no options to ask for.
        let json = ScriptedPrompter(["Check", "", "y"])
        let jsonAnswers = try #require(GeneratorWizard(prompter: json, project: app).answers(for: .json))
        #expect(jsonAnswers.arguments == ["Check"])
        #expect(json.unanswered.isEmpty)
        _ = try GenJSON.parse(jsonAnswers.arguments)

        // A context is written for a model the app has.
        let context = ScriptedPrompter(["Monitor", "name", "", "", "", "", "n", "y"])
        let contextAnswers = try #require(GeneratorWizard(prompter: context, project: app).answers(for: .context))
        #expect(contextAnswers.arguments == ["Monitor", "name:string"])
        #expect(context.questions.first == "Which model?")
        _ = try GenContext.parse(contextAnswers.arguments)
    }

    @Test("The fields are shown as a table, and can be changed or removed before going on")
    func reviewFields() throws {
        let prompter = ScriptedPrompter([
            "Check",
            "status", "", "",
            "url", "", "",
            "",                         // no more fields
            "change", "status", "int", "",
            "remove", "url",
            "add", "note", "text", "optional", "",
            "",                         // continue
            "y",
        ])
        let answers = try #require(GeneratorWizard(prompter: prompter, project: app).schema())
        #expect(answers.fields == ["status:int", "note:text?"])
        #expect(prompter.unanswered.isEmpty)
        // The table follows each change: after the two fields, then the change, then the removal.
        #expect(prompter.said.contains("""
            Field   Type    Column
            status  String  "status" TEXT NOT NULL
            url     String  "url" TEXT NOT NULL
            """))
        #expect(prompter.said.contains("""
            Field   Type  Column
            status  Int   "status" BIGINT NOT NULL DEFAULT 0
            """))
    }

    @Test("The preview lists the files, the routes and the migration before asking to generate")
    func preview() throws {
        let planned = GeneratorWizard.Preview(
            files: ["Sources/App/Models/Check.swift", "Sources/Migrations/1796932158_create_checks.sql"],
            routes: [#"resources("/checks", CheckController.self)"#],
            migration: "CREATE TABLE \"checks\" (\n    \"id\" UUID PRIMARY KEY\n);")
        let prompter = ScriptedPrompter(["Check", "", "y"])
        let answers = GeneratorWizard(prompter: prompter, project: app).answers(for: .json) { answers in
            #expect(answers.arguments == ["Check"])
            return planned
        }
        #expect(answers?.name == "Check")
        #expect(prompter.said.contains("""
            Files to write:
              Sources/App/Models/Check.swift
              Sources/Migrations/<timestamp>_create_checks.sql

            Routes added to App.swift:
              resources("/checks", CheckController.self)

            Migration:
              CREATE TABLE "checks" (
                  "id" UUID PRIMARY KEY
              );

            roost gen json Check

            """))

        // In an app with a migration registry, the migration is Swift in the app target.
        let swift = ScriptedPrompter(["Check", "", "y"])
        _ = GeneratorWizard(prompter: swift, project: app).answers(for: .json) { _ in
            GeneratorWizard.Preview(
                files: ["Sources/App/Migrations/1796932158_create_checks.swift"],
                migration: "struct CreateChecks: Migration {\n    static let id = \"1796932158_create_checks\"\n}")
        }
        #expect(swift.said.contains("""
            Files to write:
              Sources/App/Migrations/<timestamp>_create_checks.swift

            Migration:
              struct CreateChecks: Migration {
                  static let id = "<timestamp>_create_checks"
              }

            roost gen json Check

            """))

        // A generator that can't run says why, and nothing is asked.
        let refused = ScriptedPrompter(["Check", ""])
        let none = GeneratorWizard(prompter: refused, project: app).answers(for: .json) { _ in
            throw FileCreator.Conflict(path: "Sources/App/Models/Check.swift")
        }
        #expect(none == nil)
        #expect(refused.said.last?.hasSuffix("Nothing generated.") == true)
        #expect(refused.said.last?.contains("Refusing to overwrite 'Sources/App/Models/Check.swift'") == true)
        #expect(!refused.questions.contains { $0.hasPrefix("Generate") })
    }

    @Test("A migration is named in PascalCase")
    func migrationName() {
        let prompter = ScriptedPrompter(["add slug", "AddSlugToPosts"])
        #expect(GeneratorWizard(prompter: prompter, project: app).migrationName() == "AddSlugToPosts")
        #expect(prompter.rejections.count == 1)
    }

    @Test("Without a layout, a resource is not offered HTML pages, and without User, no scope")
    func resourceWithoutLayout() throws {
        let prompter = ScriptedPrompter(["Todo", "", "", "y"])
        let answers = try #require(GeneratorWizard(prompter: prompter, project: .init(models: [], hasLayout: false)).resource())
        #expect(answers.options == ["--json"])
        #expect(prompter.unanswered.isEmpty)
    }

    @Test("Typing a type's name leaves only that type", arguments: FieldType.allCases.map(\.rawValue) + ["reference"])
    func typeFilter(name: String) {
        let matches = GeneratorWizard.kinds(for: "value", models: []).filter { $0.label.localizedCaseInsensitiveContains(name) }
        #expect(matches.map(\.label).map { String($0.prefix { $0 != " " }) } == [name])
    }

    @Test("The likeliest type comes first", arguments: [
        ("monitor", "reference"), ("monitor_id", "reference"), ("checked_at", "date"), ("is_up", "bool"), ("status", "string"),
    ])
    func guesses(field: String, type: String) {
        let first = GeneratorWizard.kinds(for: field, models: ["Monitor"]).first?.label
        #expect(first?.hasPrefix(type + " ") == true)
    }

    @Test("The project's models are its model files")
    func projectModels() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Sources/Demo")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Models"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Views"), withIntermediateDirectories: true)
        for file in ["Models/Monitor.swift", "Models/Check.swift", "Models/README.md", "Views/layout.esw"] {
            try "".write(to: source.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        let project = GeneratorWizard.Project(ProjectContext(root: root.path, appName: "Demo"))
        #expect(project.models == ["Check", "Monitor"])
        #expect(project.hasLayout)
    }
}
