import Foundation

enum GeneratorTemplates {

    // MARK: - Model

    static func model(name: String, tableName: String, fields: [ParsedField], scopeKey: String? = nil) -> String {
        var lines = [
            "import Roost",
            "",
            "@Schema(\"\(tableName)\")",
            "struct \(name) {",
            "    @ID var id: UUID",
        ]

        if let scopeKey = scopeKey {
            lines.append("    @ForeignKey var \(toCamelCase(scopeKey)): UUID")
        }

        for field in fields {
            lines.append("    \(field.wrapper) var \(field.swiftName): \(field.swiftType)")
        }

        lines.append("    @Timestamp var createdAt: Date")
        lines.append("    @Timestamp var updatedAt: Date")
        lines.append("}")
        lines.append("")

        return lines.joined(separator: "\n")
    }

    // MARK: - Migration

    static func migration(tableName: String, fields: [ParsedField], scopeKey: String? = nil) -> String {
        var columns = [
            "    \"id\" UUID PRIMARY KEY DEFAULT gen_random_uuid()",
        ]

        if let scopeKey = scopeKey {
            let snakeKey = toSnakeCase(scopeKey)
            let refTable = pluralize(String(snakeKey.dropLast(3)))  // strip _id
            columns.append("    \"\(snakeKey)\" UUID NOT NULL REFERENCES \"\(refTable)\"(\"id\")")
        }

        for field in fields {
            columns.append("    \(field.sqlDefinition)")
        }

        columns.append("    \"created_at\" TIMESTAMPTZ NOT NULL DEFAULT NOW()")
        columns.append("    \"updated_at\" TIMESTAMPTZ NOT NULL DEFAULT NOW()")

        let columnsSQL = columns.joined(separator: ",\n")
        let indexedKeys = (scopeKey.map { [toSnakeCase($0)] } ?? []) + fields.filter(\.isReference).map(\.columnName)
        let indexes = indexedKeys.map { "CREATE INDEX \"\(tableName)_\($0)_index\" ON \"\(tableName)\" (\"\($0)\");" }.joined(separator: "\n")

        return """
        -- migrate:up
        CREATE TABLE "\(tableName)" (
        \(columnsSQL)
        );
        \(indexes)

        -- migrate:down
        DROP TABLE "\(tableName)";
        """
    }

