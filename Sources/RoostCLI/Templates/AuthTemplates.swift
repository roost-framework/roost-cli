import Foundation

enum AuthTemplates {

    // MARK: - User Model

    static func userModel() -> String {
        return """
        import Roost

        @Schema("users")
        struct User: Authenticatable {
            @ID var id: UUID
            @Column var email: String
            @Column var hashedPassword: String
            @Timestamp var createdAt: Date

            var authID: String { id.uuidString }
        }
        """
    }

    // MARK: - UserToken Model

    static func userTokenModel() -> String {
        return """
        import Roost

        @Schema("user_tokens")
        struct UserToken: Sendable {
            @ID var id: UUID
            @ForeignKey var userId: UUID
            @Column var token: String
            @Column var context: String
            @Column var sentTo: String?
            @Timestamp var createdAt: Date
        }
        """
    }

    // MARK: - SQL Migrations

    static func createUserTableMigration() -> String {
        return """
        -- migrate:up
        CREATE TABLE "users" (
            "id" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
            "email" TEXT NOT NULL UNIQUE,
            "hashed_password" TEXT NOT NULL,
            "created_at" TIMESTAMPTZ NOT NULL DEFAULT NOW()
        );

        -- migrate:down
        DROP TABLE "users";
        """
    }

    static func createUserTokensTableMigration() -> String {
        return """
        -- migrate:up
        CREATE TABLE "user_tokens" (
            "id" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
            "user_id" UUID NOT NULL REFERENCES "users"("id") ON DELETE CASCADE,
            "token" TEXT NOT NULL,
            "context" TEXT NOT NULL,
            "sent_to" TEXT,
            "created_at" TIMESTAMPTZ NOT NULL DEFAULT NOW()
        );

        CREATE INDEX "user_tokens_user_id_index" ON "user_tokens" ("user_id");
        CREATE UNIQUE INDEX "user_tokens_token_context_index" ON "user_tokens" ("token", "context");

        -- migrate:down
        DROP TABLE "user_tokens";
        """
    }

    // MARK: - Swift Migrations

    /// The tables of the SQL migrations above, for an app with a migration registry.
    /// AlterTable adds the constraint `UNIQUE` names `users_email_key`, which CreateTable can't declare.
    static func createUsersSwiftMigration(id: String) -> String {
        GeneratorTemplates.swiftMigration(name: "CreateUsers", id: id, change: [
            #"CreateTable("users") { table in"#,
            #"    table.column("id", .uuid).primaryKey().default(.sql("gen_random_uuid()"))"#,
            #"    table.column("email", .text).notNull()"#,
            #"    table.column("hashed_password", .text).notNull()"#,
            #"    table.column("created_at", .timestamptz).notNull().default(.sql("NOW()"))"#,
            "}",
            #"AlterTable("users") { table in"#,
            #"    table.unique("users_email_key", columns: ["email"])"#,
            "}",
        ])
    }

    static func createUserTokensSwiftMigration(id: String) -> String {
        GeneratorTemplates.swiftMigration(name: "CreateUserTokens", id: id, change: [
            #"CreateTable("user_tokens") { table in"#,
            #"    table.column("id", .uuid).primaryKey().default(.sql("gen_random_uuid()"))"#,
            #"    table.column("user_id", .uuid).notNull().references("users", onDelete: .cascade)"#,
            #"    table.column("token", .text).notNull()"#,
            #"    table.column("context", .text).notNull()"#,
            #"    table.column("sent_to", .text)"#,
            #"    table.column("created_at", .timestamptz).notNull().default(.sql("NOW()"))"#,
            "}",
            #"CreateIndex("user_tokens_user_id_index", on: "user_tokens", columns: ["user_id"])"#,
            #"CreateIndex("user_tokens_token_context_index", on: "user_tokens", columns: ["token", "context"]).unique()"#,
        ])
    }

    // MARK: - Auth Routes

