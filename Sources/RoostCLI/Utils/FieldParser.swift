import Foundation

/// A parsed field from `name:type` CLI syntax.
///
/// Supports modifiers:
///   - `?` suffix or `:optional` for optional: `bio:text?`, `bio:text:optional`
///   - `[]` suffix for arrays: `tags:string[]`
///   - `reference` type for FKs: `post:reference`
///   - `:cascade` on a reference, to delete the record with the one it points to
///   - Legacy modifier syntax: `user_id:uuid:references`
struct ParsedField {
    let name: String
    let type: FieldType
    let isOptional: Bool
    let isReference: Bool
    let isArray: Bool
    /// Whether deleting the referenced record deletes this one. Without it, PostgreSQL
    /// refuses to delete a record that others reference.
    var cascades = false

    /// The Swift property name in camelCase.
    /// For references without `_id` suffix, appends `Id` (e.g. `post` → `postId`).
    var swiftName: String {
        let base = toCamelCase(name)
        if isReference && !name.hasSuffix("_id") && !name.hasSuffix("Id") {
            return base + "Id"
        }
        return base
    }

    /// The database column name in snake_case.
    /// For references without `_id` suffix, appends `_id` (e.g. `post` → `post_id`).
    var columnName: String {
        let base = toSnakeCase(name)
        if isReference && !base.hasSuffix("_id") {
            return base + "_id"
        }
        return base
    }

    /// The Swift type string (e.g. "String", "UUID?", "[String]").
    var swiftType: String {
        if isReference {
            return isOptional ? "UUID?" : "UUID"
        }
        if isArray {
            return isOptional ? "[\(type.swiftType)]?" : "[\(type.swiftType)]"
        }
        let base = type.swiftType
        return isOptional ? "\(base)?" : base
    }

    /// The Postgres column type (e.g. "TEXT", "UUID", "BIGINT[]").
    var postgresType: String {
        if isReference { return "UUID" }
        if isArray { return "\(type.postgresType)[]" }
        return type.postgresType
    }

    /// The Spectro property wrapper to use.
    var wrapper: String {
        if isReference { return "@ForeignKey" }
        return "@Column"
    }

    /// The SQL column definition for CREATE TABLE.
    var sqlDefinition: String {
        var parts = ["\"\(columnName)\" \(postgresType)"]
        if !isOptional {
            parts.append("NOT NULL")
        }
        if let defaultValue = type.defaultValue, !isOptional, !isReference, !isArray {
            parts.append("DEFAULT \(defaultValue)")
        }
        if isReference {
            parts.append("REFERENCES \"\(referencedTable)\"(\"id\")")
            if cascades { parts.append("ON DELETE CASCADE") }
        }
        return parts.joined(separator: " ")
    }

    /// The same column as `sqlDefinition`, declared in a Swift migration's `CreateTable`.
    var migrationColumn: String {
        var type = isReference ? ".uuid" : self.type.migrationType
        if isArray { type = ".array(\(type))" }
        var line = "table.column(\"\(columnName)\", \(type))"
        if !isOptional { line += ".notNull()" }
        // The SQL defaults, true and 0, are Swift literals too.
        if let defaultValue = self.type.defaultValue, !isOptional, !isReference, !isArray {
            line += ".default(\(defaultValue))"
        }
        if isReference { line += ".references(\"\(referencedTable)\"\(cascades ? ", onDelete: .cascade" : ""))" }
        return line
    }

    /// The table a reference points to: `post_id` points to `posts`.
    var referencedTable: String {
        pluralize(columnName.hasSuffix("_id") ? String(columnName.dropLast(3)) : columnName)
    }

    /// Human-readable label for forms (e.g. "firstName" → "FirstName").
    var displayName: String {
        swiftName.prefix(1).uppercased() + swiftName.dropFirst()
    }

