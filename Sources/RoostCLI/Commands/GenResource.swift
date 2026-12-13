import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenResource: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "resource",
        abstract: "Generate a complete CRUD resource (model, context, controller, views, migration)",
        discussion: "Without a model name, asks for the model, its fields and what it serves in the terminal."
    )

    @Argument(help: "Model name in PascalCase (e.g. Post). Leave it out to be asked.")
    var name: String?

    @Argument(help: "Fields in name:type format (e.g. title:string body:text published:bool)")
    var fields: [String] = []

    @Flag(name: .long, help: "Generate JSON API routes instead of HTML")
    var json = false

    @Flag(name: .long, help: "Generate both HTML and JSON API routes")
    var both = false

    @Flag(name: .long, help: "Generate only model, context, and migration (no routes/views)")
    var modelOnly = false

    @Option(name: .long, help: "Scope foreign key column (e.g. user_id)")
    var scope: String?

    @Flag(name: .long, help: "Leave the HTML controller's actions to @Resource's conventions instead of writing them out")
    var bare = false

    /// Set by `roost gen live`: the index is a live page instead of a template.
    var live = false

    func run() async throws {
        guard let name else {
            guard !(json || both || modelOnly || bare || live) && scope == nil else {
                throw ValidationError("Pass the model name with these options, or leave the options out to be asked.")
            }
            let context = try resolveProject()
            let wizard = try GeneratorWizard.inTerminal(context, example: "roost gen resource Post title:string")
            guard let answers = wizard.answers(for: .resource, preview: { try GenResource.parse($0.arguments).preview(in: context) })
            else { return }
            return try await GenResource.parse(answers.arguments).run()
        }
        let context = try resolveProject()
        let lock = try context.lockForEditing()
        defer { close(lock) }
        let plan = try plan(in: context)
        let app = try ProjectEditor.registeredApp(in: context, routes: plan.registrations, migrations: plan.migrations)
        try FileCreator.create(plan.files, in: context.root)
        if !plan.registrations.isEmpty || !plan.migrations.isEmpty { try FileCreator.update(app, in: context.root) }
        let routes = modelOnly ? "" : json ? " and its routes under /api" : " and its routes"
        let segment = toLowerFirst(pluralize(name))
        RoostUI.noora.success(.alert(
            "Generated \(.primary(name))\(routes).",
            takeaways: GeneratorSteps.migrate(table: pluralize(toSnakeCaseFromPascal(name)))
                + (modelOnly ? [] : ["Run \(.command("roost routes \(segment)")) to list its routes, then \(.command("roost server")) and open /\(json ? "api/" : "")\(segment)"])
                + ["Run \(.command("swift test"))"]
        ))
    }

    /// What the wizard shows before it asks to generate.
    func preview(in context: ProjectContext) throws -> GeneratorWizard.Preview {
        let plan = try plan(in: context)
        try FileCreator.checkAvailable(plan.files.map(\.0), in: context.root)
        return GeneratorWizard.Preview(
            files: plan.files.map(\.0), routes: plan.registrations,
            migration: plan.files.first { $0.0.contains("/Migrations/") }?.1)
    }

    /// The files the command writes, and the routes and the migration it adds to App.swift,
    /// without writing anything. The migration is added only to an app with a registry.
    func plan(in context: ProjectContext) throws -> (files: [(String, String)], registrations: [String], migrations: [String]) {
        guard let name else { throw ValidationError("Missing the model name.") }
        guard [json, both, modelOnly].filter({ $0 }).count <= 1 else {
            throw ValidationError("Choose one of --json, --both or --model-only.")
        }
        guard !bare || !(json || modelOnly) else {
            throw ValidationError("--bare applies to the HTML controller; drop --json and --model-only.")
        }
        // The generated controller uses @Resource(except:), which 3.1.0 added.
        if live, let resolved = ProjectDiscovery.resolvedFrameworkVersion(root: context.root),
           isVersion(resolved, olderThan: "3.1.0") {
            throw ValidationError("Generated live pages need swift-roost 3.1.0 or later; this app resolved \(resolved). Run 'swift package update swift-roost' first.")
        }
        try FieldParser.validateTypeName(name)
        try CoreComponents.checkModel(name, in: context, installing: !json && !modelOnly)
        let parsedFields = try FieldParser.parse(fields)
        if let scope {
            guard scope == "user_id" || modelOnly else {
                throw ValidationError("Generated authenticated routes currently support --scope user_id. Use --model-only for a custom scope and provide its route authentication explicitly.")
            }
            guard !parsedFields.contains(where: { $0.columnName == scope }) else {
                throw ValidationError("The scope column is generated automatically; remove it from the field list.")
            }
        }
        let modelChangesets = ProjectDiscovery.usesModelChangesets(root: context.root)
        let table = pluralize(toSnakeCaseFromPascal(name))
        let plural = pluralize(name)
        let source = "Sources/\(context.appName)"
        let registry = ProjectDiscovery.hasMigrationRegistry(root: context.root, appName: context.appName)
        let migration = ProjectEditor.nextMigration(in: context, description: "create_\(table)", registry: registry)
        let migrationType = toPascalCase("create_\(table)")
        var files = [
            ("\(source)/Models/\(name).swift", GeneratorTemplates.model(name: name, tableName: table, fields: parsedFields, scopeKey: scope)),
            ("\(source)/Contexts/\(plural)Context.swift", GeneratorTemplates.contextTemplate(name: name, pluralName: plural, fields: parsedFields, scopeKey: scope, broadcasts: live, modelChangesets: modelChangesets)),
            (migration.path, registry
                ? GeneratorTemplates.swiftMigration(name: migrationType, id: migration.id, tableName: table, fields: parsedFields, scopeKey: scope)
                : GeneratorTemplates.migration(tableName: table, fields: parsedFields, scopeKey: scope)),
            ("Tests/\(context.appName)Tests/\(name)InputTests.swift", GeneratorTemplates.inputTests(appName: context.appName, name: name, pluralName: plural, fields: parsedFields, modelChangesets: modelChangesets)),
        ]
        var registrations: [String] = []
        if !modelOnly {
            if !json {
                guard FileManager.default.fileExists(atPath: "\(context.root)/\(source)/Views/layout.esw") else {
                    throw ValidationError("HTML resources require ESW and Views/layout.esw. Use --json for an API-only app.")
                }
                files += try CoreComponents.missing(in: context)
                files.append(("\(source)/Controllers/\(name)Controller.swift", GeneratorTemplates.htmlController(name: name, pluralName: plural, scopeKey: scope, liveIndex: live, bare: bare)))
                files += [
                    ("\(source)/Views/\(table)/show.esw", GeneratorTemplates.showTemplate(name: name, fields: parsedFields)),
                    ("\(source)/Views/\(table)/form.esw", GeneratorTemplates.formTemplate(name: name, fields: parsedFields)),
                    ("\(source)/Views/\(table)/new.esw", GeneratorTemplates.newTemplate(name: name)),
                    ("\(source)/Views/\(table)/edit.esw", GeneratorTemplates.editTemplate(name: name)),
                ]
                files += GeneratorTemplates.htmlViews(name: name, fields: parsedFields)
                    .filter { !live || $0.0 != "\(plural)IndexView.swift" }
                    .map { ("\(source)/Views/\(table)/\($0.0)", $0.1) }
                if live {
                    let hasAuthSupport = FileManager.default.fileExists(
                        atPath: "\(context.root)/Tests/\(context.appName)Tests/AuthTestSupport.swift")
                    files += [
                        ("Tests/\(context.appName)Tests/\(plural)LiveTests.swift",
                         LiveTemplates.linkTests(appName: context.appName, pluralName: plural,
                                                 scoped: scope != nil, authSupport: hasAuthSupport)),
                        ("\(source)/Live/\(plural)Live.swift", LiveTemplates.livePage(name: name, pluralName: plural, scopeKey: scope, modelChangesets: modelChangesets)),
                        ("\(source)/Views/\(table)/\(plural)LiveView.swift", LiveTemplates.liveView(name: name, pluralName: plural)),
                        ("\(source)/Views/\(table)/index.live.hesw", LiveTemplates.liveTemplate(name: name, pluralName: plural, fields: parsedFields)),
                    ]
                    registrations.append(LiveTemplates.registration(pluralName: plural, scopeKey: scope))
                } else {
                    files.append(("\(source)/Views/\(table)/index.esw", GeneratorTemplates.listTemplate(name: name, fields: parsedFields)))
                }
                registrations.append(GeneratorTemplates.htmlRegistration(name: name, pluralName: plural))
            }
            if json || both {
                files.append(("\(source)/Controllers/\(name)APIController.swift", GeneratorTemplates.jsonController(name: name, pluralName: plural)))
                registrations.append(GeneratorTemplates.jsonRegistration(name: name, pluralName: plural))
            }
        }
        return (files, registrations, registry ? ["\(migrationType)()"] : [])
    }
}
