import ArgumentParser
import Foundation
@preconcurrency import Noora

struct GenAuth: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "auth",
        abstract: "Generate a complete authentication system (User, UserToken, registration, session and password reset controllers, requireAuth)"
    )

    func run() async throws {
        let context = try resolveProject()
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
        try FileCreator.create([
            ("\(source)/Models/User.swift", AuthTemplates.userModel()),
            ("\(source)/Models/UserToken.swift", AuthTemplates.userTokenModel()),
            ("\(source)/Routes/AuthRoutes.swift", AuthTemplates.authRoutes()),
            ("\(source)/Controllers/RegistrationController.swift", AuthTemplates.registrationController()),
            ("\(source)/Controllers/SessionController.swift", AuthTemplates.sessionController()),
            ("\(source)/Plugs/FetchCurrentUser.swift", AuthTemplates.requireAuthPlug()),
            ("\(source)/Contexts/AccountsContext.swift", AuthTemplates.authHelper()),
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
            ("Tests/\(context.appName)Tests/ResetPasswordTests.swift", AuthTemplates.resetPasswordTests(appName: context.appName)),
        ], in: context.root)
        try app.1.write(toFile: app.0, atomically: true, encoding: .utf8)
        RoostUI.noora.success(.alert("""
            Authentication generated and registered. Run 'roost migrate', or 'roost db setup' if the \
            database doesn't exist yet, then visit /auth/register. \
            Set the sender of password reset emails in Notifiers/UserNotifier.swift. \
            ResetPasswordTests uses the test database: run 'ROOST_ENV=test roost db setup' before 'swift test'.
            """))
    }
}
