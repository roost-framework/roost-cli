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
            /// When the user opened the link registration emailed, or `nil` until then.
            @Column var confirmedAt: Date?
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
            "confirmed_at" TIMESTAMPTZ,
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
            #"    table.column("confirmed_at", .timestamptz)"#,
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

        /// Registration, login, email confirmation, password reset and settings, mounted under `/auth` in App.swift.
        @RouteBuilder
        func authRoutes() -> [Route] {
            GET("/register", RegistrationController.self, .new)
            POST("/register", RegistrationController.self, .create)
            GET("/login", SessionController.self, .new)
            POST("/login", SessionController.self, .create)
            DELETE("/logout", SessionController.self, .delete)
            GET("/confirm", ConfirmationController.self, .edit)
            POST("/confirm", ConfirmationController.self, .update)
            GET("/confirm/new", ConfirmationController.self, .new)
            POST("/confirm/new", ConfirmationController.self, .create)
            GET("/reset", ResetPasswordController.self, .new)
            POST("/reset", ResetPasswordController.self, .create)
            GET("/reset/password", ResetPasswordController.self, .edit)
            PUT("/reset/password", ResetPasswordController.self, .update)
            GET("/settings", SettingsController.self, .edit)
            PUT("/settings/email", SettingsController.self, .updateEmail)
            PUT("/settings/password", SettingsController.self, .updatePassword)
            GET("/settings/confirm-email", SettingsController.self, .confirmEmail)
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

            /// The link holds the raw confirmation token.
            func deliverConfirmationInstructions(to user: User, url: String) async throws {
                try await mailer.deliver(Email(to: user.email, from: Self.sender, subject: "Confirm your account", body: """
                    Hi \(user.email),

                    You can confirm your account by visiting the link below:

                    \(url)

                    The link works once and expires in seven days. If you didn't create an account, ignore this email.
                    """))
            }

            /// Sent to the new address, so only its owner can make it the account's email.
            func deliverUpdateEmailInstructions(to email: String, url: String) async throws {
                try await mailer.deliver(Email(to: email, from: Self.sender, subject: "Confirm your new email", body: """
                    Hi,

                    You can make this address your account's email by visiting the link below while logged in:

                    \(url)

                    The link works once and expires in seven days. If you didn't ask for this change, ignore this email.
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
                    let raw = try #require(linkToken(in: mail.body, path: "/auth/reset/password"))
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
        """#
    }

    /// What the generated auth tests share: the test database, users, CSRF tokens and emailed links.
    static func authTestSupport(appName: String) -> String {
        #"""
        import Foundation
        import Testing
        import Roost
        import RoostTest
        @testable import \#(appName)

        /// Runs `body` with a repository whose writes roll back, on the database `TestApp` would use.
        func withTestDatabase(_ body: @escaping @Sendable (any Repo) async throws -> Void) async throws {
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

        func insertUser(email: String, password: String, in repo: any Repo) async throws -> User {
            var user = User()
            user.email = email
            user.hashedPassword = try Auth.hashPassword(password)
            return try await repo.insert(user)
        }

        /// A browser signed in through the login form.
        func signedIn(_ app: TestApp<\#(appName)>, email: String, password: String) async throws -> TestBrowser<\#(appName)> {
            let browser = app.browser()
            let csrf = try await csrfToken(in: browser.get("/auth/login"))
            let login = try await browser.post("/auth/login", form: ["email": email, "password": password, "_csrf_token": csrf])
            #expect(login.status == .seeOther)
            return browser
        }

        func csrfToken(in response: TestResponse) throws -> String {
            String(try #require(response.text.firstMatch(of: #/name="_csrf_token" value="([^"]+)"/#)).output.1)
        }

        /// The token of the email's absolute link to `path`.
        func linkToken(in body: String, path: String) -> String? {
            guard let link = body.firstMatch(of: #/https?://\S+/#).map({ String($0.output) }),
                  let start = link.range(of: path + "?token=") else { return nil }
            let token = link[start.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            return token.isEmpty ? nil : String(token)
        }
        """#
    }

    /// Walks confirmation against the app's database, reading the links from `app.mailbox`.
    static func confirmationTests(appName: String) -> String {
        #"""
        import Foundation
        import Testing
        import Roost
        import RoostTest
        @testable import \#(appName)

        /// These tests use the app's test database: run `ROOST_ENV=test roost db setup` first.
        /// Each runs in a transaction that rolls back.
        @Suite("Email confirmation")
        struct ConfirmationTests {
            @Test("Registration emails a link whose page confirms the account once")
            func confirmThroughMailbox() async throws {
                try await withTestDatabase { repo in
                    let email = "confirm-\(UUID())@example.test".lowercased()
                    let app = try await TestApp(\#(appName).self, repository: repo)
                    let browser = app.browser()
                    var csrf = try await csrfToken(in: browser.get("/auth/register"))
                    let registered = try await browser.post("/auth/register", form: ["email": email, "password": "a-password", "_csrf_token": csrf])
                    #expect(registered.status == .seeOther)
                    let user = try #require(try await AccountsContext(repo: repo).user(email: email))
                    #expect(user.confirmedAt == nil)

                    let mail = try #require(await app.mailbox.sentEmails.first)
                    #expect(mail.to == email)
                    let raw = try #require(linkToken(in: mail.body, path: "/auth/confirm"))
                    let page = try await browser.get("/auth/confirm?token=\(raw)")
                    #expect(page.status == .ok)
                    // Opening the link confirms nothing: the page's button does.
                    #expect(try await repo.get(User.self, id: user.id)?.confirmedAt == nil)
                    csrf = try csrfToken(in: page)
                    let confirmed = try await browser.post("/auth/confirm", form: ["token": raw, "_csrf_token": csrf])
                    #expect(confirmed.status == .seeOther && confirmed.header("Location") == "/")
                    #expect(try await repo.get(User.self, id: user.id)?.confirmedAt != nil)

                    // The link works once.
                    let reused = try await browser.post("/auth/confirm", form: ["token": raw, "_csrf_token": csrf])
                    #expect(reused.status == .seeOther && reused.header("Location") == "/auth/confirm/new")
                }
            }

            @Test("Another link goes only to an account that needs one, with the same answer for every address")
            func resend() async throws {
                try await withTestDatabase { repo in
                    let unconfirmed = try await insertUser(email: "unconfirmed-\(UUID())@example.test".lowercased(), password: "a-password", in: repo)
                    let confirmed = try await insertUser(email: "confirmed-\(UUID())@example.test".lowercased(), password: "a-password", in: repo)
                    _ = try await repo.update(User.self, id: confirmed.id, Changes<User>().setting(\.confirmedAt, to: Date()))
                    let app = try await TestApp(\#(appName).self, repository: repo)
                    let browser = app.browser()
                    let csrf = try await csrfToken(in: browser.get("/auth/confirm/new"))
                    for email in [unconfirmed.email, confirmed.email, "nobody-\(UUID())@example.test"] {
                        let response = try await browser.post("/auth/confirm/new", form: ["email": email, "_csrf_token": csrf])
                        #expect(response.status == .seeOther && response.header("Location") == "/auth/login")
                    }
                    #expect(await app.mailbox.sentEmails.map(\.to) == [unconfirmed.email])
                }
            }
        }
        """#
    }

    /// Walks the settings page against the app's database.
    static func settingsTests(appName: String) -> String {
        #"""
        import Foundation
        import Testing
        import Roost
        import RoostTest
        @testable import \#(appName)

        /// These tests use the app's test database: run `ROOST_ENV=test roost db setup` first.
        /// Each runs in a transaction that rolls back.
        @Suite("Account settings")
        struct SettingsTests {
            @Test("Settings need a signed-in user")
            func requiresLogin() async throws {
                try await withTestDatabase { repo in
                    let app = try await TestApp(\#(appName).self, repository: repo)
                    let page = try await app.browser().get("/auth/settings")
                    #expect(page.status == .seeOther && page.header("Location") == "/auth/login")
                }
            }

            @Test("A new email takes effect from the link sent to it, once")
            func changeEmail() async throws {
                try await withTestDatabase { repo in
                    let email = "settings-\(UUID())@example.test".lowercased()
                    let user = try await insertUser(email: email, password: "a-password", in: repo)
                    let app = try await TestApp(\#(appName).self, repository: repo)
                    let browser = try await signedIn(app, email: email, password: "a-password")
                    let csrf = try await csrfToken(in: browser.get("/auth/settings"))
                    let newEmail = "new-\(UUID())@example.test".lowercased()

                    let wrong = try await browser.post("/auth/settings/email", form: [
                        "_method": "PUT", "email": newEmail, "current_password": "wrong-password", "_csrf_token": csrf,
                    ])
                    #expect(wrong.status == .unprocessableContent)
                    let requested = try await browser.post("/auth/settings/email", form: [
                        "_method": "PUT", "email": newEmail, "current_password": "a-password", "_csrf_token": csrf,
                    ])
                    #expect(requested.status == .seeOther && requested.header("Location") == "/auth/settings")
                    // Nothing changes until the link is opened.
                    #expect(try await repo.get(User.self, id: user.id)?.email == email)

                    let mail = try #require(await app.mailbox.sentEmails.last)
                    #expect(mail.to == newEmail)
                    let raw = try #require(linkToken(in: mail.body, path: "/auth/settings/confirm-email"))
                    let changed = try await browser.get("/auth/settings/confirm-email?token=\(raw)")
                    #expect(changed.header("Location") == "/auth/settings")
                    #expect(try await browser.get("/auth/settings").text.contains("Email changed"))
                    let updated = try #require(try await repo.get(User.self, id: user.id))
                    #expect(updated.email == newEmail && updated.confirmedAt != nil)

                    _ = try await browser.get("/auth/settings/confirm-email?token=\(raw)")
                    #expect(try await browser.get("/auth/settings").text.contains("invalid or has expired"))
                }
            }

            @Test("A new password ends every other session and keeps this one")
            func changePassword() async throws {
                try await withTestDatabase { repo in
                    let email = "password-\(UUID())@example.test".lowercased()
                    let user = try await insertUser(email: email, password: "a-password", in: repo)
                    let accounts = AccountsContext(repo: repo)
                    let (_, other) = try #require(try await accounts.login(email: email, password: "a-password"))
                    let app = try await TestApp(\#(appName).self, repository: repo)
                    let browser = try await signedIn(app, email: email, password: "a-password")
                    let csrf = try await csrfToken(in: browser.get("/auth/settings"))

                    for (current, new) in [("wrong-password", "new-password"), ("a-password", "short")] {
                        let rejected = try await browser.post("/auth/settings/password", form: [
                            "_method": "PUT", "current_password": current, "password": new, "_csrf_token": csrf,
                        ])
                        #expect(rejected.status == .unprocessableContent)
                    }
                    let changed = try await browser.post("/auth/settings/password", form: [
                        "_method": "PUT", "current_password": "a-password", "password": "new-password", "_csrf_token": csrf,
                    ])
                    #expect(changed.status == .seeOther && changed.header("Location") == "/auth/settings")

                    #expect(try await accounts.user(for: other) == nil)
                    #expect(try await browser.get("/auth/settings").status == .ok)
                    let stored = try #require(try await repo.get(User.self, id: user.id))
                    #expect(Auth.verifyPassword("new-password", against: stored.hashedPassword))
                }
            }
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

            /// Signs the new user in and emails a confirmation link. The account works before it's confirmed.
            static func create(_ conn: Connection) async throws -> Connection {
                let email = conn.bodyParams["email"] ?? ""
                do {
                    let form = try conn.permit(Credentials.self)
                    let (user, token) = try await AccountsContext(repo: conn.repo()).register(
                        email: form.email, password: form.password)
                    await ConfirmationController.deliverInstructions(to: user, conn: conn)
                    return conn.loginUser(user, token: token).putFlash(.info, "Account created. Check your email to confirm it")
                        .redirectAfterLogin()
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
        #"""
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
            /// How long a confirmation link, or a link that changes an email, works.
            static let confirmLifetime: TimeInterval = 7 * 24 * 60 * 60

            func register(email: String, password: String) async throws -> (User, String) {
                let email = Self.normalize(email)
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
                let email = Self.normalize(email)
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
                let email = Self.normalize(email)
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
                try await sentToken(token, context: "reset_password", lifetime: Self.resetLifetime)?.user
            }

            /// Sets a new password with a reset token, then deletes every token of the user, sessions
            /// included, so the user's existing sessions end. Returns false for a token
            /// ``user(forResetToken:)`` rejects; throws `ValidationErrors` for a password registration rejects.
            func resetPassword(token: String, password: String) async throws -> Bool {
                guard let (user, record) = try await sentToken(token, context: "reset_password", lifetime: Self.resetLifetime)
                else { return false }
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

            /// Confirms the account a confirmation token was sent to, then deletes the user's
            /// confirmation tokens. Returns nil for a token that is unknown, used, expired, or was
            /// sent to an address the user no longer has.
            func confirm(token: String) async throws -> User? {
                guard let (user, _) = try await sentToken(token, context: "confirm", lifetime: Self.confirmLifetime)
                else { return nil }
                // Deleting the tokens first uses the link up: a second request finds nothing to delete.
                let deleted = try await repo.executeRawQuery(
                    sql: #"DELETE FROM "user_tokens" WHERE "user_id" = $1 AND "context" = 'confirm' RETURNING "id""#,
                    parameters: [user.id.toPostgresData()])
                guard !deleted.isEmpty else { return nil }
                guard user.confirmedAt == nil else { return user }
                return try await repo.update(User.self, id: user.id, Changes<User>().setting(\.confirmedAt, to: Date()))
            }

            /// Checks the user's password and a new address, then returns a token, for a link sent to
            /// that address, that makes it the user's email. Throws `ValidationErrors`.
            func requestEmailChange(for user: User, to newEmail: String, password: String) async throws -> (email: String, token: String) {
                let email = Self.normalize(newEmail)
                var errors = ValidationErrors()
                if !Auth.verifyPassword(password, against: user.hashedPassword) {
                    errors.add(field: "current_password", "Password is incorrect")
                }
                if email.isEmpty || !email.contains("@") {
                    errors.add(field: "email", "Enter a valid email address")
                } else if email == user.email {
                    errors.add(field: "email", "That is already your email")
                } else if try await self.user(email: email) != nil {
                    errors.add(field: "email", "Email is already taken")
                }
                guard errors.isValid else { throw errors }
                let token = Auth.generateToken()
                // The context names the current address, so the link stops working once the email changes.
                try await Self.store(token: token, userId: user.id, context: "change:\(user.email)", sentTo: email, in: repo)
                return (email, token)
            }

            /// Makes the address a change token was sent to the user's email, confirmed, then deletes
            /// the user's change tokens. Returns false for a token that is unknown, used, expired,
            /// another user's, or asked for from an address the user no longer has, and when the new
            /// address was taken in the meantime.
            func changeEmail(of user: User, token: String) async throws -> Bool {
                let hash = Auth.sha256Hex(token)
                let context = "change:\(user.email)"
                guard let match = try await repo.query(UserToken.self)
                    .where({ $0.token == hash && $0.context == context }).first(),
                    match.userId == user.id, let email = match.sentTo,
                    match.createdAt > Date().addingTimeInterval(-Self.confirmLifetime) else { return false }
                let deleted = try await repo.executeRawQuery(
                    sql: #"DELETE FROM "user_tokens" WHERE "user_id" = $1 AND "context" LIKE 'change:%' RETURNING "id""#,
                    parameters: [user.id.toPostgresData()])
                guard !deleted.isEmpty else { return false }
                do {
                    _ = try await repo.update(User.self, id: user.id,
                                              Changes<User>().setting(\.email, to: email).setting(\.confirmedAt, to: Date()))
                } catch let error where isUniqueConstraintViolation(error) {
                    return false
                }
                return true
            }

            /// Checks the user's current password and a new one, sets it, deletes every token of the
            /// user, so every session ends, and returns a session token for the request that changed
            /// it. Throws `ValidationErrors`.
            func changePassword(of user: User, current: String, to password: String) async throws -> String {
                var errors = ValidationErrors()
                if !Auth.verifyPassword(current, against: user.hashedPassword) {
                    errors.add(field: "current_password", "Password is incorrect")
                }
                Self.checkPassword(password, into: &errors)
                guard errors.isValid else { throw errors }
                let hash = try Auth.hashPassword(password)
                let token = Auth.generateToken()
                try await repo.transaction { transaction in
                    _ = try await transaction.executeRawQuery(
                        sql: #"DELETE FROM "user_tokens" WHERE "user_id" = $1"#, parameters: [user.id.toPostgresData()])
                    _ = try await transaction.update(User.self, id: user.id, Changes<User>().setting(\.hashedPassword, to: hash))
                    try await Self.store(token: token, userId: user.id, in: transaction)
                }
                return token
            }

            /// The user a token of `context` was sent to and its record, or nil when the token is
            /// unknown, used, older than `lifetime`, or was sent to an address the user no longer has.
            private func sentToken(_ token: String, context: String, lifetime: TimeInterval) async throws -> (user: User, record: UserToken)? {
                let hash = Auth.sha256Hex(token)
                guard let match = try await repo.query(UserToken.self)
                    .where({ $0.token == hash && $0.context == context }).first(),
                    match.createdAt > Date().addingTimeInterval(-lifetime),
                    let user = try await repo.get(User.self, id: match.userId),
                    match.sentTo == user.email else { return nil }
                return (user, match)
            }

            /// Addresses are stored trimmed and lowercased.
            private static func normalize(_ email: String) -> String {
                email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }

            /// Registration, password reset and settings apply the same rule.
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
        """#
    }

    // MARK: - Email confirmation

    static func confirmationController() -> String {
        #"""
        import Logging
        import Roost

        private let logger = Logger(label: "auth.confirmation")

        /// The field the form that asks for another link submits.
        struct ConfirmationRequest: Codable, Sendable {
            let email: String
        }

        /// Email confirmation. The link opens a page whose button confirms the account, so a mail
        /// scanner that follows links doesn't confirm it. The token travels in the query string and
        /// the form body, which the request log leaves out.
        struct ConfirmationController: Controller {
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

            /// The form that asks for another link.
            static func new(_ conn: Connection) async throws -> Connection {
                try conn.render(ConfirmRequestView(), title: "Resend confirmation")
            }

            /// Answers the same way whether or not the account exists or needs confirming.
            static func create(_ conn: Connection) async throws -> Connection {
                if let form = try? conn.permit(ConfirmationRequest.self),
                   let user = try await AccountsContext(repo: conn.repo()).user(email: form.email), user.confirmedAt == nil {
                    await deliverInstructions(to: user, conn: conn)
                }
                return conn.putFlash(.info, "If that email needs confirming, a link is on its way").redirect(to: "/auth/login")
            }

            static func edit(_ conn: Connection) async throws -> Connection {
                guard let token = conn.queryParams["token"], !token.isEmpty else { return invalidLink(conn) }
                return try conn.render(ConfirmView(token: token), title: "Confirm your account")
            }

            static func update(_ conn: Connection) async throws -> Connection {
                guard try await AccountsContext(repo: conn.repo()).confirm(token: conn.bodyParams["token"] ?? "") != nil else {
                    return invalidLink(conn)
                }
                return conn.putFlash(.info, "Email confirmed").redirect(to: conn.isAuthenticated ? "/" : "/auth/login")
            }

            /// Emails a confirmation link to the user. A failure is logged, without the link: the
            /// account works unconfirmed, and the user can ask for another link.
            static func deliverInstructions(to user: User, conn: Connection) async {
                do {
                    let link = try Roost.url("/auth/confirm?token=")
                    let token = try await AccountsContext(repo: conn.repo()).createToken(for: user, context: "confirm")
                    try await UserNotifier(mailer: conn.mailer).deliverConfirmationInstructions(to: user, url: link + token)
                } catch {
                    logger.error("Confirmation email not sent", metadata: ["error": "\(error)"])
                }
            }

            /// One answer for an unknown, used or expired link, which doesn't say which.
            private static func invalidLink(_ conn: Connection) -> Connection {
                conn.putFlash(.error, "The confirmation link is invalid or has expired").redirect(to: "/auth/confirm/new")
            }
        }
        """#
    }

    static func confirmView() -> String {
        """
        import Roost

        @ESWTemplate("confirm.esw")
        struct ConfirmView {
            var token: String
        }
        """
    }

    static func confirmTemplate() -> String {
        """
        <main class="container">
            <article>
                <h1>Confirm your account</h1>
                <.form action="/auth/confirm" method="post">
                    <input type="hidden" name="token" value="<%= token %>">
                    <button type="submit">Confirm my account</button>
                </.form>
            </article>
        </main>
        """
    }

    static func confirmRequestTemplate() -> String {
        """
        <main class="container">
            <article>
                <h1>Resend confirmation</h1>
                <p>Enter your email and we'll send you another link to confirm your account.</p>
                <.form action="/auth/confirm/new" method="post">
                    <label>
                        Email
                        <input type="email" name="email" required>
                    </label>
                    <button type="submit">Send confirmation link</button>
                </.form>
                <p><a href="/auth/login">Log in</a></p>
            </article>
        </main>
        """
    }

    // MARK: - Settings

    static func settingsController() -> String {
        #"""
        import Logging
        import Roost

        private let logger = Logger(label: "auth.settings")

        /// The fields the email form submits.
        struct EmailChange: Codable, Sendable {
            let email: String
            let currentPassword: String

            enum CodingKeys: String, CodingKey {
                case email
                case currentPassword = "current_password"
            }
        }

        /// The fields the password form submits.
        struct PasswordChange: Codable, Sendable {
            let currentPassword: String
            let password: String

            enum CodingKeys: String, CodingKey {
                case password
                case currentPassword = "current_password"
            }
        }

        /// The signed-in user's email and password. Each change asks for the current password.
        struct SettingsController: Controller {
            enum Action: String, ControllerAction {
                case edit, updateEmail, updatePassword, confirmEmail
            }

            static let plugs: [ActionPlug<Action>] = [.plug(requireAuth())]

            static func action(_ action: Action) -> Plug {
                switch action {
                case .edit: edit
                case .updateEmail: updateEmail
                case .updatePassword: updatePassword
                case .confirmEmail: confirmEmail
                }
            }

            static func edit(_ conn: Connection) async throws -> Connection {
                try conn.render(SettingsView(user: currentUser(conn)), title: "Settings")
            }

            /// Emails a link to the new address. The email changes when the user opens it.
            static func updateEmail(_ conn: Connection) async throws -> Connection {
                let user = try currentUser(conn)
                do {
                    let form = try conn.permit(EmailChange.self)
                    let (email, token) = try await AccountsContext(repo: conn.repo())
                        .requestEmailChange(for: user, to: form.email, password: form.currentPassword)
                    do {
                        let link = try Roost.url("/auth/settings/confirm-email?token=")
                        try await UserNotifier(mailer: conn.mailer).deliverUpdateEmailInstructions(to: email, url: link + token)
                    } catch {
                        logger.error("Email change link not sent", metadata: ["error": "\(error)"])
                        return conn.putFlash(.error, "The link couldn't be sent. Try again later").redirect(to: "/auth/settings")
                    }
                    return conn.putFlash(.info, "A link to confirm your new email is on its way to \(email)").redirect(to: "/auth/settings")
                } catch let errors as ValidationErrors {
                    let view = SettingsView(user: user, newEmail: conn.bodyParams["email"] ?? "", emailError: message(errors))
                    return try conn.render(view, title: "Settings", status: .unprocessableContent)
                }
            }

            /// The link sent to the new address, opened while signed in.
            static func confirmEmail(_ conn: Connection) async throws -> Connection {
                let user = try currentUser(conn)
                guard try await AccountsContext(repo: conn.repo()).changeEmail(of: user, token: conn.queryParams["token"] ?? "") else {
                    return conn.putFlash(.error, "The email change link is invalid or has expired").redirect(to: "/auth/settings")
                }
                return conn.putFlash(.info, "Email changed").redirect(to: "/auth/settings")
            }

            /// Ends every session, then signs this request in again with a new token.
            static func updatePassword(_ conn: Connection) async throws -> Connection {
                let user = try currentUser(conn)
                do {
                    let form = try conn.permit(PasswordChange.self)
                    let token = try await AccountsContext(repo: conn.repo())
                        .changePassword(of: user, current: form.currentPassword, to: form.password)
                    return conn.loginUser(user, token: token).putFlash(.info, "Password changed").redirect(to: "/auth/settings")
                } catch let errors as ValidationErrors {
                    let view = SettingsView(user: user, passwordError: message(errors))
                    return try conn.render(view, title: "Settings", status: .unprocessableContent)
                }
            }

            /// `requireAuth()` ran first, after `fetchCurrentUser()` set the user.
            private static func currentUser(_ conn: Connection) throws -> User {
                guard let user = conn.currentUser(User.self) else {
                    throw NexusHTTPError(.unauthorized, message: "Authentication required")
                }
                return user
            }

            private static func message(_ errors: ValidationErrors) -> String {
                errors.fieldErrors.sorted { $0.key < $1.key }.flatMap { $0.value }.joined(separator: ". ")
            }
        }
        """#
    }

    static func settingsView() -> String {
        """
        import Roost

        @ESWTemplate("settings.esw")
        struct SettingsView {
            var user: User
            var newEmail: String = ""
            var emailError: String? = nil
            var passwordError: String? = nil
        }
        """
    }

    static func settingsTemplate() -> String {
        """
        <main class="container">
            <article>
                <h1>Settings</h1>
                <p>Signed in as <%= user.email %>.</p>
                <% if user.confirmedAt == nil { %>
                <p>Your email isn't confirmed yet. <a href="/auth/confirm/new">Send the link again</a></p>
                <% } %>
            </article>
            <article>
                <h2>Change email</h2>
                <% if let emailError { %>
                <p role="alert" class="error"><%= emailError %></p>
                <% } %>
                <.form action="/auth/settings/email" method="put">
                    <label>
                        New email
                        <input type="email" name="email" value="<%= newEmail %>" required>
                    </label>
                    <label>
                        Current password
                        <input type="password" name="current_password" required>
                    </label>
                    <button type="submit">Change email</button>
                </.form>
            </article>
            <article>
                <h2>Change password</h2>
                <% if let passwordError { %>
                <p role="alert" class="error"><%= passwordError %></p>
                <% } %>
                <.form action="/auth/settings/password" method="put">
                    <label>
                        Current password
                        <input type="password" name="current_password" required>
                    </label>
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
                <p><a href="/auth/confirm/new">Didn't receive the confirmation email?</a></p>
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
