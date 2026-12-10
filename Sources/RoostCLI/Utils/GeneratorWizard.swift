import ArgumentParser
import Foundation
@preconcurrency import Noora

/// Asks for what `roost gen schema` and `roost gen resource` need when they run
/// in a terminal without a model name.
///
/// The answers become the arguments of the one-line command, which the command
/// then parses and runs, so both forms go through the same checks and write the
/// same files. The wizard prints that command before generating.
struct GeneratorWizard {
    /// What the wizard reads from the app before asking.
    struct Project {
        /// The app's models, named after the files in `Sources/<App>/Models`.
        var models: [String]
        /// Whether `Views/layout.esw` exists: HTML resources need it.
        var hasLayout: Bool

        init(models: [String], hasLayout: Bool) {
            self.models = models
            self.hasLayout = hasLayout
        }

        init(_ context: ProjectContext) {
            let source = "\(context.root)/Sources/\(context.appName)"
            let files = (try? FileManager.default.contentsOfDirectory(atPath: "\(source)/Models")) ?? []
            models = files.filter { $0.hasSuffix(".swift") }.map { String($0.dropLast(6)) }.sorted()
            hasLayout = FileManager.default.fileExists(atPath: "\(source)/Views/layout.esw")
        }
    }

    /// A model name, its fields in `name:type` form, and the command's options.
    struct Answers: Equatable {
        var name: String
        var fields: [String]
        var options: [String] = []

        var arguments: [String] { [name] + fields + options }

        /// The one-line command, quoted for the shell: zsh reads `?` and `[]` as patterns.
        func command(_ prefix: String) -> String {
            ([prefix] + arguments.map(shellQuoted)).joined(separator: " ")
        }
    }

    /// What a field holds, as the type question offers it.
    enum Kind: Equatable {
        case value(FieldType)
        case reference
    }

    /// Whether a field may be empty, and whether it holds a list.
    enum Shape: CaseIterable {
        case required, optional, list, optionalList

        var suffix: String {
            switch self {
            case .required: ""
            case .optional: "?"
            case .list: "[]"
            case .optionalList: "[]?"
            }
        }

        var label: String {
            switch self {
            case .required: "required"
            case .optional: "optional, can be NULL"
            case .list: "list, a Postgres array"
            case .optionalList: "optional list"
            }
        }
    }

    /// What a resource serves, which becomes its output flag.
    enum Output: CaseIterable {
        case html, json, both, modelOnly

        var flag: String? {
            switch self {
            case .html: nil
            case .json: "--json"
            case .both: "--both"
            case .modelOnly: "--model-only"
            }
        }

        var label: String {
            switch self {
            case .html: "HTML pages"
            case .json: "a JSON API"
            case .both: "HTML pages and a JSON API"
            case .modelOnly: "nothing yet: model, context and migration only"
            }
        }
    }

    let prompter: any Prompter
    let project: Project

    /// The wizard for the app in the current directory, asking in the terminal.
    ///
    /// - Parameter example: A one-line command, shown when there is no terminal to ask in.
    static func inTerminal(_ context: ProjectContext, example: String) throws -> GeneratorWizard {
        guard Terminal.isInteractive() else {
            throw ValidationError("Missing the model name, as in '\(example)'. Without one, the command asks for the model and its fields, which needs a terminal.")
        }
        return GeneratorWizard(prompter: NooraPrompter(noora: RoostUI.noora), project: Project(context))
    }

    // MARK: - Commands

    /// The arguments of `roost gen schema`, or nil when the user declines to generate them.
    func schema() -> Answers? {
        let answers = Answers(name: modelName(), fields: fields())
        return confirm(answers, command: "roost gen schema") ? answers : nil
    }

    /// The arguments of `roost gen resource`, or nil when the user declines to generate them.
    func resource() -> Answers? {
        var answers = Answers(name: modelName(), fields: fields())
        answers.options = resourceOptions(for: answers)
        return confirm(answers, command: "roost gen resource") ? answers : nil
    }

    // MARK: - Questions

    func modelName() -> String {
        prompter.ask("Model name", hint: "Singular and in PascalCase, like Check or BlogPost.") { input in
            if (try? FieldParser.validateTypeName(input)) == nil {
                return "Start with a capital letter and use letters and digits only, like Check or BlogPost."
            }
            if project.models.contains(input) {
                return "Models/\(input).swift already exists."
            }
            return nil
        }
    }

