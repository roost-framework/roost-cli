import Testing
import Roost
import RoostTest
@testable import TodoWorkshop

@Test("HTTP routes and contexts share a transaction that rolls back")
func transactionIsolation() async throws {
    let config = Database.postgres()
    let client = try SpectroClient(hostname: config.hostname, port: config.port,
        username: config.username, password: config.password, database: config.database)
    let repo = client.repository()
    let email = "rollback-\(UUID())@example.test"
    do {
        try await withTestRollback(repository: repo) { transaction in
            var fixture = User()
            fixture.email = email
            fixture.hashedPassword = "unused by this test"
            let user = try await transaction.insert(fixture)
            let rawToken = Auth.generateToken()
            var token = UserToken()
            token.userId = user.id
            token.token = Auth.sha256Hex(rawToken)
            token.context = "session"
            _ = try await transaction.insert(token)
            let app = try await TestApp(TodoWorkshop.self, repository: transaction)
            let form = try await app.get("/todos/new", session: [
                "_roost_auth_token": rawToken,
                // Authorization must use the loaded user's identity, not this stale hint.
                "_roost_user_id": UUID().uuidString,
                "_csrf_token": "test-csrf",
            ])
            #expect(form.status == .ok)
            let cookie = try #require(form.cookies[defaultSessionCookie])
            let saved = try await app.post("/todos", form: ["title": "In transaction", "_csrf_token": "test-csrf"],
                headers: ["Cookie": "\(defaultSessionCookie)=\(cookie)"])
            #expect(saved.status == .seeOther)
            let rows = try await TodosContext(repo: transaction, userID: user.id).list()
            #expect(rows.count == 1)
            #expect(rows.first?.title == "In transaction")
        }
        #expect(try await repo.query(User.self).where { $0.email == email }.first() == nil)
    } catch {
        await client.shutdown()
        throw error
    }
    await client.shutdown()
}

@Test("A failing session-token insert rolls registration back and keeps its database error")
func registrationTokenConflict() async throws {
    try await withTestDatabase { repo in
        // Only this test's connection sees the additional token constraint.
        try await repo.executeRawSQL("CREATE TEMP TABLE user_tokens (LIKE public.user_tokens INCLUDING ALL) ON COMMIT DROP")
        try await repo.executeRawSQL("CREATE UNIQUE INDEX ON user_tokens (context)")
        let accounts = AccountsContext(repo: repo)
        _ = try await accounts.register(email: "first-\(UUID())@example.test", password: "example-password")
        let secondEmail = "second-\(UUID())@example.test".lowercased()
        do {
            _ = try await accounts.register(email: secondEmail, password: "example-password")
            Issue.record("The second session token should violate the token constraint")
        } catch {
            #expect(isUniqueConstraintViolation(error))
        }
        #expect(try await accounts.user(email: secondEmail) == nil)
    }
}

@Test("The same rule rejects blank bodies on insert and update without changing the saved record")
func contextValidation() async throws {
    try await withTestDatabase { repo in
        let notes = NotesContext(repo: repo)
        let blank = Changes<Note>().setting(\.body, to: "   ")
        let creation = try await #require(throws: ValidationErrors.self) { try await notes.create(blank) }
        #expect(creation["body"] == ["can't be blank"])
        let note = try await notes.create(Changes<Note>().setting(\.body, to: "Stored"))
        let update = try await #require(throws: ValidationErrors.self) { try await notes.update(note.id, with: blank) }
        #expect(update == creation)
        #expect(try await notes.get(note.id).body == "Stored")
    }
}
