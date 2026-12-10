import Testing
@testable import RoostCLI

private let tagged: Paint = { tone, text in "<\(tone):\(text)>" }
private let unpainted: Paint = { _, text in text }

@Suite("Server log")
struct ServerLogTests {
    private let request =
        "2026-12-10T16:02:11+0100 info roost.request : action=index status=200 [Roost] GET /posts → PostController.index → 200 in 1.2ms"

    @Test func coloursTheLevelAndTheStatus() {
        #expect(ServerLog.format(request, paint: tagged)
            == "<muted:2026-12-10T16:02:11+0100> <info:info> <muted:roost.request : action=index status=200 [Roost] >"
            + "GET /posts → PostController.index → <success:200> in 1.2ms")
    }

    @Test(arguments: [("302", "info"), ("404", "warning"), ("422", "warning"), ("500", "danger")])
    func coloursEachStatusClass(status: String, tone: String) {
        let line = "2026-12-10T16:02:11+0100 info roost.request : [Roost] GET / → \(status) in 3.0ms"
        #expect(ServerLog.format(line, paint: tagged).hasSuffix("GET / → <\(tone):\(status)> in 3.0ms"))
    }

    @Test func dimsDebugLinesAndColoursErrors() {
        #expect(ServerLog.format("2026-12-10T16:02:11+0100 debug Hummingbird : [HummingbirdCore] accepted", paint: tagged)
            == "<muted:2026-12-10T16:02:11+0100> <muted:debug> <muted:Hummingbird : [HummingbirdCore] ><muted:accepted>")
        #expect(ServerLog.format("2026-12-10T16:02:11+0100 error roost.jobs : [Roost] job failed [3] times", paint: tagged)
            == "<muted:2026-12-10T16:02:11+0100> <danger:error> <muted:roost.jobs : [Roost] >job failed [3] times")
    }

    @Test(arguments: [
        "Roost running on http://127.0.0.1:8080",
        "",
        "2026 is a year",
        "Fatal error: Unexpectedly found nil",
    ])
    func leavesOtherLinesUnchanged(line: String) {
        #expect(ServerLog.format(line, paint: tagged) == line)
    }

    @Test func changesNothingWithoutColours() {
        #expect(ServerLog.format(request, paint: unpainted) == request)
        let plain = "2026-12-10T16:02:11+0100 warning app : no source here"
        #expect(ServerLog.format(plain, paint: unpainted) == plain)
        #expect(ServerLog.format(plain, paint: tagged) == "<muted:2026-12-10T16:02:11+0100> <warning:warning> app : no source here")
    }
}