    /// Asks for fields until the user leaves the name empty.
    func fields() -> [String] {
        var fields: [String] = []
        while true {
            let used = Set(((try? FieldParser.parse(fields)) ?? []).flatMap { [$0.columnName, $0.swiftName] })
            let hint = fields.isEmpty
                ? "In snake_case, like latency_ms. Leave it empty to finish."
                : "Leave it empty to finish."
            let name = prompter.ask("Field name", hint: hint) { input in
                guard !input.isEmpty else { return nil }
                if (try? FieldParser.validateFieldName(input)) == nil {
                    return "Start with a lowercase letter, and don't use a Swift keyword or id, created_at or updated_at."
                }
                if used.contains(toSnakeCase(input)) || used.contains(toCamelCase(input)) {
                    return "There is already a field named \(input)."
                }
                return nil
            }
            if name.isEmpty { return fields }
            let field = field(named: name, used: used)
            do {
                _ = try FieldParser.parse(fields + [field])
                fields.append(field)
            } catch {
                prompter.say("\(error) Field \(name) was left out.")
            }
        }
    }

    func field(named name: String, used: Set<String>) -> String {
        let kind = choose(
            "Type of \(name)",
            hint: "Type to filter.",
            filter: true,
            options: Self.kinds(for: name, models: project.models)
        )
        switch kind {
        case .reference:
            let fieldName = referenceName(for: name, used: used)
            let shape = choose("Is \(fieldName) required?", options: [Shape.required, .optional].map { Choice($0, $0.label) })
            let model = toPascalCase(Self.referenceBase(of: fieldName))
            let cascades = choose(
                "When the \(model) is deleted",
                options: [
                    Choice(false, "refuse, while a record still points to it"),
                    Choice(true, "delete the records that point to it"),
                ])
            return "\(fieldName):reference\(shape.suffix)\(cascades ? ":cascade" : "")"
        case .value(let type):
            let shape = choose("Is \(name) required?", options: Shape.allCases.map { Choice($0, $0.label) })
            return "\(name):\(type.rawValue)\(shape.suffix)"
        }
    }

    /// The field name of a reference, which names the model it points to:
    /// `monitor` and `monitor_id` point to `Monitor`, in the `monitors` table.
    func referenceName(for name: String, used: Set<String>) -> String {
        let model = toPascalCase(Self.referenceBase(of: name))
        if project.models.contains(model) { return name }
        let others = project.models.filter { !used.contains(toSnakeCaseFromPascal($0) + "_id") }
        let options = others.map { Choice($0, $0) } + [Choice(model, "\(model), not generated yet")]
        let target = choose(
            "Which model does \(name) point to?",
            hint: "A reference is named after its model.",
            filter: true,
            options: options
        )
        guard target != model else { return name }
        let renamed = toSnakeCaseFromPascal(target)
        prompter.say("A reference is named after its model: the field is \(renamed), in the \(renamed)_id column.")
        return renamed
    }

    func resourceOptions(for answers: Answers) -> [String] {
        let outputs = Output.allCases.filter { project.hasLayout || ($0 != .html && $0 != .both) }
        let output = choose(
            "What should \(answers.name) serve?",
            hint: project.hasLayout ? nil : "HTML pages need Views/layout.esw, which this app doesn't have.",
            options: outputs.map { Choice($0, $0.label) }
        )
        var options = output.flag.map { [$0] } ?? []
        if output == .html || output == .both,
           !prompter.confirm("Write out the controller's seven actions, so you can change them?", default: true) {
            options.append("--bare")
        }
        let ownsUser = ((try? FieldParser.parse(answers.fields)) ?? []).contains { $0.columnName == "user_id" }
        if output != .modelOnly, project.models.contains("User"), !ownsUser,
           prompter.confirm("Does each \(answers.name) belong to the signed-in user?", default: false) {
            options += ["--scope", "user_id"]
        }
        return options
    }

    /// Shows the columns and the one-line command, then asks to generate.
    func confirm(_ answers: Answers, command: String) -> Bool {
        var fields = (try? FieldParser.parse(answers.fields)) ?? []
        if let index = answers.options.firstIndex(of: "--scope"), index + 1 < answers.options.count,
           let owner = try? FieldParser.parse(["\(answers.options[index + 1]):reference"]) {
            fields = owner + fields
        }
        let declarations = fields.map { "\($0.swiftName): \($0.swiftType)" }
        let width = (declarations.map(\.count).max() ?? 0) + 2
        var lines = ["\(answers.name), in the \(pluralize(toSnakeCaseFromPascal(answers.name))) table:"]
        lines += zip(declarations, fields).map { "  " + $0.padding(toLength: width, withPad: " ", startingAt: 0) + $1.sqlDefinition }
        if fields.isEmpty { lines.append("  no fields") }
        lines += ["", answers.command(command), ""]
        prompter.say(lines.joined(separator: "\n"))
        guard prompter.confirm("Generate \(answers.name)?", default: true) else {
            prompter.say("Nothing generated.")
            return false
        }
        return true
    }

    // MARK: - Choices