    static func authRoutes() -> String {
        """
        import Roost

        /// Registration, login and password reset, mounted under `/auth` in App.swift.
        @RouteBuilder
        func authRoutes() -> [Route] {
            GET("/register", RegistrationController.self, .new)
            POST("/register", RegistrationController.self, .create)
            GET("/login", SessionController.self, .new)
            POST("/login", SessionController.self, .create)
            DELETE("/logout", SessionController.self, .delete)
            GET("/reset", ResetPasswordController.self, .new)
            POST("/reset", ResetPasswordController.self, .create)
            GET("/reset/password", ResetPasswordController.self, .edit)
            PUT("/reset/password", ResetPasswordController.self, .update)
        }
        """
    }

    // MARK: - Password reset

    /// The sender's address is written here: an app has no `ROOST_MAIL_FROM`.
    static func userNotifier(appName: String) -> String {
        #"""
        import Roost

        /// The emails generated authentication sends, through the app's mailer.
        struct UserNotifier {
            /// The sender of every email. Use an address your mail provider accepts for this app.
            static let sender = "\#(appName) <no-reply@example.com>"

            let mailer: any MailDelivery

            /// The link holds the raw reset token, which appears nowhere else.
            func deliverResetInstructions(to user: User, url: String) async throws {
                try await mailer.deliver(Email(to: user.email, from: Self.sender, subject: "Reset your password", body: """
                    Hi \(user.email),

                    You can choose a new password by visiting the link below:

                    \(url)

                    The link works once and expires in one hour. If you didn't ask to reset your password, ignore this email.
                    """))
            }
        }
        """#
    }

    static func resetPasswordController() -> String {
        """
        import Logging
        import Roost

        private let logger = Logger(label: "auth.reset_password")

        /// The field the reset request form submits.
        struct ResetRequest: Codable, Sendable {
            let email: String
        }

        /// The fields the new password form submits.
        struct NewPassword: Codable, Sendable {
            let token: String
            let password: String
        }

        /// Password reset by email. The link carries its token in the query string, which the
        /// request log leaves out, and the new password form sends it back in the body.
        struct ResetPasswordController: Controller {
            enum Action: String, ControllerAction {
                case new, create, edit, update
            }

            static func action(_ action: Action) -> Plug {
                switch action {
                case .new: new
                case .create: create
                case .edit: edit
                case .update: update
                }
            }

            static func new(_ conn: Connection) async throws -> Connection {
                try conn.render(ResetRequestView(), title: "Reset password")
            }

            /// Answers the same way whether or not the account exists.
            static func create(_ conn: Connection) async throws -> Connection {
                // Built before the lookup, so a missing ROOST_URL fails for every address alike.
                let link = try Roost.url("/auth/reset/password?token=")
                let accounts = AccountsContext(repo: conn.repo())
                if let form = try? conn.permit(ResetRequest.self), let user = try await accounts.user(email: form.email) {
                    let token = try await accounts.createToken(for: user, context: "reset_password")
                    do {
                        try await UserNotifier(mailer: conn.mailer).deliverResetInstructions(to: user, url: link + token)
                    } catch {
                        // A failed delivery gets the same answer too, or an error page would show which accounts
                        // exist. The log line holds neither the link nor the token.
                        logger.error("Password reset email not sent", metadata: ["error": "\\(error)"])
                    }
                }
                return conn.putFlash(.info, "If that email exists, a reset link is on its way").redirect(to: "/auth/login")
            }

            static func edit(_ conn: Connection) async throws -> Connection {
                let token = conn.queryParams["token"] ?? ""
                guard try await AccountsContext(repo: conn.repo()).user(forResetToken: token) != nil else {
                    return invalidLink(conn)
                }
                return try conn.render(ResetPasswordView(token: token), title: "Choose a new password")
            }

            static func update(_ conn: Connection) async throws -> Connection {
                let token = conn.bodyParams["token"] ?? ""
                do {
                    let form = try conn.permit(NewPassword.self)
                    guard try await AccountsContext(repo: conn.repo()).resetPassword(token: form.token, password: form.password) else {
                        return invalidLink(conn)
                    }
                    return conn.putFlash(.info, "Password changed. Log in with your new password").redirect(to: "/auth/login")
                } catch let errors as ValidationErrors {
                    let message = errors.fieldErrors.sorted { $0.key < $1.key }.flatMap { $0.value }.joined(separator: ". ")
                    return try conn.render(ResetPasswordView(token: token, error: message), title: "Choose a new password", status: .unprocessableContent)
                }
            }

            /// One answer for an unknown, used or expired link, which doesn't say which.
            private static func invalidLink(_ conn: Connection) -> Connection {
                conn.putFlash(.error, "The reset link is invalid or has expired").redirect(to: "/auth/reset")
            }
        }
        """
    }

    static func resetPasswordView() -> String {
        """
        import Roost

        @ESWTemplate("reset_password.esw")
        struct ResetPasswordView {
            var token: String
            var error: String? = nil
        }
        """
    }

    static func resetRequestTemplate() -> String {
        return """
        <main class="container">
            <article>
                <h1>Reset password</h1>
                <p>Enter your email and we'll send you a link to choose a new password.</p>
                <.form action="/auth/reset" method="post">
                    <label>
                        Email
                        <input type="email" name="email" required>
                    </label>
                    <button type="submit">Send reset link</button>
                </.form>
                <p><a href="/auth/login">Log in</a></p>
            </article>
        </main>
        """
    }

    static func resetPasswordTemplate() -> String {
        return """
        <main class="container">
            <article>
                <h1>Choose a new password</h1>
                <% if let error { %>
                <p role="alert" class="error"><%= error %></p>
                <% } %>
                <.form action="/auth/reset/password" method="put">
                    <input type="hidden" name="token" value="<%= token %>">
                    <label>
                        New password
                        <input type="password" name="password" required minlength="8">
                    </label>
                    <button type="submit">Change password</button>
                </.form>
            </article>
        </main>
        """
    }

    /// Walks the reset flow against the app's database, reading the link from `app.mailbox`.
    static func resetPasswordTests(appName: String) -> String {
        #"""
        import Foundation
        import Testing
        import Roost
        import RoostTest
        @testable import \#(appName)

        /// These tests use the app's test database: run `ROOST_ENV=test roost db setup` first.
        /// Each runs in a transaction that rolls back.
        @Suite("Password reset")
        struct ResetPasswordTests {
            @Test("A link from the mailbox sets a new password and ends every session")
            func resetThroughMailbox() async throws {
                try await withTestDatabase { repo in
                    // Lowercase, as registration stores addresses.
                    let email = "reset-\(UUID())@example.test".lowercased()
                    let user = try await insertUser(email: email, password: "old-password", in: repo)
                    let accounts = AccountsContext(repo: repo)
                    let (_, session) = try #require(try await accounts.login(email: email, password: "old-password"))
                    let app = try await TestApp(\#(appName).self, repository: repo)
                    let browser = app.browser()

                    // The request answers the same way whether or not the account exists.
                    var csrf = try await csrfToken(in: browser.get("/auth/reset"))
                    let unknown = try await browser.post("/auth/reset", form: ["email": "nobody-\(UUID())@example.test", "_csrf_token": csrf])
                    let unknownPage = try await browser.get("/auth/login").text
                    let known = try await browser.post("/auth/reset", form: ["email": email, "_csrf_token": csrf])
                    let knownPage = try await browser.get("/auth/login").text
                    #expect(unknown.status == .seeOther && known.status == .seeOther)
                    #expect(unknown.header("Location") == "/auth/login" && known.header("Location") == "/auth/login")
                    #expect(unknownPage.contains("If that email exists") && knownPage.contains("If that email exists"))

                    let sent = await app.mailbox.sentEmails
                    #expect(sent.map(\.to) == [email])
                    let mail = try #require(sent.first)
                    let raw = try #require(resetToken(in: mail.body))
                    let link = "/auth/reset/password?token=\(raw)"
                    // Stored hashed, with the address it was sent to.
                    #expect(try await repo.query(UserToken.self).where { $0.token == raw }.first() == nil)
                    let hash = Auth.sha256Hex(raw)
                    let stored = try #require(try await repo.query(UserToken.self)
                        .where { $0.token == hash && $0.context == "reset_password" }.first())
                    #expect(stored.sentTo == email)

                    let form = try await browser.get(link)
                    #expect(form.status == .ok)
                    csrf = try csrfToken(in: form)
                    let short = try await browser.post("/auth/reset/password", form: ["_method": "PUT", "token": raw, "password": "short", "_csrf_token": csrf])
                    #expect(short.status == .unprocessableContent)
                    let changed = try await browser.post("/auth/reset/password", form: ["_method": "PUT", "token": raw, "password": "new-password", "_csrf_token": csrf])
                    #expect(changed.status == .seeOther && changed.header("Location") == "/auth/login")

                    // Every token of the user is gone, so the old session no longer signs in.
                    #expect(try await accounts.user(for: session) == nil)
                    #expect(try await repo.query(UserToken.self).where { $0.userId == user.id }.count() == 0)
                    // A used link gets the answer an unknown one gets.
                    #expect(try await browser.get(link).header("Location") == "/auth/reset")
                    let reused = try await browser.post("/auth/reset/password", form: ["_method": "PUT", "token": raw, "password": "other-password", "_csrf_token": csrf])
                    #expect(reused.status == .seeOther && reused.header("Location") == "/auth/reset")

                    csrf = try await csrfToken(in: browser.get("/auth/login"))
                    let old = try await browser.post("/auth/login", form: ["email": email, "password": "old-password", "_csrf_token": csrf])
                    #expect(old.status == .unprocessableContent)
                    let login = try await browser.post("/auth/login", form: ["email": email, "password": "new-password", "_csrf_token": csrf])
                    #expect(login.status == .seeOther && login.header("Location") == "/")
                }
            }

            @Test("Expired links and links sent to an earlier address get the answer unknown ones get")
            func rejectedLinks() async throws {
                try await withTestDatabase { repo in
                    let email = "expired-\(UUID())@example.test".lowercased()
                    let user = try await insertUser(email: email, password: "old-password", in: repo)
                    let accounts = AccountsContext(repo: repo)
                    let expired = try await accounts.createToken(for: user, context: "reset_password")
                    let expiredHash = Auth.sha256Hex(expired)
                    let record = try #require(try await repo.query(UserToken.self).where { $0.token == expiredHash }.first())
                    _ = try await repo.executeRawQuery(
                        sql: #"UPDATE "user_tokens" SET "created_at" = NOW() - INTERVAL '2 hours' WHERE "id" = $1"#,
                        parameters: [record.id.toPostgresData()])
                    let moved = try await accounts.createToken(for: user, context: "reset_password")
                    _ = try await repo.update(User.self, id: user.id, changes: ["email": "moved-\(UUID())@example.test"])
                    let session = try await accounts.createToken(for: user, context: "session")

                    let app = try await TestApp(\#(appName).self, repository: repo)
                    let browser = app.browser()
                    for token in [expired, moved, session, "not-a-token"] {
                        let page = try await browser.get("/auth/reset/password?token=\(token)")
                        #expect(page.status == .seeOther && page.header("Location") == "/auth/reset")
                        let csrf = try await csrfToken(in: browser.get("/auth/reset"))
                        let update = try await browser.post("/auth/reset/password", form: ["_method": "PUT", "token": token, "password": "new-password", "_csrf_token": csrf])
                        #expect(update.status == .seeOther && update.header("Location") == "/auth/reset")
                    }
                    let unchanged = try #require(try await repo.get(User.self, id: user.id))
                    #expect(Auth.verifyPassword("old-password", against: unchanged.hashedPassword))
                }
            }
        }

        /// Runs `body` with a repository whose writes roll back, on the database `TestApp` would use.
        private func withTestDatabase(_ body: @escaping @Sendable (any Repo) async throws -> Void) async throws {
            let config = try #require(Roost.$environmentOverride.withValue(.test) { \#(appName)().database })
            let client = try SpectroClient(hostname: config.hostname, port: config.port,
                username: config.username, password: config.password, database: config.database)
            do {
                _ = try await client.repository().executeRawQuery(sql: #"SELECT 1 FROM "user_tokens" LIMIT 1"#)
            } catch {
                await client.shutdown()
                Issue.record("The test database \(config.database) isn't ready: run `ROOST_ENV=test roost db setup`. \(error)")
                return
            }
            do {
                try await withTestRollback(repository: client.repository(), body)
            } catch {
                await client.shutdown()
                throw error
            }
            await client.shutdown()
        }

        private func insertUser(email: String, password: String, in repo: any Repo) async throws -> User {
            var user = User()
            user.email = email
            user.hashedPassword = try Auth.hashPassword(password)
            return try await repo.insert(user)
        }

        private func csrfToken(in response: TestResponse) throws -> String {
            String(try #require(response.text.firstMatch(of: #/name="_csrf_token" value="([^"]+)"/#)).output.1)
        }

        /// The token in the email's absolute link.
        private func resetToken(in body: String) -> String? {
            body.firstMatch(of: #/https?://\S+/auth/reset/password\?token=([A-Za-z0-9_-]+)/#).map { String($0.output.1) }
        }
        """#
    }

    // MARK: - Auth Controllers

    static func registrationController() -> String {
        """
        import Roost

        struct RegistrationController: Controller {
            enum Action: String, ControllerAction {
                case new, create
            }

            static func action(_ action: Action) -> Plug {
                switch action {
                case .new: new
                case .create: create
                }
            }

            static func new(_ conn: Connection) async throws -> Connection {
                try conn.render(RegisterView(), title: "Register")
            }

            static func create(_ conn: Connection) async throws -> Connection {
                let email = conn.bodyParams["email"] ?? ""
                do {
                    let form = try conn.permit(Credentials.self)
                    let (user, token) = try await AccountsContext(repo: conn.repo()).register(
                        email: form.email, password: form.password)
                    return conn.loginUser(user, token: token).putFlash(.info, "Account created").redirectAfterLogin()
                } catch let errors as ValidationErrors {
                    let message = errors.fieldErrors.sorted { $0.key < $1.key }.flatMap { $0.value }.joined(separator: ". ")
                    return try conn.render(RegisterView(email: email, error: message), title: "Register", status: .unprocessableContent)
                }
            }
        }
        """
    }

    static func sessionController() -> String {
        """
        import Roost

        struct SessionController: Controller {
            enum Action: String, ControllerAction {
                case new, create, delete
            }

            static func action(_ action: Action) -> Plug {
                switch action {
                case .new: new
                case .create: create
                case .delete: delete
                }
            }

            static func new(_ conn: Connection) async throws -> Connection {
                try conn.render(LoginView(error: conn.flash.error), title: "Log in")
            }

            static func create(_ conn: Connection) async throws -> Connection {
                let email = conn.bodyParams["email"] ?? ""
                guard let form = try? conn.permit(Credentials.self),
                      let (user, token) = try await AccountsContext(repo: conn.repo()).login(
                        email: form.email, password: form.password) else {
                    return try conn.render(LoginView(email: email, error: "Invalid email or password"), title: "Log in", status: .unprocessableContent)
                }
                return conn.loginUser(user, token: token).putFlash(.info, "Logged in").redirectAfterLogin()
            }

            static func delete(_ conn: Connection) async throws -> Connection {
                if let token = conn.authSessionToken {
                    try await AccountsContext(repo: conn.repo()).revoke(token: token)
                }
                return conn.logoutUser().renewSessionID().deleteSession("_csrf_token").redirect(to: "/auth/login")
            }
        }
        """
    }

    // MARK: - Current user plug

    static func requireAuthPlug() -> String {
        """
        import Roost

        /// Fetch once for both browser routes and cookie-authenticated JSON routes.
        /// Protected scopes use Roost's `requireAuth()` after this plug.
        func fetchCurrentUser() -> Plug {
            { conn in
                guard let token = conn.authSessionToken else { return conn }
                guard let user = try await AccountsContext(repo: conn.repo()).user(for: token) else {
                    return conn.logoutUser()
                }
                return conn.setCurrentUser(user)
            }
        }
        """
    }

    // MARK: - Accounts context

    static func authHelper() -> String {
        """
        import Roost

        /// The fields the registration and login forms submit. Other fields are ignored.
        struct Credentials: Codable, Sendable {
            let email: String
            let password: String
        }

        struct AccountsContext: Sendable {
            let repo: any Repo
            static let sessionLifetime: TimeInterval = 24 * 60 * 60
            static let resetLifetime: TimeInterval = 60 * 60

            func register(email: String, password: String) async throws -> (User, String) {
                let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                var errors = ValidationErrors()
                if email.isEmpty || !email.contains("@") { errors.add(field: "email", "Enter a valid email address") }
                Self.checkPassword(password, into: &errors)
                guard errors.isValid else { throw errors }
                if try await repo.query(User.self).where({ $0.email == email }).first() != nil {
                    errors.add(field: "email", "Email is already taken")
                    throw errors
                }
                let hash = try Auth.hashPassword(password)
                let token = Auth.generateToken()
                do {
                    return try await repo.transaction { transaction in
                        var user = User()
                        user.email = email
                        user.hashedPassword = hash
                        let created = try await transaction.insert(user)
                        try await Self.store(token: token, userId: created.id, in: transaction)
                        return (created, token)
                    }
                } catch {
                    // The unique constraint also handles concurrent registrations.
                    if isUniqueConstraintViolation(error) {
                        var errors = ValidationErrors()
                        errors.add(field: "email", "Email is already taken")
                        throw errors
                    }
                    throw error
                }
            }

            func login(email: String, password: String) async throws -> (User, String)? {
                let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let user = try await repo.query(User.self).where({ $0.email == email }).first(),
                      Auth.verifyPassword(password, against: user.hashedPassword) else { return nil }
                let token = Auth.generateToken()
                try await Self.store(token: token, userId: user.id, in: repo)
                return (user, token)
            }

            func user(for token: String) async throws -> User? {
                let hash = Auth.sha256Hex(token)
                guard let match = try await repo.query(UserToken.self)
                    .where({ $0.token == hash && $0.context == "session" }).first(),
                    match.createdAt > Date().addingTimeInterval(-Self.sessionLifetime) else { return nil }
                return try await repo.get(User.self, id: match.userId)
            }

            func revoke(token: String) async throws {
                let hash = Auth.sha256Hex(token)
                if let match = try await repo.query(UserToken.self)
                    .where({ $0.token == hash && $0.context == "session" }).first() {
                    try await repo.delete(UserToken.self, id: match.id)
                }
            }

            func user(email: String) async throws -> User? {
                let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return try await repo.query(User.self).where({ $0.email == email }).first()
            }

            /// A new token for `context`, stored hashed with the address it is sent to.
            /// Only the returned value holds the raw token.
            func createToken(for user: User, context: String) async throws -> String {
                let token = Auth.generateToken()
                try await Self.store(token: token, userId: user.id, context: context, sentTo: user.email, in: repo)
                return token
            }

            /// The user a reset token was sent to, or nil when the token is unknown, used, expired,
            /// or was sent to an address the user no longer has.
            func user(forResetToken token: String) async throws -> User? {
                try await resetToken(token)?.user
            }

            /// Sets a new password with a reset token, then deletes every token of the user, sessions
            /// included, so the user's existing sessions end. Returns false for a token
            /// ``user(forResetToken:)`` rejects; throws `ValidationErrors` for a password registration rejects.
            func resetPassword(token: String, password: String) async throws -> Bool {
                guard let (user, record) = try await resetToken(token) else { return false }
                var errors = ValidationErrors()
                Self.checkPassword(password, into: &errors)
                guard errors.isValid else { throw errors }
                let hash = try Auth.hashPassword(password)
                // Deleting the token first uses it up: a second request with it finds nothing to delete.
                let deleted = try await repo.executeRawQuery(
                    sql: #"DELETE FROM "user_tokens" WHERE "id" = $1 RETURNING "id""#, parameters: [record.id.toPostgresData()])
                guard !deleted.isEmpty else { return false }
                _ = try await repo.executeRawQuery(
                    sql: #"DELETE FROM "user_tokens" WHERE "user_id" = $1"#, parameters: [user.id.toPostgresData()])
                _ = try await repo.update(User.self, id: user.id, changes: ["hashedPassword": hash])
                return true
            }

            private func resetToken(_ token: String) async throws -> (user: User, record: UserToken)? {
                let hash = Auth.sha256Hex(token)
                guard let match = try await repo.query(UserToken.self)
                    .where({ $0.token == hash && $0.context == "reset_password" }).first(),
                    match.createdAt > Date().addingTimeInterval(-Self.resetLifetime),
                    let user = try await repo.get(User.self, id: match.userId),
                    match.sentTo == user.email else { return nil }
                return (user, match)
            }

            /// Registration and password reset apply the same rule.
            private static func checkPassword(_ password: String, into errors: inout ValidationErrors) {
                if password.count < Auth.minimumPasswordLength { errors.add(field: "password", "Password must be at least 8 characters") }
            }

            private static func store(token: String, userId: UUID, context: String = "session", sentTo: String? = nil,
                                      in repo: any Repo) async throws {
                var record = UserToken()
                record.userId = userId
                record.token = Auth.sha256Hex(token)
                record.context = context
                record.sentTo = sentTo
                _ = try await repo.insert(record)
            }
        }
        """
    }

    // MARK: - Helpers

    static func migrationFilename(table: String) -> String {
        let timestamp = Int(Date().timeIntervalSince1970)
        return "\(timestamp)_create_\(table).sql"
    }

    // MARK: - ESW Templates

    static func view(name: String, template: String) -> String {
        """
        import Roost

        @ESWTemplate("\(template)")
        struct \(name) {
            var email: String = ""
            var error: String? = nil
        }
        """
    }

    static func loginTemplate() -> String {
        return """
        <main class="container">
            <article>
                <h1>Log in</h1>
                <% if let error { %>
                <p role="alert" class="error"><%= error %></p>
                <% } %>
                <.form action="/auth/login" method="post">
                    <label>
                        Email
                        <input type="email" name="email" value="<%= email %>" required>
                    </label>
                    <label>
                        Password
                        <input type="password" name="password" required>
                    </label>
                    <button type="submit">Log in</button>
                </.form>
                <p><a href="/auth/reset">Forgot your password?</a></p>
                <p>Don't have an account? <a href="/auth/register">Register</a></p>
            </article>
        </main>
        """
    }

    static func registerTemplate() -> String {
        return """
        <main class="container">
            <article>
                <h1>Register</h1>
                <% if let error { %>
                <p role="alert" class="error"><%= error %></p>
                <% } %>
                <.form action="/auth/register" method="post">
                    <label>
                        Email
                        <input type="email" name="email" value="<%= email %>" required>
                    </label>
                    <label>
                        Password
                        <input type="password" name="password" required minlength="8">
                    </label>
                    <button type="submit">Create account</button>
                </.form>
                <p>Already have an account? <a href="/auth/login">Log in</a></p>
            </article>
        </main>
        """
    }
}