    /// The table `migration(tableName:fields:scopeKey:)` creates, as a Swift migration for a registry.
    static func swiftMigration(name: String, id: String, tableName: String, fields: [ParsedField], scopeKey: String? = nil) -> String {
        var columns = [#"table.column("id", .uuid).primaryKey().default(.sql("gen_random_uuid()"))"#]
        var indexedKeys: [String] = []
        if let scopeKey {
            let owner = ParsedField(name: toSnakeCase(scopeKey), type: .uuid, isOptional: false, isReference: true, isArray: false)
            columns.append(owner.migrationColumn)
            indexedKeys.append(owner.columnName)
        }
        columns += fields.map(\.migrationColumn)
        indexedKeys += fields.filter(\.isReference).map(\.columnName)
        // NOW(), as the SQL migrations write it; timestamps() would write CURRENT_TIMESTAMP.
        columns += ["created_at", "updated_at"].map { #"table.column("\#($0)", .timestamptz).notNull().default(.sql("NOW()"))"# }
        let indexes = indexedKeys.map { #"CreateIndex("\#(tableName)_\#($0)_index", on: "\#(tableName)", columns: ["\#($0)"])"# }
        return swiftMigration(name: name, id: id, change: [
            "CreateTable(\"\(tableName)\") { table in",
        ] + columns.map { "    " + $0 } + ["}"] + indexes)
    }

    /// A migration with an empty `change`, which compiles but which Spectro refuses to plan
    /// until it holds an operation.
    static func emptySwiftMigration(name: String, id: String) -> String {
        """
        import Roost

        struct \(name): Migration {
            static let id = "\(id)"

            var change: MigrationPlan {
                get {
                    // Add operations here, such as AlterTable, CreateIndex or SQL(up:down:).
                    // Spectro's migration guide lists them all:
                    // https://github.com/roost-framework/Spectro/blob/main/docs/MIGRATIONS.md
                }
            }
        }

        """
    }

    /// A migration whose `change` holds these lines.
    static func swiftMigration(name: String, id: String, change: [String]) -> String {
        """
        import Roost

        struct \(name): Migration {
            static let id = "\(id)"

            var change: MigrationPlan {
        \(change.map { "        " + $0 }.joined(separator: "\n"))
            }
        }

        """
    }

    // MARK: - Empty Migration

    static func emptyMigration(description: String) -> String {
        let date = DateFormatter.migrationDate.string(from: Date())
        return """
        -- Migration: \(description)
        -- Created: \(date)

        -- migrate:up
        -- TODO: Add your migration SQL here

        -- migrate:down
        -- TODO: Add your rollback SQL here
        """
    }

    // MARK: - Context (Phoenix-Style)

    /// The `ResourceContext` that `@Resource` controllers, the JSON controller,
    /// and the live page read and write records through.
    /// - Parameter broadcasts: Whether writes tell the resource's live page, through the app's PubSub.
    static func contextTemplate(
        name: String, pluralName: String, fields: [ParsedField], scopeKey: String? = nil, broadcasts: Bool = false,
        modelChangesets: Bool = true
    ) -> String {
        let editable = fields.filter { $0.isFormField }
        let permitted = editable.map { "\\.\($0.swiftName)" }.joined(separator: ", ")
        let required = editable.filter { !$0.isOptional && !$0.isArray && ($0.type == .string || $0.type == .text) }
            .map { "\\.\($0.swiftName)" }
        let validation: String
        if modelChangesets {
            let rule = required.isEmpty ? "" : "\n            .validateRequired(\(required.joined(separator: ", ")))"
            validation = """
                /// Shared by create, update and live validation. Declare constraints here too.
                static func changeset(_ changes: Changes<\(name)>, for record: \(name)? = nil) throws -> ModelChangeset<\(name)> {
                    try changes.changeset(for: record)\(rule)
                }
            """
        } else {
            // Projects on Roost 3.6 and earlier have no ModelChangeset.
            let rules = required.map { "            .required(\($0))," }.joined(separator: "\n")
            validation = """
                static func validate(_ changes: Changes<\(name)>) async throws -> Changes<\(name)> {
                    try await changes.validated(using: [
            \(rules)
                    ])
                }
            """
        }
        let records = toLowerFirst(pluralName)
        // A live resource's writes broadcast to its topic, so every open page of the list updates.
        let change = broadcasts ? """


                /// What writes broadcast to the open pages of the list.
                enum Change: Codable, Sendable { case changed }
            """ : ""
        let pubSubField = broadcasts ? "\n    let pubSub: any RoostPubSub" : ""
        let changed = broadcasts ? "\n        await pubSub.broadcast(Change.changed, to: topic)" : ""
        /// Returns what `expression` writes, after the broadcast when there is one.
        func returning(_ expression: String, implicitly: Bool = false) -> String {
            broadcasts
                ? "let written = \(expression)\(changed)\n        return written"
                : implicitly ? expression : "return \(expression)"
        }
        let writer = scopeKey == nil ? "repo" : records
        let create: String
        let update: String
        if modelChangesets {
            create = returning("try await \(writer).save(Self.changeset(changes))", implicitly: true)
            update = """
            let record = try await get(id)
                    \(returning("try await \(writer).save(Self.changeset(changes, for: record))"))
            """
        } else if scopeKey == nil {
            create = """
            var record = \(name)()
                    try await Self.validate(changes).apply(to: &record)
                    \(returning("try await repo.insert(record)"))
            """
            update = """
            _ = try await get(id)
                    \(returning("try await repo.update(\(name).self, id: id, Self.validate(changes))"))
            """
        } else {
            create = returning("try await \(records).insert(Self.validate(changes))", implicitly: true)
            update = returning("try await \(records).update(id, Self.validate(changes))", implicitly: true)
        }
        let writes = """
            func create(_ changes: Changes<\(name)>) async throws -> \(name) {
                \(create)
            }

            func update(_ id: UUID, with changes: Changes<\(name)>) async throws -> \(name) {
                \(update)
            }
        """
        guard let scopeKey else {
            let pubSubParameter = broadcasts ? ", pubSub: any RoostPubSub = InMemoryPubSub()" : ""
            let topic = broadcasts ? """


                /// The topic of the open pages of the list.
                var topic: String { "\(records)" }
            """ : ""
            return """
            import Roost

            /// The \(records). Controllers and live pages read and write them here,
            /// and tests pass a transaction repository.
            struct \(pluralName)Context: ResourceContext {
                static let permitted = Permitted<\(name)>(\(permitted))
                let repo: any Repo\(pubSubField)

                init(repo: any Repo\(pubSubParameter)) {
                    self.repo = repo\(broadcasts ? "\n        self.pubSub = pubSub" : "")
                }
                init(_ conn: Connection) { self.init(repo: conn.repo()\(broadcasts ? ", pubSub: conn.pubSub" : "")) }\(change)\(topic)

                func list() async throws -> [\(name)] {
                    try await repo.query(\(name).self).orderBy(\\.createdAt, .asc).all()
                }

                func get(_ id: UUID) async throws -> \(name) {
                    try await repo.getOrFail(\(name).self, id: id)
                }

            \(writes)

                func delete(_ id: UUID) async throws {
                    _ = try await get(id)
                    try await repo.delete(\(name).self, id: id)\(changed)
                }

            \(validation)
            }
            """
        }
        let ownerField = toCamelCase(scopeKey)
        let isUser = scopeKey == "user_id"
        let owner = isUser ? "userID" : ownerField
        // Only the signed-in user can be read from a request. Another owner,
        // such as a team, is the app's to find.
        let conformance = isUser ? "ResourceContext" : "Sendable"
        let doc = isUser ? """
            /// The signed-in user's \(records). Every query and write goes through
            /// `\(records)`, which only reaches the user's own rows, including in tests
            /// that pass a transaction repository.
            """ : """
            /// One owner's \(records). Every query and write goes through `\(records)`,
            /// which only reaches the owner's rows. To serve it with `@Resource`, add
            /// `init(_ conn: Connection)`, which finds the request's owner, and
            /// conform to `ResourceContext`.
            """
        let connInit = isUser ? """


                /// A request without a signed-in user is a 401.
                init(_ conn: Connection) throws {
                    guard let userID = conn.authenticatedUserID.flatMap(UUID.init(uuidString:)) else {
                        throw NexusHTTPError(.unauthorized, message: "Authentication required")
                    }
                    self.init(repo: conn.repo(), userID: userID\(broadcasts ? ", pubSub: conn.pubSub" : ""))
                }
            """ : ""
        let topic = broadcasts ? """


                /// The topic of the open pages of the owner's list.
                var topic: String { "\(records):\\(\(records).owner)" }
            """ : ""
        return """
        import Roost

        \(doc)
        struct \(pluralName)Context: \(conformance) {
            static let permitted = Permitted<\(name)>(\(permitted))
            let \(records): ScopedRepo<\(name), UUID>\(pubSubField)

            init(repo: any Repo, \(owner): UUID\(broadcasts ? ", pubSub: any RoostPubSub = InMemoryPubSub()" : "")) {
                \(records) = repo.scoped(\\\(name).\(ownerField), to: \(owner))\(broadcasts ? "\n        self.pubSub = pubSub" : "")
            }\(connInit)\(change)\(topic)

            func list() async throws -> [\(name)] {
                try await \(records).query().orderBy(\\.createdAt, .asc).all()
            }

            func get(_ id: UUID) async throws -> \(name) {
                try await \(records).get(id)
            }

        \(writes)

            func delete(_ id: UUID) async throws {
                try await \(records).delete(id)\(changed)
            }

        \(validation)
        }
        """
    }

    // MARK: - Controllers

    static func jsonController(name: String, pluralName: String) -> String {
        let context = "\(pluralName)Context"
        return """
        import Roost

        struct \(name)APIController: Controller {
            enum Action: String, ControllerAction {
                case index, show, create, update, delete
            }

            static func action(_ action: Action) -> Plug {
                switch action {
        \(actionCases(["index", "show", "create", "update", "delete"]))
                }
            }

            static func index(_ conn: Connection) async throws -> Connection {
                try conn.json(value: await \(context)(conn).list())
            }

            static func show(_ conn: Connection) async throws -> Connection {
                let id: UUID = try conn.requireParam("id")
                return try conn.json(value: await \(context)(conn).get(id))
            }

            static func create(_ conn: Connection) async throws -> Connection {
                do {
                    return try conn.json(status: .created, value: await \(context)(conn).create(conn.permit(\(context).permitted)))
                } catch let errors as ValidationErrors {
                    return try conn.json(status: .unprocessableContent, value: errors)
                }
            }

            static func update(_ conn: Connection) async throws -> Connection {
                let id: UUID = try conn.requireParam("id")
                do {
                    return try conn.json(value: await \(context)(conn).update(id, with: conn.permit(\(context).permitted)))
                } catch let errors as ValidationErrors {
                    return try conn.json(status: .unprocessableContent, value: errors)
                }
            }

            static func delete(_ conn: Connection) async throws -> Connection {
                let id: UUID = try conn.requireParam("id")
                try await \(context)(conn).delete(id)
                return try conn.json(value: ["deleted": true])
            }
        }
        """
    }

    /// A `@Resource` controller. Each action is written out as the convention
    /// would run it, so the developer can read and change it; `bare` leaves
    /// them all to the conventions. A live index is always written, because it
    /// renders the live page instead of the index view.
    static func htmlController(name: String, pluralName: String, scopeKey: String? = nil, liveIndex: Bool = false, bare: Bool = false) -> String {
        let singular = toLowerFirst(name)
        let plural = toLowerFirst(pluralName)
        let human = humanize(name)
        let plugs = scopeKey == nil ? [] : [
            "    // Every action needs a signed-in user, whose ID scopes the context's queries.",
            "    static let plugs: [ActionPlug<Action>] = [.plug(requireAuth())]",
        ]
        // A live page serves the list, so the controller has no index.
        let index = liveIndex ? [] : ["""
                func index() async throws -> Connection {
                    try await conn.render(\(pluralName)IndexView(\(plural): context.list()), title: "\(humanize(pluralName))")
                }
            """]
        let actions = bare ? [] : index + ["""
                func new() throws -> Connection {
                    try conn.render(\(name)NewView(), title: "New \(human)")
                }
            """, """
                func create() async throws -> Connection {
                    do {
                        let \(singular) = try await context.create(conn.permit(Context.permitted))
                        return conn.putFlash(.info, "\(human) created").redirect(to: "/\(plural)/\\(\(singular).id)")
                    } catch let errors as ValidationErrors {
                        return try conn.render(\(name)NewView(values: conn.bodyParams, errors: errors), title: "New \(human)", status: .unprocessableContent)
                    }
                }
            """, """
                func show() async throws -> Connection {
                    try await conn.render(\(name)ShowView(\(singular): context.get(id)), title: "\(human)")
                }
            """, """
                func edit() async throws -> Connection {
                    try await conn.render(\(name)EditView(\(singular): context.get(id)), title: "Edit \(human)")
                }
            """, """
                func update() async throws -> Connection {
                    let context = try await self.context
                    do {
                        let \(singular) = try await context.update(id, with: conn.permit(Context.permitted))
                        return conn.putFlash(.info, "\(human) updated").redirect(to: "/\(plural)/\\(\(singular).id)")
                    } catch let errors as ValidationErrors {
                        let \(singular) = try await context.get(id)
                        return try conn.render(\(name)EditView(\(singular): \(singular), values: conn.bodyParams, errors: errors), title: "Edit \(human)", status: .unprocessableContent)
                    }
                }
            """, """
                func delete() async throws -> Connection {
                    try await context.delete(id)
                    return conn.putFlash(.info, "\(human) deleted").redirect(to: "/\(plural)")
                }
            """]
        let doc = bare ? """
            /// The \(plural) pages. `@Resource` writes the REST actions by convention,
            /// through `\(pluralName)Context` and the views beside the templates. Declare
            /// a method of the same name to replace one.
            """ : """
            /// The \(plural) pages. Each action is written as `@Resource`'s convention
            /// would run it, through `\(pluralName)Context` and the views beside the
            /// templates. Change a method to replace the convention, or delete it to
            /// go back to the convention.
            """
        let body = [plugs.joined(separator: "\n")].filter { !$0.isEmpty } + actions
        let list = liveIndex ? "\n/// The list is the live page `\(pluralName)Live`, so there is no `index`." : ""
        return """
        import Roost

        \(doc)\(list)
        @Resource\(liveIndex ? "(except: [.index])" : "")
        struct \(name)Controller {\(body.isEmpty ? "" : "\n" + body.joined(separator: "\n\n") + "\n")}

        """
    }

    /// The `App.swift` route lines for a generated resource.
    static func htmlRegistration(name: String, pluralName: String) -> String {
        "resources(\"/\(toLowerFirst(pluralName))\", \(name)Controller.self)"
    }

    static func jsonRegistration(name: String, pluralName: String) -> String {
        "scope(\"/api\") { resources(\"/\(toLowerFirst(pluralName))\", \(name)APIController.self) }"
    }

    /// The exhaustive `switch` cases mapping each action to its function.
    private static func actionCases(_ actions: [String]) -> String {
        actions.map { "        case .\($0): \($0)" }.joined(separator: "\n")
    }

    /// Editable Swift state and presentation helpers, created once by the CLI.
    static func htmlViews(name: String, fields: [ParsedField]) -> [(String, String)] {
        let singular = toLowerFirst(name)
        let plural = pluralize(singular)
        func view(_ type: String, _ template: String, _ body: String, doc: String = "", conformance: String = "") -> (String, String) {
            (type + ".swift", """
            import Roost

            \(doc)@ESWTemplate("\(template).esw")
            struct \(type)\(conformance) {
            \(body)
            }
            """)
        }
        return [
            view("\(pluralize(name))IndexView", "index", "    let \(plural): [\(name)]"),
            view("\(name)ShowView", "show", "    let \(singular): \(name)"),
            view("\(name)NewView", "new", """
                var values: [String: String] = [:]
                var errors = ValidationErrors()
            """),
            view("\(name)EditView", "edit", """
                let \(singular): \(name)
                var values: [String: String]
                var errors: ValidationErrors

                /// The form shows the fields `\(pluralize(name))Context.permitted` lists, as
                /// stored, or as submitted after a failed save.
                init(\(singular): \(name), values: [String: String]? = nil, errors: ValidationErrors = ValidationErrors()) {
                    self.\(singular) = \(singular)
                    self.values = values ?? FormValues(\(singular), \(pluralize(name))Context.permitted).values
                    self.errors = errors
                }
            """),
            view("\(name)Form", "form", """
                let values: [String: String]
                let errors: ValidationErrors
                let action: String
                let method: String
                let submit: String

                static func render(values: [String: String], errors: ValidationErrors, action: String, method: String, submit: String) -> String {
                    \(name)Form(values: values, errors: errors, action: action, method: method, submit: submit).render()
                }
            """, doc: """
            /// The form the new and edit pages share, as `<.\(componentTag(name + "Form"))>`: change
            /// its fields once, in form.esw.

            """, conformance: ": ESWComponent"),
        ]
    }

    /// The tag ESW maps to the component type `name`: `<.blog-post-form>` for
    /// `BlogPostForm`. ESW capitalizes each segment's first letter and keeps
    /// the rest, so an acronym keeps its case: `uRLLink-form` for `URLLinkForm`.
    static func componentTag(_ name: String) -> String {
        var tag = ""
        var previous: Character?
        for character in name {
            if character.isUppercase, let previous, previous.isLowercase || previous.isNumber {
                tag += "-" + character.lowercased()
            } else if previous == nil {
                tag += character.lowercased()
            } else {
                tag.append(character)
            }
            previous = character
        }
        return tag
    }

    // MARK: - ESW Views: Index (List)

    static func listTemplate(name: String, fields: [ParsedField]) -> String {
        let lowerName = toLowerFirst(name)
        let lowerPlural = pluralize(String(lowerName))

        let headerCells = fields.prefix(3).map { "<th>\($0.swiftName)</th>" }.joined(separator: "\n            ")
        let bodyCells = fields.prefix(3).map { "<td><%= \($0.displayValue(of: lowerName)) %></td>" }.joined(separator: "\n            ")

        return """
        <h1>\(name) List <Core.badge><%= \(lowerPlural).count %></Core.badge></h1>

        <p><a href="/\(lowerPlural)/new">New \(name)</a></p>

        <Core.table>
            <thead>
                <tr>
                \(headerCells)
                    <th>Actions</th>
                </tr>
            </thead>
            <tbody>
            <% for \(lowerName) in \(lowerPlural) { %>
                <tr>
                \(bodyCells)
                    <td>
                        <a href="/\(lowerPlural)/<%= \(lowerName).id %>">View</a>
                        <a href="/\(lowerPlural)/<%= \(lowerName).id %>/edit">Edit</a>
                    </td>
                </tr>
            <% } %>
            </tbody>
        </Core.table>
        """
    }

    // MARK: - ESW Views: Show (Detail)

    static func showTemplate(name: String, fields: [ParsedField]) -> String {
        let lowerName = toLowerFirst(name)
        let lowerPlural = pluralize(String(lowerName))

        let title = fields.first?.displayValue(of: lowerName) ?? "\(lowerName).id"
        let fieldLines = fields.filter { $0.isFormField }.map { field in
            "<p><strong>\(field.swiftName):</strong> <%= \(field.displayValue(of: lowerName)) %></p>"
        }.joined(separator: "\n    ")

        return """
        <h1><%= \(title) %></h1>

        <Core.card>
            <p><small>Created: <%= \(lowerName).createdAt.formatted(date: .abbreviated, time: .shortened) %></small></p>

            \(fieldLines)
        </Core.card>

        <p>
            <a href="/\(lowerPlural)">Back</a>
            <a href="/\(lowerPlural)/<%= \(lowerName).id %>/edit">Edit</a>
        </p>

        <Core.confirmation id={"confirm-delete-\(lowerName)-\\(\(lowerName).id)"} label="Delete" title="Delete \(name)?">
            <p><%= \(title) %></p>
            <.form action={"/\(lowerPlural)/\\(\(lowerName).id)"} method="delete">
                <Core.button type="submit">Delete</Core.button>
            </.form>
        </Core.confirmation>
        """
    }

    // MARK: - ESW Views: Form

    /// The fields of the form `new.esw` and `edit.esw` share, through the
    /// `\(name)Form` component.
    static func formTemplate(name: String, fields: [ParsedField]) -> String {
        let fieldInputs = fields.filter { $0.isFormField }.map { "    " + formInput(for: $0) }.joined(separator: "\n")
        return """
        <.form action={action} method={method}>
            <% let form = FormValues(values, errors: errors) %>
        \(fieldInputs)
            <Core.button type="submit"><%= submit %></Core.button>
        </.form>
        """
    }

    // MARK: - ESW Views: New

    static func newTemplate(name: String) -> String {
        let lowerPlural = pluralize(toLowerFirst(name))
        return """
        <h1>New \(name)</h1>

        <.\(componentTag(name + "Form")) values={values} errors={errors} action="/\(lowerPlural)" method="post" submit="Create \(name)" />

        <p><a href="/\(lowerPlural)">Back</a></p>
        """
    }

    // MARK: - ESW Views: Edit

    static func editTemplate(name: String) -> String {
        let lowerName = toLowerFirst(name)
        let lowerPlural = pluralize(lowerName)
        return """
        <h1>Edit \(name)</h1>

        <.\(componentTag(name + "Form")) values={values} errors={errors} action={"/\(lowerPlural)/\\(\(lowerName).id)"} method="put" submit="Update \(name)" />

        <p><a href="/\(lowerPlural)/<%= \(lowerName).id %>">Cancel</a></p>
        """
    }

    // MARK: - Legacy Alias

    static func detailTemplate(name: String, fields: [ParsedField]) -> String {
        showTemplate(name: name, fields: fields)
    }

    // MARK: - Filename Helpers

    /// Live pages and the generated form test both check the context's own rules.
    static func preview(context: String, modelChangesets: Bool) -> String {
        modelChangesets ? "try \(context).changeset(changes).requireValid()" : "_ = try await \(context).validate(changes)"
    }

    static func inputTests(appName: String, name: String, pluralName: String, fields: [ParsedField], modelChangesets: Bool = true) -> String {
        let values = fields.filter { $0.isFormField }.map { field -> String in
            let value: String
            if field.isArray { value = "[]" }
            else {
                switch field.type {
                case .string, .text: value = "Example"
                case .json: value = "{}"
                case .int, .double: value = "1"
                case .bool: value = "true"
                case .uuid: value = "00000000-0000-0000-0000-000000000001"
                case .date: value = "2026-01-01T12:00:00Z"
                case .data: value = "SGVsbG8="
                }
            }
            return "\"\(field.swiftName)\": \"\(value)\""
        }.joined(separator: ", ")
        return """
        import Roost
        import Testing
        @testable import \(appName)

        @Test("\(name) accepts valid form input")
        func \(toLowerFirst(name))ValidForm() async throws {
            let changes = try FormValues([\(values.isEmpty ? ":" : values)]).decode(\(pluralName)Context.permitted)
            \(preview(context: pluralName + "Context", modelChangesets: modelChangesets))
        }
        """
    }

    static func migrationFilename(tableName: String) -> String {
        let timestamp = Int(Date().timeIntervalSince1970)
        return "\(timestamp)_create_\(tableName).sql"
    }

    static func migrationFilename(description: String) -> String {
        let timestamp = Int(Date().timeIntervalSince1970)
        let sanitized = description
            .replacing(#/[^a-zA-Z0-9]/#) { _ in "_" }
            .lowercased()
            .replacing(#/__+/#) { _ in "_" }
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return "\(timestamp)_\(sanitized).sql"
    }

    /// A Roost form component for one field, named like the input struct's property.
    static func formInput(for field: ParsedField) -> String {
        let attributes = "field={form[\"\(field.swiftName)\"]} label=\"\(field.displayName)\""
        if field.isTextarea || field.isArray { return "<.textarea \(attributes) />" }
        if field.type == .bool && field.isOptional {
            return "<Core.optionalBoolean \(attributes) />"
        }
        switch field.type {
        case .bool: return "<.input \(attributes) type=\"checkbox\" />"
        case .int: return "<.input \(attributes) type=\"number\" />"
        case .double: return "<.input \(attributes) type=\"number\" attributes={[\"step\": \"any\"]} />"
        default: return "<.input \(attributes) />"
        }
    }
}

// MARK: - DateFormatter Extension

private extension DateFormatter {
    static let migrationDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