    /// Asks only when there is a choice to make.
    private func choose<Value>(_ question: String, hint: String? = nil, filter: Bool = false, options: [Choice<Value>]) -> Value {
        options.count == 1 ? options[0].value : prompter.choose(question, hint: hint, filter: filter, options: options)
    }

    /// The types a field can have, the likeliest for its name first.
    ///
    /// No label contains another type's name, so typing a type's name filters
    /// the list down to that type.
    static func kinds(for name: String, models: [String]) -> [Choice<Kind>] {
        var kinds = FieldType.allCases.map { Choice(Kind.value($0), label(for: $0)) }
            + [Choice(Kind.reference, "reference  a foreign key to another model")]
        if let guess = guess(for: name, models: models), let index = kinds.firstIndex(where: { $0.value == guess }) {
            kinds.insert(kinds.remove(at: index), at: 0)
        }
        return kinds
    }

    static func label(for type: FieldType) -> String {
        let detail = switch type {
        case .string: "String, one line"
        case .text: "paragraphs, in a textarea"
        case .int: "Int, BIGINT"
        case .double: "Double, NUMERIC"
        case .bool: "Bool, BOOLEAN"
        case .uuid: "UUID"
        case .date: "Date, TIMESTAMPTZ"
        case .json: "JSONB"
        case .data: "Data, BYTEA"
        }
        return type.rawValue.padding(toLength: 11, withPad: " ", startingAt: 0) + detail
    }

    /// The type a field's name suggests: `monitor_id`, or the name of a model,
    /// is a reference, `checked_at` a date, and `is_up` a boolean.
    static func guess(for name: String, models: [String]) -> Kind? {
        let snake = toSnakeCase(name)
        if snake.hasSuffix("_id") || models.contains(toPascalCase(snake)) { return .reference }
        if snake.hasSuffix("_at") || snake.hasSuffix("_on") { return .value(.date) }
        if snake.hasPrefix("is_") || snake.hasPrefix("has_") { return .value(.bool) }
        return nil
    }

    static func referenceBase(of name: String) -> String {
        let snake = toSnakeCase(name)
        return snake.hasSuffix("_id") ? String(snake.dropLast(3)) : snake
    }
}

/// An answer to a choice, shown by its label.
struct Choice<Value>: CustomStringConvertible, Equatable {
    let value: Value
    let label: String

    init(_ value: Value, _ label: String) {
        self.value = value
        self.label = label
    }

    var description: String { label }

    static func == (lhs: Choice, rhs: Choice) -> Bool { lhs.label == rhs.label }
}

/// How the wizard asks its questions: Noora in the terminal, a script in tests.
protocol Prompter {
    /// Asks until `check` returns nil for the answer, showing the message it returns otherwise.
    func ask(_ question: String, hint: String?, check: @escaping (String) -> String?) -> String
    func choose<Value>(_ question: String, hint: String?, filter: Bool, options: [Choice<Value>]) -> Value
    func confirm(_ question: String, default: Bool) -> Bool
    func say(_ text: String)
}

struct NooraPrompter: Prompter {
    let noora: Noora

    func ask(_ question: String, hint: String?, check: @escaping (String) -> String?) -> String {
        noora.textPrompt(
            prompt: "\(question)",
            description: hint.map { TerminalText(stringLiteral: $0) },
            validationRules: [CheckRule(check: check)]
        ).trimmingCharacters(in: .whitespaces)
    }

    func choose<Value>(_ question: String, hint: String?, filter: Bool, options: [Choice<Value>]) -> Value {
        noora.singleChoicePrompt(
            question: "\(question)",
            options: options,
            description: hint.map { TerminalText(stringLiteral: $0) },
            filterMode: filter ? .enabled : .disabled
        ).value
    }

    func confirm(_ question: String, default answer: Bool) -> Bool {
        noora.yesOrNoChoicePrompt(question: "\(question)", defaultAnswer: answer)
    }

    func say(_ text: String) {
        print(text)
    }
}

/// Noora asks a rule whether the input passes, then reads the rule's error,
/// so the rule keeps the message of its last check.
private final class CheckRule: ValidatableRule {
    struct Failure: ValidatableError {
        let message: String
    }

    let check: (String) -> String?
    private var message = ""

    init(check: @escaping (String) -> String?) {
        self.check = check
    }

    var error: ValidatableError { Failure(message: message) }

    func validate(input: String) -> Bool {
        guard let failure = check(input.trimmingCharacters(in: .whitespaces)) else { return true }
        message = failure
        return false
    }
}

/// Quotes an argument the shell would otherwise expand, such as `latency_ms:int?`.
func shellQuoted(_ argument: String) -> String {
    argument.allSatisfy { $0.isLetter || $0.isNumber || "_-:./=".contains($0) } ? argument : "'\(argument)'"
}