    /// The HTML input type for form generation.
    var htmlInputType: String {
        if isReference { return "text" }
        switch type {
        case .string, .uuid: return "text"
        case .text, .json: return "textarea"
        case .int: return "number"
        case .double: return "number"
        case .bool: return "checkbox"
        case .date: return "datetime-local"
        case .data: return "file"
        }
    }

    /// The Swift expression a template outputs for this field of `record`, such as
    /// `post.title`. ESW only outputs strings, numbers, booleans and UUIDs, so a date is
    /// formatted, data is shown as base64, as the form takes it, and an array as its
    /// elements joined by commas.
    func displayValue(of record: String) -> String {
        let property = "\(record).\(swiftName)"
        // A reference is a UUID, whatever its type says.
        if isReference { return property }
        let value = property + (isOptional ? "?" : "")
        guard isArray else {
            switch type {
            case .date: return "\(value).formatted(date: .abbreviated, time: .shortened)"
            case .data: return "\(value).base64EncodedString()"
            default: return property
            }
        }
        let strings = switch type {
        case .string, .text, .json: ""
        case .date: ".map { $0.formatted(date: .abbreviated, time: .shortened) }"
        case .data: ".map { $0.base64EncodedString() }"
        case .int, .double, .bool, .uuid: ".map(String.init(describing:))"
        }
        return "\(value)\(strings).joined(separator: \", \")"
    }

    /// Whether this field should be rendered as a textarea in forms.
    var isTextarea: Bool {
        type == .text || type == .json
    }

    /// Explicit reference fields are supplied by the caller too. The ownership
    /// key from --scope is separate and is never included in this input list.
    var isFormField: Bool {
        true
    }
}

/// Supported CLI field types.
enum FieldType: String, CaseIterable {
    case string
    case text
    case int
    case double
    case bool
    case uuid
    case date
    case json
    case data

    var swiftType: String {
        switch self {
        case .string: "String"
        case .text: "String"
        case .int: "Int"
        case .double: "Double"
        case .bool: "Bool"
        case .uuid: "UUID"
        case .date: "Date"
        case .json: "String"
        case .data: "Data"
        }
    }

    var postgresType: String {
        switch self {
        case .string: "TEXT"
        case .text: "TEXT"
        case .int: "BIGINT"
        case .double: "NUMERIC"
        case .bool: "BOOLEAN"
        case .uuid: "UUID"
        case .date: "TIMESTAMPTZ"
        case .json: "JSONB"
        case .data: "BYTEA"
        }
    }

    /// The `MigrationColumnType` of `postgresType`. Spectro's `.numeric` takes a precision
    /// and a scale; `.named("numeric")` keeps the column unconstrained, as `NUMERIC`.
    var migrationType: String {
        switch self {
        case .string, .text: ".text"
        case .int: ".bigint"
        case .double: #".named("numeric")"#
        case .bool: ".boolean"
        case .uuid: ".uuid"
        case .date: ".timestamptz"
        case .json: ".jsonb"
        case .data: ".bytea"
        }
    }

    var defaultValue: String? {
        switch self {
        case .bool: "true"
        case .int: "0"
        case .double: "0"
        default: nil
        }
    }
}

/// Parses field strings from CLI arguments.
///
/// Supported formats:
///   - `name:type` — basic field
///   - `name:type?` or `name:type:optional` — optional field; the second needs no quotes in zsh
///   - `name:type[]` — array field (Postgres only)
///   - `name:reference` — foreign key (UUID + REFERENCES)
///   - `name:reference?` — optional foreign key
///   - `name:reference:cascade` — foreign key with ON DELETE CASCADE
///   - `name:uuid:references` — legacy reference syntax
enum FieldParser {
    static func validateTypeName(_ name: String) throws {
        guard name.wholeMatch(of: #/[A-Z][a-zA-Z0-9]*/#) != nil else {
            throw FieldParserError.invalidIdentifier(name)
        }
    }

