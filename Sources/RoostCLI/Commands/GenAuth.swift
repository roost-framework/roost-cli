import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenAuth: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "auth",
        abstract: "Generate a complete authentication system (User, UserToken, registration, login, email confirmation, password reset and settings)"
    )

    func run() async throws {
        let context = try resolveProject()
        let lock = try context.lockForEditing()
        defer { close(lock) }
        let source = "Sources/\(context.appName)"
        guard FileManager.default.fileExists(atPath: "\(context.root)/\(source)/Views/layout.esw") else {
            throw ValidationError("Browser auth requires an ESW app with Views/layout.esw.")
        }
        let registry = ProjectDiscovery.hasMigrationRegistry(root: context.root, appName: context.appName)
        let users = ProjectEditor.nextMigration(in: context, description: "create_users", registry: registry)
        let tokens = ProjectEditor.nextMigration(in: context, description: "create_user_tokens", registry: registry, offset: 1)
        let app = try ProjectEditor.registeredApp(
            in: context, routes: ["scope(\"/auth\") { authRoutes() }"], plugs: ["fetchCurrentUser(),"],
            migrations: registry ? ["CreateUsers()", "CreateUserTokens()"] : [])
        try FileCreator.create(CoreComponents.missing(in: context) + [
            ("\(source)/Models/User.swift", AuthTemplates.userModel()),
            ("\(source)/Models/UserToken.swift", AuthTemplates.userTokenModel()),
            ("\(source)/Routes/AuthRoutes.swift", AuthTemplates.authRoutes()),
            ("\(source)/Controllers/RegistrationController.swift", AuthTemplates.registrationController()),
            ("\(source)/Controllers/SessionController.swift", AuthTemplates.sessionController()),
            ("\(source)/Controllers/ConfirmationController.swift", AuthTemplates.confirmationController()),
            ("\(source)/Controllers/SettingsController.swift", AuthTemplates.settingsController()),
            ("\(source)/Plugs/FetchCurrentUser.swift", AuthTemplates.requireAuthPlug()),
            ("\(source)/Contexts/AccountsContext.swift", AuthTemplates.authHelper(
                modelChangesets: ProjectDiscovery.usesModelChangesets(root: context.root))),
            (users.path, registry ? AuthTemplates.createUsersSwiftMigration(id: users.id) : AuthTemplates.createUserTableMigration()),
            (tokens.path, registry ? AuthTemplates.createUserTokensSwiftMigration(id: tokens.id) : AuthTemplates.createUserTokensTableMigration()),
            ("\(source)/Views/auth/login.esw", AuthTemplates.loginTemplate()),
            ("\(source)/Views/auth/register.esw", AuthTemplates.registerTemplate()),
            ("\(source)/Views/auth/LoginView.swift", AuthTemplates.view(name: "LoginView", template: "login.esw")),
            ("\(source)/Views/auth/RegisterView.swift", AuthTemplates.view(name: "RegisterView", template: "register.esw")),
            ("\(source)/Controllers/ResetPasswordController.swift", AuthTemplates.resetPasswordController()),
            ("\(source)/Notifiers/UserNotifier.swift", AuthTemplates.userNotifier(appName: context.appName)),
            ("\(source)/Views/auth/reset_request.esw", AuthTemplates.resetRequestTemplate()),
            ("\(source)/Views/auth/reset_password.esw", AuthTemplates.resetPasswordTemplate()),
            ("\(source)/Views/auth/ResetRequestView.swift", AuthTemplates.view(name: "ResetRequestView", template: "reset_request.esw")),
            ("\(source)/Views/auth/ResetPasswordView.swift", AuthTemplates.resetPasswordView()),
            ("\(source)/Views/auth/confirm.esw", AuthTemplates.confirmTemplate()),
            ("\(source)/Views/auth/confirm_request.esw", AuthTemplates.confirmRequestTemplate()),
            ("\(source)/Views/auth/ConfirmView.swift", AuthTemplates.confirmView()),
            ("\(source)/Views/auth/ConfirmRequestView.swift", AuthTemplates.view(name: "ConfirmRequestView", template: "confirm_request.esw")),
            ("\(source)/Views/auth/settings.esw", AuthTemplates.settingsTemplate()),
            ("\(source)/Views/auth/SettingsView.swift", AuthTemplates.settingsView()),
            ("Tests/\(context.appName)Tests/AuthTestSupport.swift", AuthTemplates.authTestSupport(appName: context.appName)),
            ("Tests/\(context.appName)Tests/ResetPasswordTests.swift", AuthTemplates.resetPasswordTests(appName: context.appName)),
            ("Tests/\(context.appName)Tests/ConfirmationTests.swift", AuthTemplates.confirmationTests(appName: context.appName)),
            ("Tests/\(context.appName)Tests/SettingsTests.swift", AuthTemplates.settingsTests(appName: context.appName)),
        ], in: context.root)
        try FileCreator.update(app, in: context.root)
        RoostUI.noora.success(.alert(
            "Generated authentication: registration, login, email confirmation, password reset, and settings.",
            takeaways: GeneratorSteps.migrate(table: "users")
                + [
                    "Run \(.command("roost server")) and open /auth/register; link /auth/settings from your layout",
                    "Set the sender of confirmation and password reset emails in \(source)/Notifiers/UserNotifier.swift",
                    "The auth tests use the test database: run \(.command("ROOST_ENV=test roost db setup")), then \(.command("swift test"))",
                ]
        ))
    }
}
