import AgentBarCore
import AgentBarIngest
import Darwin
import Foundation
import Testing

@testable import CodexAdapter

/// The helper's half of the integration: bytes in on stdin, one POST out.
///
/// The suite runs the relay against a **live endpoint** rather than a stub. The
/// helper is the one piece of AgentBar that runs inside somebody else's process
/// tree with a millisecond budget, and a test that mocked the socket would prove
/// nothing about the part that can actually fail.
/// `.timeLimit`: `drainsStandardInput` joins a writer thread through a
/// semaphore with no deadline of its own, on the strength of
/// `ProcessTransportTests.survivesWritingToADeadChild` proving a closed pipe's
/// blocked `write` takes `EPIPE` rather than hanging. If that ever stops
/// holding, the failure this suite should produce is a diagnosable timeout, not
/// a wedged CI job.
@Suite("Codex helper relay", .timeLimit(.minutes(1)))
struct RelayTests {

    /// An endpoint with a real store behind it and the Codex decoder registered.
    struct LiveEndpoint {
        let directory: URL
        let paths: IngestPaths
        let store: SessionStore
        let service: IngestService
        let bound: BoundEndpoint

        static func start(withSocket: Bool = true) async throws -> LiveEndpoint {
            // Short on purpose. A Unix socket path is capped at 103 bytes and
            // the per-user temporary directory already spends about fifty of
            // them, so a full UUID here would leave the endpoint unable to bind
            // the socket this suite exists to exercise.
            let unique = UUID().uuidString.prefix(8).lowercased()
            let directory = URL(filePath: NSTemporaryDirectory())
                .appending(path: "agentbar-\(unique)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let paths = IngestPaths(directory: directory)
            let store = SessionStore()
            let service = IngestService(
                paths: paths,
                store: store,
                configuration: IngestConfiguration(
                    preferredPort: UInt16.random(in: 40000...44000),
                    portAttempts: 32,
                    socketPath: withSocket ? paths.socketURL : nil),
                decoders: [CodexEventDecoder.route: CodexEventDecoder()])
            let bound = try await service.start()
            return LiveEndpoint(
                directory: directory, paths: paths, store: store, service: service, bound: bound)
        }

        func relay(timeouts: RelayTimeouts = RelayTimeouts()) -> CodexHelperRelay {
            CodexHelperRelay(discoveryURL: paths.discoveryURL, timeouts: timeouts)
        }

        func tearDown() async {
            await service.stop()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func withEndpoint(
        withSocket: Bool = true, _ body: (LiveEndpoint) async throws -> Void
    ) async throws {
        let endpoint = try await LiveEndpoint.start(withSocket: withSocket)
        do {
            try await body(endpoint)
        } catch {
            await endpoint.tearDown()
            throw error
        }
        await endpoint.tearDown()
    }

    // MARK: - Delivery

    @Test("A payload relayed over the Unix socket reaches the store")
    func deliversOverUnixSocket() async throws {
        try await Self.withEndpoint { endpoint in
            #expect(endpoint.bound.socketPath != nil)
            let outcome = endpoint.relay().relay(try Fixtures.data("user-prompt-submit"))
            #expect(outcome == .delivered(status: 200))

            let snapshot = await endpoint.store.snapshot()
            let session = try #require(snapshot.sessions.first)
            #expect(session.provider == .codex)
            #expect(session.state == .working)
            #expect(session.project.name == "probe")
        }
    }

    @Test("An endpoint with no Unix socket is still reached on the port")
    func fallsBackToTheLoopbackPort() async throws {
        try await Self.withEndpoint(withSocket: false) { endpoint in
            #expect(endpoint.bound.socketPath == nil)
            let outcome = endpoint.relay().relay(try Fixtures.data("session-start"))
            #expect(outcome == .delivered(status: 200))
            #expect(await endpoint.store.snapshot().sessions.count == 1)
        }
    }

    @Test("A whole session relayed one payload at a time drives the store")
    func replaysASession() async throws {
        try await Self.withEndpoint { endpoint in
            let relay = endpoint.relay()
            for payload in try Fixtures.session("session-with-tools").dropLast() {
                #expect(relay.relay(payload) == .delivered(status: 200))
            }
            let beforeEnd = await endpoint.store.snapshot()
            #expect(beforeEnd.sessions.count == 1)
            #expect(beforeEnd.sessions.first?.state == .idle)

            // `SessionEnd` retires it, which is the path Codex only ever takes
            // on the main thread — it does not fire for subagents.
            let end = try #require(try Fixtures.session("session-with-tools").last)
            #expect(relay.relay(end) == .delivered(status: 200))
            #expect(await endpoint.store.snapshot().sessions.isEmpty)
        }
    }

    @Test("An answered Codex question returns to work before the turn ends")
    func replaysQuestionAndAnswer() async throws {
        try await Self.withEndpoint { endpoint in
            let relay = endpoint.relay()
            let payloads = try Fixtures.session("session-with-question")
            let expected: [SessionState] = [
                .idle, .working, .working, .working,
                .waitingInput(question: "Which build should I run?"), .working, .idle,
            ]
            try #require(payloads.count == expected.count)
            for (payload, state) in zip(payloads, expected) {
                #expect(relay.relay(payload) == .delivered(status: 200))
                let snapshot = await endpoint.store.snapshot()
                #expect(snapshot.sessions.map(\.state) == [state])
            }
            #expect(relay.relay(try Fixtures.data("session-end")) == .delivered(status: 200))
            #expect(await endpoint.store.snapshot().sessions.isEmpty)
        }
    }

    @Test("A new prompt after a declined permission leaves no old tool in the row")
    func replaysPermissionWaits() async throws {
        try await Self.withEndpoint { endpoint in
            let relay = endpoint.relay()
            let payloads = try Fixtures.session("session-with-permissions")
            let states: [SessionStateKind?] = [
                .idle, .working, .working, .waiting, .working, .working, .waiting,
                .working, .working, .working, .idle, nil,
            ]
            try #require(payloads.count == states.count)
            for (index, payload) in payloads.enumerated() {
                #expect(relay.relay(payload) == .delivered(status: 200))
                let snapshot = await endpoint.store.snapshot()
                let state = states[index]
                #expect(snapshot.sessions.count == (state == nil ? 0 : 1))
                #expect(snapshot.mostUrgentState == state)
                #expect(snapshot.isAnyAgentWorking == (state == .working))
                if state == .waiting {
                    guard case .waitingPermission = snapshot.sessions.first?.state else {
                        Issue.record("Expected a permission wait")
                        return
                    }
                }
                let toolOpen = [2, 5, 8].contains(index)
                #expect((snapshot.sessions.first?.currentTool != nil) == toolOpen)
            }
        }
    }

    @Test("A subagent's events are counted against the session that spawned it")
    func countsSubagents() async throws {
        try await Self.withEndpoint { endpoint in
            let relay = endpoint.relay()
            let payloads = try Fixtures.session("session-with-subagent")
            // The parent's second call stays open around the child's call.
            // Check the count before Stop can clear it and hide a missed SubagentStop.
            let expected: [(children: Int, tool: String?)] = [
                (0, nil), (0, nil), (0, "example_start"), (0, nil),
                (1, nil), (1, "example_wait"), (1, "example_check"), (1, "example_wait"),
                (0, "example_wait"), (0, nil), (0, nil),
            ]
            try #require(payloads.count == expected.count)
            for (index, step) in expected.enumerated() {
                #expect(relay.relay(payloads[index]) == .delivered(status: 200))
                let snapshot = await endpoint.store.snapshot()
                try #require(snapshot.sessions.count == 1)
                let session = try #require(snapshot.sessions.first)
                let idle = index == 0 || index == expected.count - 1
                #expect(session.state == (idle ? .idle : .working))
                #expect(session.activeSubagentCount == step.children)
                #expect(session.currentTool?.name == step.tool)
                #expect(snapshot.finished.isEmpty)
            }
        }
    }

    // MARK: - The request itself

    @Test("The request is the one the endpoint expects, byte for byte")
    func buildsTheRequest() throws {
        let token = try #require(IngestToken("0123456789abcdef0123456789abcdef"))
        let request = CodexHelperRelay.request(
            payload: Data(#"{"a":1}"#.utf8), token: token, host: "127.0.0.1", port: 47821)
        let text = try #require(String(data: request, encoding: .utf8))
        #expect(text.hasPrefix("POST /v1/hooks/codex HTTP/1.1\r\n"))
        #expect(text.contains("Host: 127.0.0.1:47821\r\n"))
        #expect(text.contains("Authorization: Bearer \(token.value)\r\n"))
        #expect(text.contains("Content-Type: application/json\r\n"))
        #expect(text.contains("Content-Length: 7\r\n"))
        // No second request follows: the process is about to end.
        #expect(text.contains("Connection: close\r\n"))
        #expect(text.hasSuffix("\r\n\r\n{\"a\":1}"))
    }

    @Test("The Unix socket is tried first and the port is the fallback")
    func prefersTheUnixSocket() {
        let withSocket = EndpointDescriptor(
            port: 47821, socketPath: "/tmp/ingest.sock", tokenPath: "/tmp/token",
            processIdentifier: 1, startedAt: Date())
        #expect(
            CodexHelperRelay.destinations(for: withSocket) == [
                .unixSocket(path: "/tmp/ingest.sock"),
                .loopback(host: "127.0.0.1", port: 47821),
            ])

        let withoutSocket = EndpointDescriptor(
            port: 47821, socketPath: nil, tokenPath: "/tmp/token", processIdentifier: 1,
            startedAt: Date())
        #expect(
            CodexHelperRelay.destinations(for: withoutSocket) == [
                .loopback(host: "127.0.0.1", port: 47821)
            ])
    }

    @Test("A status line is read for the diagnostic, and anything else is not guessed at")
    func readsTheStatus() {
        #expect(CodexHelperRelay.status(of: Data("HTTP/1.1 200 OK\r\n\r\n".utf8)) == 200)
        #expect(CodexHelperRelay.status(of: Data("HTTP/1.1 401 Unauthorized\r\n".utf8)) == 401)
        #expect(CodexHelperRelay.status(of: Data()) == nil)
        #expect(CodexHelperRelay.status(of: Data("nonsense".utf8)) == nil)
    }

    // MARK: - Standard input

    /// > **This test killed the whole suite on CI, with signal 13.** Three
    /// > separate things had to be true and all three were. The writer was a
    /// > `Task.detached`, so it shared the cooperative pool with the
    /// > `.serialized` standard-input suite, whose every test blocks a pool
    /// > thread inside `poll` — on a loaded runner the writer simply did not get
    /// > scheduled between two chunks. The drain therefore hit the **production**
    /// > 400 ms ceiling, returned a fragment, and `close(readEnd)` ran while the
    /// > writer was still blocked in `write`. And a pipe with no reader raises
    /// > SIGPIPE, which is not something an `#expect` can answer: 796 passing
    /// > tests died with the process. Each of the three is closed below.
    @Test("Standard input is drained to the end even past the size that will be relayed")
    func drainsStandardInput() throws {
        var descriptors: [Int32] = [0, 0]
        // `#expect` records and continues; a failed `pipe` would leave the
        // descriptors at `[0, 0]` and the lines below would then mark the
        // process's own stdin unsignalled, write half a megabyte into it and
        // close it. Stop here instead.
        try #require(pipe(&descriptors) == 0)
        let (readEnd, writeEnd) = (descriptors[0], descriptors[1])
        // A write into a pipe whose reader has gone must be an error the loop
        // below can see, never a signal that kills the test process. Per
        // descriptor rather than a process-wide `signal(SIGPIPE, SIG_IGN)`,
        // which would change how every other suite behaves.
        try #require(fcntl(writeEnd, F_SETNOSIGPIPE, 1) == 0)

        // Far more than a pipe buffer holds, so the writer blocks and can only
        // finish if the reader keeps reading. A helper that stopped at its own
        // limit would leave this write incomplete — and hand Codex an EPIPE.
        let payload = [UInt8](repeating: 0x61, count: 512 * 1024)
        // A **thread**, not a `Task`, for the reason `StandardInputTests`
        // already gives: the real writer is a separate process that this one's
        // cooperative pool cannot starve, so a harness that can be starved is
        // not faithful about which side is slow.
        let counted = WriteOutcome()
        let thread = Thread {
            var written = 0
            payload.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                while written < buffer.count {
                    let count = Darwin.write(writeEnd, base + written, buffer.count - written)
                    if count > 0 {
                        written += count
                    } else if errno != EINTR {
                        break
                    }
                }
            }
            close(writeEnd)
            counted.finish(written: written)
        }
        thread.start()

        // A ceiling far above the production one, deliberately. The claim here
        // is that the drain does not stop at the **relay's** limit — that it
        // keeps reading past the 1024 bytes it will actually send. Whether the
        // production bounds are generous enough for a real payload is a
        // different claim, and `StandardInputTests` makes it against the
        // production numbers where it belongs. Measuring both here made this
        // test's verdict depend on how busy the machine was.
        let drained = StandardInput.drain(limit: 1024, ceiling: .seconds(30), from: readEnd)
        // Closed **before** the join, and that order is the whole point of the
        // `F_SETNOSIGPIPE` above. If the drain ever did give up early the writer
        // would still be blocked in `write`, and joining first would wait for a
        // thread that is waiting for this close. Closing first hands it EPIPE,
        // the loop ends, and the test reports a short write instead of hanging.
        close(readEnd)
        let written = counted.waitForCount()

        #expect(written == payload.count)
        #expect(drained.total == payload.count)
        #expect(drained.data.count == 1024)
    }

}