    /// Names a model gets on its own, and Swift keywords.
    static let reservedFieldNames: Set<String> = ["id", "createdAt", "updatedAt", "created_at", "updated_at", "class", "struct", "enum", "let", "var", "self", "default", "return", "switch", "case", "protocol", "import", "extension", "func", "static", "private", "public", "internal", "init", "deinit", "subscript", "repeat", "where", "in", "for", "while", "if", "else", "nil", "true", "false", "try", "throw", "throws"]

    static func validateFieldName(_ name: String) throws {
        guard name.wholeMatch(of: #/[a-z][a-zA-Z0-9_]*/#) != nil, !reservedFieldNames.contains(name) else {
            throw FieldParserError.invalidIdentifier(name)
        }
    }

    static func parse(_ args: [String]) throws -> [ParsedField] {
        let parsed = try args.map { arg in
            let parts = arg.split(separator: ":", maxSplits: 3).map(String.init)
            guard parts.count >= 2 else {
                throw FieldParserError.invalidFormat(arg)
            }

            let name = parts[0]
            try validateFieldName(name)
            var typeStr = parts[1]

            // Check for ? suffix (optional)
            let optionalSuffix = typeStr.hasSuffix("?")
            if optionalSuffix { typeStr = String(typeStr.dropLast()) }

            // Check for [] suffix (array)
            let arraySuffix = typeStr.hasSuffix("[]")
            if arraySuffix { typeStr = String(typeStr.dropLast(2)) }

            // Check for reference type
            let isRefType = typeStr == "reference"
            if isRefType { typeStr = "uuid" }

            guard let type = FieldType(rawValue: typeStr) else {
                throw FieldParserError.unknownType(typeStr)
            }

            let modifiers = Set(parts.dropFirst(2))
            if let unknown = modifiers.subtracting(["optional", "references", "cascade"]).sorted().first {
                throw FieldParserError.unknownModifier(unknown)
            }
            let isReference = isRefType || modifiers.contains("references")
            guard isReference || !modifiers.contains("cascade") else {
                throw FieldParserError.cascadeWithoutReference(name)
            }

            return ParsedField(
                name: name,
                type: type,
                isOptional: optionalSuffix || modifiers.contains("optional"),
                isReference: isReference,
                isArray: arraySuffix,
                cascades: modifiers.contains("cascade")
            )
        }
        guard Set(parsed.map(\.columnName)).count == parsed.count,
              Set(parsed.map(\.swiftName)).count == parsed.count else {
            throw FieldParserError.invalidIdentifier("duplicate field")
        }
        return parsed
    }
}

enum FieldParserError: Error, CustomStringConvertible {
    case invalidFormat(String)
    case unknownType(String)
    case invalidIdentifier(String)
    case unknownModifier(String)
    case cascadeWithoutReference(String)

    var description: String {
        switch self {
        case .invalidFormat(let s):
            "Invalid field format '\(s)'. Expected name:type (e.g. name:string)"
        case .unknownType(let t):
            "Unknown type '\(t)'. Valid types: string, text, int, double, bool, date, json, data, uuid, reference"
        case .invalidIdentifier(let name):
            "Invalid or reserved identifier '\(name)'. Use a Swift identifier; model and app names must start with an uppercase letter."
        case .unknownModifier(let modifier):
            "Unknown modifier '\(modifier)'. Valid modifiers: optional, cascade (e.g. bio:text:optional, post:reference:cascade)"
        case .cascadeWithoutReference(let name):
            "'\(name)' is not a reference, so it has nothing to cascade from. Use \(name):reference:cascade."
        }
    }
}

// MARK: - String Helpers

/// Converts "category_id" or "categoryId" to "categoryId".
func toCamelCase(_ input: String) -> String {
    let parts = input.split(separator: "_")
    guard let first = parts.first else { return input }
    return String(first) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
}

/// Converts "categoryId" or "category_id" to "category_id".
func toSnakeCase(_ input: String) -> String {
    if input.contains("_") { return input }
    return input
        .replacing(#/([a-z])([A-Z])/#) { "\($0.output.1)_\($0.output.2)" }
        .lowercased()
}

/// The plural generated names use, such as `TodosIndexView` and the `todos` table.
/// Keep it in step with `pluralize` in swift-roost's ControllerMacros.swift, which
/// names the views and the context `@Resource` expects: both are tested against
/// the same word list, in FieldParserTests and the framework's ControllerMacroTests.
func pluralize(_ word: String) -> String {
    let lower = word.lowercased()
    let irregulars: [String: String] = [
        "person": "people", "child": "children", "man": "men",
        "woman": "women", "mouse": "mice", "goose": "geese",
        "tooth": "teeth", "foot": "feet", "datum": "data",
        "index": "indices", "matrix": "matrices", "vertex": "vertices",
        "ox": "oxen", "quiz": "quizzes", "status": "statuses",
    ]
    if let irregular = irregulars[lower] {
        return word.first?.isUppercase == true ? irregular.prefix(1).uppercased() + irregular.dropFirst() : irregular
    }
    if irregulars.values.contains(lower) { return word }
    for suffix in ["ies", "ves", "oes", "ses", "xes", "zes", "ches", "shes"] where lower.hasSuffix(suffix) {
        return word
    }
    if lower.hasSuffix("s") && !lower.hasSuffix("ss") && !lower.hasSuffix("us") && !lower.hasSuffix("is") && lower.count >= 4 {
        return word
    }
    if lower.hasSuffix("ss") || lower.hasSuffix("us") || lower.hasSuffix("sh") || lower.hasSuffix("ch")
        || lower.hasSuffix("x") || lower.hasSuffix("z")
    {
        return word + "es"
    }
    if lower.hasSuffix("is") { return String(word.dropLast(2)) + "es" }
    if lower.hasSuffix("y") && !["ay", "ey", "oy", "uy"].contains(where: lower.hasSuffix) {
        return String(word.dropLast()) + "ies"
    }
    if lower.hasSuffix("f") { return String(word.dropLast()) + "ves" }
    if lower.hasSuffix("fe") { return String(word.dropLast(2)) + "ves" }
    return word + "s"
}

/// A type name as words, as Phoenix's `human_singular`: `ReadingList` reads
/// "Reading list", and an acronym keeps its case, so `HTTPLog` reads "HTTP log".
/// A copy of `humanize` in swift-roost's ControllerMacros.swift, so generated
/// page titles and flash messages match the ones `@Resource` writes.
func humanize(_ name: String) -> String {
    var words: [String] = []
    let characters = Array(name)
    for (index, character) in characters.enumerated() {
        let previous = index > 0 ? characters[index - 1] : nil
        let next = index + 1 < characters.count ? characters[index + 1] : nil
        let startsWord = character.isUppercase && previous.map {
            $0.isLowercase || ($0.isUppercase && next?.isLowercase == true)
        } == true
        if words.isEmpty || startsWord { words.append("") }
        words[words.count - 1].append(character)
    }
    return words.enumerated().map { index, word in
        index == 0 || (word.count > 1 && word == word.uppercased()) ? word : word.lowercased()
    }.joined(separator: " ")
}

/// Converts "DonutShop" to "donut_shop".
func toSnakeCaseFromPascal(_ input: String) -> String {
    input
        .replacing(#/([a-z])([A-Z])/#) { "\($0.output.1)_\($0.output.2)" }
        .lowercased()
}

/// Converts "post" to "Post".
func toPascalCase(_ input: String) -> String {
    input.split(separator: "_")
        .map { $0.prefix(1).uppercased() + $0.dropFirst() }
        .joined()
}

/// Lowercases the first character: "Post" → "post", "PostComment" → "postComment".
func toLowerFirst(_ input: String) -> String {
    input.prefix(1).lowercased() + input.dropFirst()
}
