import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AnthropicRequestContext {
    let feature: String
    let phase: String
    let weekNumber: Int?
    let metrics: [String: Int]

    var label: String {
        if let weekNumber {
            return "\(feature)-\(phase)-week\(weekNumber)"
        }
        return "\(feature)-\(phase)"
    }
}

/// Records whether ONE request ever stalled waiting for a usable network path.
///
/// `waitsForConnectivity = true` deliberately suppresses the immediate
/// "not connected to the internet" failure and lets a task sit waiting for the radio
/// instead. That wait is not free: it is drawn from the same clocks as real server latency,
/// and when a clock expires Foundation reports `URLError.timedOut` — the SAME code it reports
/// when Anthropic genuinely took too long. Without this delegate the two are indistinguishable,
/// which is exactly how a few seconds of dead zone reached the owner as "the AI request timed
/// out before Anthropic returned a complete structured response".
///
/// `taskIsWaitingForConnectivity` is the only signal Apple gives that separates them, and the
/// session was built with no delegate at all, so nothing was listening.
///
/// One instance per request, handed to `data(for:delegate:)`, so there is no task bookkeeping
/// and no shared mutable state between concurrent candidates. The lock is there because the
/// callback arrives on the session's delegate queue while the value is read on the calling
/// task after the await resumes.
nonisolated final class ConnectivityWaitRecorder: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var waited = false
    private var putBytesOnTheWire = false

    /// True only when this attempt stalled on connectivity AND never sent a byte of the request
    /// body — the one state in which Anthropic provably never saw the request, so a retry costs
    /// nothing.
    ///
    /// The first version of this asked only "did the task ever wait for connectivity", which is
    /// a different and much broader question, and it was wrong in the exact way that costs
    /// money. A flaky signal blips at the start (waited = true), recovers, the request uploads,
    /// Anthropic generates and bills it, and then a genuinely slow Opus response blows the 300s
    /// ceiling. The stale `waited` flag would call that billed request free to retry and pay for
    /// the same program twice — on precisely the poor-signal days this rule exists to help.
    ///
    /// Body bytes are the evidence, because they are the last thing that happens before
    /// Anthropic can act on the request. Their ABSENCE is what licenses the retry; if the upload
    /// started at all the claim is void, whatever happened afterwards.
    var isFreeToRetry: Bool {
        lock.lock()
        defer { lock.unlock() }
        return waited && !putBytesOnTheWire
    }

    /// Kept separate from the retry decision: a stall is worth RECORDING even when it is not
    /// free to retry, because it is the fact that tells a slow model apart from a dead radio.
    var didWaitForConnectivity: Bool {
        lock.lock()
        defer { lock.unlock() }
        return waited
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        lock.lock()
        waited = true
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesSent > 0 else { return }
        lock.lock()
        putBytesOnTheWire = true
        lock.unlock()
    }
}

final class AnthropicClient {
    static let shared = AnthropicClient()
    private let maxAttempts = 3

    /// Upper bound on concurrent requests this client will keep on the wire at once.
    /// Callers that fan out (the generator's parallel candidates) must stay at or below it —
    /// see `ClaudeService.parallelCandidates`, which clamps itself to this value. Anything
    /// above it gets queued by URLSession while its `timeoutIntervalForResource` clock is
    /// already running, which surfaces as a transport timeout that looks like an Anthropic
    /// fault. Keeping the constant here (rather than a bare literal in the session builder)
    /// is what stops the two from drifting apart silently.
    static let maxConcurrentRequests = 4
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // Raised from 240/360 after a full-program generation timed out on the owner's phone
        // and surfaced as "the AI request timed out ... No recovery-engine week was applied".
        //
        // A timeout used to be the ONE transport failure this client never retried, on the
        // reasoning that the request may already have completed and been billed. That reasoning
        // holds only for a request that actually reached the wire. `waitsForConnectivity` below
        // means a task can instead sit waiting for a radio that never returns, burn a clock, and
        // fail with the SAME `.timedOut` code without Anthropic ever seeing it — nothing
        // generated, nothing billed, and nothing retried either. `ConnectivityWaitRecorder` now
        // separates the two, so `shouldRetry(error:isFreeToRetry:appLeftForeground:)` retries only the case proven
        // never to have reached Anthropic — a stall AND zero body bytes sent — and still refuses
        // everything that could have been served and billed.
        //
        // With no retry available, the ceiling itself has to be honest about how long the week 1
        // call actually takes. It emits one 7-day week like any other generation, but it is the
        // only one that runs on Opus rather than the lite model, so it is the slowest of them.
        // The ratio between the two is
        // preserved so a queued request still cannot burn its resource budget before reaching
        // the wire, which is the trap documented on `maxConcurrentRequests` below.
        //
        // Now that the response STREAMS, these two mean what their names say for the first time.
        // `timeoutIntervalForRequest` is an inactivity timer, and with tokens arriving
        // continuously it finally distinguishes a dead connection from a slow answer — which is
        // the fact the client never had. `timeoutIntervalForResource` is a hard wall-clock cap
        // that fires regardless of progress, so it was the only thing that could ever end a
        // stalled non-streaming call, and raising it was the only lever available. It is raised
        // once more here, but for the opposite reason: a long generation is no longer evidence of
        // a problem, because a genuinely stuck stream is now caught by the inactivity timer at
        // 300s instead.
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 900
        configuration.waitsForConnectivity = true
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        // The week generators fire `parallelCandidates` requests concurrently inside a task
        // group. A pool of 1 silently SERIALIZED them: candidate 2 sat queued until candidate 1
        // finished, so "parallel candidates" cost double the wall clock while the diagnostics
        // still reported a parallel fan-out. Worse, `timeoutIntervalForResource` starts when the
        // task is resumed, not when it reaches the wire — a queued candidate burned its resource
        // budget waiting and could fail with a transport timeout that had nothing to do with
        // Anthropic. Keep the ceiling small (this is a single-user app) but above the fan-out.
        configuration.httpMaximumConnectionsPerHost = Self.maxConcurrentRequests
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        return URLSession(configuration: configuration)
    }()
    private init() {}

    private var resolvedAPIKey: String {
        #if !canImport(UIKit)
        // Headless macOS integration tests cannot read the iPhone Keychain. This
        // runtime-only credential path is compiled out of the app target and keeps
        // CI secrets out of tracked files, build settings, and request diagnostics.
        if let raw = ProcessInfo.processInfo.environment["TRANSFORM_HEADLESS_ANTHROPIC_API_KEY"] {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                return key
            }
        }
        #endif
        return Config.anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Public API

    /// Text-mode request. Returns concatenated `text` content blocks.
    func sendRequest(
        body: [String: Any],
        timeout: TimeInterval = 120,
        context: AnthropicRequestContext? = nil
    ) async throws -> String {
        let data = try await performRequest(body: body, timeout: timeout, requestKind: "text", context: context)

        let apiResponse = try JSONDecoder().decode(AnthropicResponse.self, from: data)

        if apiResponse.stopReason == "max_tokens" {
            throw ClaudeError.parseError("Response truncated: model hit max_tokens before finishing. The output JSON is incomplete.")
        }

        let text = apiResponse.content
            .compactMap { $0.type == .text ? $0.text : nil }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else {
            throw ClaudeError.emptyResponse
        }
        return text
    }

    /// Tool-use / structured-output request. Returns the `input` JSON of the first `tool_use` block
    /// serialized as a JSON string, ready for `JSONDecoder`.
    ///
    /// Callers should pass a body that includes `tools` and `tool_choice` of type `"tool"` so the
    /// model is forced into a structured response.
    func sendStructuredRequest(
        body: [String: Any],
        toolName: String,
        timeout: TimeInterval = 120,
        context: AnthropicRequestContext? = nil,
        attemptLimit: Int? = nil
    ) async throws -> String {
        let data = try await performRequest(
            body: body,
            timeout: timeout,
            requestKind: "structured",
            context: context,
            attemptLimit: attemptLimit
        )

        let rootObject: Any
        do {
            rootObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            let short = String(String(describing: error).prefix(180))
            throw ClaudeError.parseError("Envelope parse failure: \(short)")
        }

        guard let root = rootObject as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            throw ClaudeError.parseError("Envelope parse failure: missing content array")
        }

        let stopReason = root["stop_reason"] as? String ?? "unknown"
        if stopReason == "max_tokens" {
            throw ClaudeError.parseError("Tool protocol failure: model hit max_tokens before completing structured output — response is truncated")
        }

        // Find the tool_use block matching the requested tool.
        let toolBlock = content.first { block in
            (block["type"] as? String) == "tool_use" &&
            (block["name"] as? String) == toolName
        }

        // Fall back to any tool_use block if the name doesn't match (still safer than text parsing).
        let resolvedBlock = toolBlock ?? content.first { ($0["type"] as? String) == "tool_use" }

        guard let resolvedBlock,
              let input = resolvedBlock["input"] as? [String: Any] else {
            // If the model refused tool_use and returned text, bubble that up as a parse error
            // so the generator can fall back to procedural output rather than silently retrying.
            if let firstText = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String,
               !firstText.isEmpty {
                throw ClaudeError.parseError("Tool protocol failure: model returned text instead of tool_use: \(String(firstText.prefix(200)))")
            }
            throw ClaudeError.parseError("Tool protocol failure: no tool_use input found in response")
        }

        let inputData = try JSONSerialization.data(withJSONObject: input, options: [])
        guard let jsonString = String(data: inputData, encoding: .utf8) else {
            throw ClaudeError.parseError("Tool protocol failure: could not serialize tool_use input")
        }
        return jsonString
    }

    // MARK: - Shared HTTP

    private func performRequest(
        body: [String: Any],
        timeout: TimeInterval,
        requestKind: String,
        context: AnthropicRequestContext?,
        attemptLimit: Int? = nil
    ) async throws -> Data {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
            throw ClaudeError.apiError("Invalid API URL")
        }

        let apiKey = resolvedAPIKey
        guard !apiKey.isEmpty else {
            throw ClaudeError.apiError(Config.anthropicKeyStatus.requestFailureMessage)
        }

        // STREAMED, deliberately. A non-streaming call delivers nothing until it delivers
        // everything, which left `timeoutIntervalForRequest` — an INACTIVITY timer — unable to
        // fire, so the only backstop was the hard resource ceiling. Week 1 hit it twice.
        // Anthropic's guidance is to stream any request with long input, long output, or a high
        // `max_tokens`; this one is all three. See `AnthropicStreamAssembler`.
        var streamedBody = body
        streamedBody["stream"] = true
        let encodedBody = try JSONSerialization.data(withJSONObject: streamedBody)
        let requestID = String(UUID().uuidString.prefix(8))
        let startedAt = Date()
        let lifecycleAtRequestStart = AppLifecycleMonitor.shared.snapshot()
        let profile = requestProfile(
            requestID: requestID,
            body: streamedBody,
            encodedBody: encodedBody,
            timeout: timeout,
            requestKind: requestKind,
            context: context
        )
        var startDetails = profile
        startDetails["lifecycle_start"] = lifecycleAtRequestStart.phase.rawValue

        logRequest(
            requestID: requestID,
            event: "start",
            details: startDetails
        )

        let allowedAttempts = max(1, min(maxAttempts, attemptLimit ?? maxAttempts))
        for attempt in 1...allowedAttempts {
            try Task.checkCancellation()
            // Declared outside the `do` on purpose: the retry decision is made in the `catch`,
            // and whether this attempt stalled on connectivity is the fact that decision turns on.
            let waitRecorder = ConnectivityWaitRecorder()
            // Per attempt, not per request: taken once before the loop, every attempt after the
            // first phone lock reported `lifecycle_changed=true`, so the Network Log could not
            // say which attempt the lock actually hit, and the retry rule below could not tell
            // a drop caused by leaving the app from one that happened on screen.
            let lifecycleAtStart = AppLifecycleMonitor.shared.snapshot()
            // Per attempt, and outside the `do`, so the failure line can say what the stream
            // delivered before it ended: pings only, or content that stopped (INC-11).
            let attemptStartedAt = Date()
            var stallWatch = StreamStallWatch(startedAt: attemptStartedAt)
            var attemptServerRequestID: String?
            do {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                request.setValue("prompt-caching-2024-07-31", forHTTPHeaderField: "anthropic-beta")
                request.httpBody = encodedBody
                request.timeoutInterval = timeout

                let (byteStream, response) = try await session.bytes(for: request, delegate: waitRecorder)

                guard let httpResponse = response as? HTTPURLResponse else {
                    throw ClaudeError.apiError("Invalid response")
                }
                attemptServerRequestID = serverRequestID(from: httpResponse)
                // The stall clock starts when Anthropic answers, not when the attempt began: with
                // `waitsForConnectivity` a request can wait for signal first, and that wait must
                // not count against a healthy answer that is then billed (review finding).
                stallWatch = StreamStallWatch(startedAt: Date())
                // When the response headers arrived. Without it a hang cannot be placed before
                // or after Anthropic answered (INC-11 logged only `start` for 640 s).
                logRequest(
                    requestID: requestID,
                    event: "headers",
                    details: [
                        "attempt": "\(attempt)",
                        "status": "\(httpResponse.statusCode)",
                        "headers_ms": "\(Int(Date().timeIntervalSince(attemptStartedAt) * 1000))",
                        "server_request_id": attemptServerRequestID ?? "n/a"
                    ]
                )

                // Reassembled into exactly the envelope a non-streaming call would have produced,
                // so `sendRequest` and `sendStructuredRequest` are untouched by this change. A
                // non-200 body is not SSE, so it is collected verbatim for the error decoders.
                let data: Data
                if httpResponse.statusCode == 200 {
                    var assembler = AnthropicStreamAssembler()
                    do {
                        for try await line in byteStream.lines {
                            try Task.checkCancellation()
                            let eventType = try assembler.consume(line: line)
                            let now = Date()
                            stallWatch.observe(eventType: eventType, at: now)
                            if let stall = stallWatch.stall(at: now) {
                                throw AnthropicStreamStall(
                                    stall: stall,
                                    elapsedSeconds: Int(now.timeIntervalSince(stallWatch.startedAt))
                                )
                            }
                        }
                        data = try assembler.finish()
                    } catch let streamError as AnthropicStreamAssembler.StreamError {
                        switch streamError {
                        case let .apiError(type, message):
                            throw ClaudeError.apiError("(\(type)) \(message)")
                        case .malformed:
                            throw ClaudeError.parseError(streamError.description)
                        }
                    }
                } else {
                    var collected = Data()
                    for try await byte in byteStream {
                        collected.append(byte)
                    }
                    data = collected
                }

                if httpResponse.statusCode == 200 {
                    let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                    let lifecycleAtEnd = AppLifecycleMonitor.shared.snapshot()
                    logRequest(
                        requestID: requestID,
                        event: "success",
                        details: [
                            "attempt": "\(attempt)",
                            "status": "\(httpResponse.statusCode)",
                            "response_bytes": "\(data.count)",
                            "duration_ms": "\(durationMs)",
                            // Whether the app left the screen while this ran. Only failures said so,
                            // so a success with the phone locked (the 2026-12-23 device test of
                            // background generation) could not be told from one on screen.
                            "lifecycle_end": lifecycleAtEnd.phase.rawValue,
                            "lifecycle_transitions": "\(lifecycleAtEnd.generation - lifecycleAtStart.generation)",
                            "server_request_id": serverRequestID(from: httpResponse) ?? "n/a"
                        ].merging(cacheUsageDetails(from: data)) { current, _ in current }
                    )
                    return data
                }

                if shouldRetry(statusCode: httpResponse.statusCode), attempt < allowedAttempts {
                    let delayNanos = retryDelay(for: httpResponse, attempt: attempt)
                    logRequest(
                        requestID: requestID,
                        event: "retry_scheduled",
                        details: [
                            "attempt": "\(attempt)",
                            "status": "\(httpResponse.statusCode)",
                            "reason": "server_status",
                            "backoff_ms": "\(Int(delayNanos / 1_000_000))",
                            "server_request_id": serverRequestID(from: httpResponse) ?? "n/a"
                        ]
                    )
                    try await Task.sleep(nanoseconds: delayNanos)
                    continue
                }

                if let errorResponse = try? JSONDecoder().decode(AnthropicErrorResponse.self, from: data) {
                    let message = errorResponse.error.message.trimmingCharacters(in: .whitespacesAndNewlines)
                    logRequest(
                        requestID: requestID,
                        event: "http_failure",
                        details: [
                            "attempt": "\(attempt)",
                            "status": "\(httpResponse.statusCode)",
                            "category": failureCategory(
                                for: ClaudeError.apiError("(\(httpResponse.statusCode)) \(message)"),
                                lifecycleAtStart: lifecycleAtStart,
                                lifecycleAtEnd: AppLifecycleMonitor.shared.snapshot()
                            ),
                            "message": message.isEmpty ? "HTTP \(httpResponse.statusCode)" : message,
                            "server_request_id": serverRequestID(from: httpResponse) ?? "n/a"
                        ]
                    )
                    guard !message.isEmpty else {
                        throw ClaudeError.apiError("HTTP \(httpResponse.statusCode)")
                    }
                    throw ClaudeError.apiError("(\(httpResponse.statusCode)) \(message)")
                }
                logRequest(
                    requestID: requestID,
                    event: "http_failure",
                    details: [
                        "attempt": "\(attempt)",
                        "status": "\(httpResponse.statusCode)",
                        "category": failureCategory(
                            for: ClaudeError.apiError("HTTP \(httpResponse.statusCode)"),
                            lifecycleAtStart: lifecycleAtStart,
                            lifecycleAtEnd: AppLifecycleMonitor.shared.snapshot()
                        ),
                        "server_request_id": serverRequestID(from: httpResponse) ?? "n/a"
                    ]
                )
                throw ClaudeError.apiError("HTTP \(httpResponse.statusCode)")
            } catch {
                let lifecycleAtEnd = AppLifecycleMonitor.shared.snapshot()
                let waitedForConnectivity = waitRecorder.didWaitForConnectivity
                let category = failureCategory(
                    for: error,
                    lifecycleAtStart: lifecycleAtStart,
                    lifecycleAtEnd: lifecycleAtEnd,
                    didWaitForConnectivity: waitedForConnectivity
                )

                if Self.shouldRetry(
                    error: error,
                    isFreeToRetry: waitRecorder.isFreeToRetry,
                    // An attempt that STARTED off screen (the phone locked during the backoff
                    // sleep) counts too: its snapshot was taken already in the background, so
                    // the counter alone would not have moved (reviewer finding).
                    appLeftForeground: lifecycleAtStart.phase != .active
                        || lifecycleAtEnd.generation != lifecycleAtStart.generation
                ), attempt < allowedAttempts {
                    logRequest(
                        requestID: requestID,
                        event: "retry_scheduled",
                        details: [
                            "attempt": "\(attempt)",
                            "category": category,
                            "error": normalizedErrorDescription(error),
                            "backoff_ms": "\(Int(backoff(attempt: attempt) / 1_000_000))",
                            "lifecycle_end": lifecycleAtEnd.phase.rawValue,
                            "lifecycle_changed": "\(lifecycleAtEnd.generation != lifecycleAtStart.generation)"
                        ]
                    )
                    try await Task.sleep(nanoseconds: backoff(attempt: attempt))
                    continue
                }

                let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                logRequest(
                    requestID: requestID,
                    event: "failure",
                    details: [
                        "attempt": "\(attempt)",
                        "category": category,
                        "error": normalizedErrorDescription(error),
                        "duration_ms": "\(durationMs)",
                        // The fact that separates "Anthropic was slow" from "this phone never
                        // had a usable network path". Without it `duration_ms` alone cannot tell
                        // 300s of model latency from 50s of latency plus 250s of dead zone.
                        "waited_for_connectivity": "\(waitedForConnectivity)",
                        "lifecycle_end": lifecycleAtEnd.phase.rawValue,
                        "lifecycle_changed": "\(lifecycleAtEnd.generation != lifecycleAtStart.generation)",
                        // How many app state changes happened during this attempt. One means it
                        // ended as the app left the screen; three or more (leave, background,
                        // return) means it died while away and was found dead on return. The
                        // single `lifecycle_end` could not tell those apart (INC-11).
                        "lifecycle_transitions": "\(lifecycleAtEnd.generation - lifecycleAtStart.generation)",
                        "transition_age_ms": "\(max(0, Int(lifecycleAtEnd.lastTransitionAt.timeIntervalSince(startedAt) * 1000)))",
                        "server_request_id": attemptServerRequestID ?? "n/a",
                        "pings": "\(stallWatch.pingCount)",
                        "progress_events": "\(stallWatch.progressEventCount)",
                        "first_progress_ms": stallWatch.firstProgressAt
                            .map { "\(Int($0.timeIntervalSince(attemptStartedAt) * 1000))" } ?? "none",
                        "last_progress_ago_ms": stallWatch.lastProgressAt
                            .map { "\(Int(Date().timeIntervalSince($0) * 1000))" } ?? "none"
                    ]
                )
                throw error
            }
        }

        throw ClaudeError.apiError("Request failed after retry")
    }

    private func requestProfile(
        requestID: String,
        body: [String: Any],
        encodedBody: Data,
        timeout: TimeInterval,
        requestKind: String,
        context: AnthropicRequestContext?
    ) -> [String: String] {
        var details: [String: String] = [
            "request_id": requestID,
            "label": context?.label ?? requestKind,
            "request_kind": requestKind,
            "body_bytes": "\(encodedBody.count)",
            "timeout_s": "\(Int(timeout))"
        ]

        if let model = body["model"] as? String {
            details["model"] = model
        }
        if let maxTokens = body["max_tokens"] as? Int {
            details["max_tokens"] = "\(maxTokens)"
        }
        if let systemPrompt = body["system"] as? String {
            details["system_chars"] = "\(systemPrompt.count)"
        } else if let systemBlocks = body["system"] as? [[String: Any]] {
            // Prompt-cached requests send system as an array of text blocks.
            let totalChars = systemBlocks
                .compactMap { $0["text"] as? String }
                .reduce(0) { $0 + $1.count }
            details["system_chars"] = "\(totalChars)"
        }
        if let messages = body["messages"] as? [[String: Any]], let first = messages.first {
            // Both shapes, for the same reason `system` above handles both: caching a prompt turns
            // its content from a bare string into an array of text blocks, and reading only the
            // string shape would have made `user_chars` disappear from the log the moment the user
            // prompt was cached — losing the number that says how big the request actually is,
            // silently, in the diagnostics used to investigate that exact question.
            if let text = first["content"] as? String {
                details["user_chars"] = "\(text.count)"
            } else if let blocks = first["content"] as? [[String: Any]] {
                let totalChars = blocks
                    .compactMap { $0["text"] as? String }
                    .reduce(0) { $0 + $1.count }
                details["user_chars"] = "\(totalChars)"
            }
        }
        if let toolChoice = body["tool_choice"] as? [String: Any],
           let toolName = toolChoice["name"] as? String {
            details["tool"] = toolName
        }
        if let context {
            details["feature"] = context.feature
            details["phase"] = context.phase
            if let weekNumber = context.weekNumber {
                details["week"] = "\(weekNumber)"
            }
            for key in context.metrics.keys.sorted() {
                if let value = context.metrics[key] {
                    details[key] = "\(value)"
                }
            }
        }

        return details
    }

    private func failureCategory(
        for error: Error,
        lifecycleAtStart: AppLifecycleSnapshot,
        lifecycleAtEnd: AppLifecycleSnapshot,
        didWaitForConnectivity: Bool = false
    ) -> String {
        // First: the client ended this itself, whatever the app was doing at the time.
        if error is AnthropicStreamStall {
            return "stream_stall"
        }
        let lifecycleChanged = lifecycleAtEnd.generation != lifecycleAtStart.generation
        if lifecycleChanged && lifecycleAtEnd.phase != .active {
            return "app_lifecycle_interruption"
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                // A stalled radio and a slow model produce the identical error code. Naming them
                // apart here is what stops a future reader repeating the conflation that sent
                // this investigation after the wrong cause.
                return didWaitForConnectivity ? "connectivity_wait_timeout" : "transport_timeout"
            case .networkConnectionLost:
                return lifecycleChanged ? "app_lifecycle_disconnect" : "transport_disconnect"
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "transport_unreachable"
            case .cancelled:
                return lifecycleChanged ? "app_lifecycle_cancelled" : "transport_cancelled"
            default:
                return "transport_error_\(urlError.code.rawValue)"
            }
        }

        if let claudeError = error as? ClaudeError {
            switch claudeError {
            case .apiError(let message):
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.contains("HTTP 408") || trimmed.contains("(408)") {
                    return "server_timeout"
                }
                if trimmed.contains("HTTP 429") || trimmed.contains("(429)") {
                    return "server_rate_limit"
                }
                if trimmed.contains("HTTP 5") || trimmed.hasPrefix("(5") {
                    return "server_disconnect_or_5xx"
                }
                return "api_error"
            case .parseError(let detail):
                if detail.hasPrefix("Envelope parse failure:") {
                    return "server_response_parse"
                }
                return "structured_output_parse"
            case .emptyResponse:
                return "empty_response"
            default:
                return "client_error"
            }
        }

        return lifecycleChanged ? "lifecycle_related_unknown" : "unknown_failure"
    }

    private func normalizedErrorDescription(_ error: Error) -> String {
        error.localizedDescription
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Prompt-cache accounting, pulled out of the response so a caching regression is visible.
    ///
    /// Caching fails SILENTLY: requests keep succeeding and the bill is just higher, with nothing
    /// to announce it. The usual shape is not a bad first implementation but a later edit to
    /// prompt assembly — a new per-request field landing inside the cached prefix — that misses on
    /// every call afterwards and goes unnoticed. These three numbers are the only ground truth
    /// that caching is working at all, so they belong in the log the owner can already read.
    ///
    /// `input_tokens` is the UNCACHED remainder only; total prompt size is the sum of all three.
    /// A `cache_read` of 0 on the second parallel candidate means `candidateCacheStagger` is too
    /// short and the pair is paying two write premiums instead of a write and a read.
    private func cacheUsageDetails(from data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = root["usage"] as? [String: Any] else {
            return [:]
        }
        var details: [String: String] = [:]
        if let value = usage["input_tokens"] as? Int { details["in_uncached"] = "\(value)" }
        if let value = usage["cache_read_input_tokens"] as? Int { details["cache_read"] = "\(value)" }
        if let value = usage["cache_creation_input_tokens"] as? Int { details["cache_write"] = "\(value)" }
        if let value = usage["output_tokens"] as? Int { details["out"] = "\(value)" }
        return details
    }

    private func serverRequestID(from response: HTTPURLResponse) -> String? {
        let keys = ["request-id", "x-request-id", "anthropic-request-id"]
        for key in keys {
            if let value = response.value(forHTTPHeaderField: key),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    /// Records a request event to the console AND to the durable on-device log.
    ///
    /// This used to be the `print` alone. On the owner's phone nothing reads stdout, so every
    /// diagnostic here — the request profile, each retry with its reason and backoff, the failure
    /// category, the lifecycle phase at the moment it broke — lived for an instant and vanished.
    /// That is exactly the evidence a reported failure needs, and it was being thrown away, so a
    /// generation that failed on device could only be guessed at afterwards.
    ///
    /// The `print` stays: with Xcode attached the console is still the fastest way to watch a live
    /// run. `recordRequestEvent` is the copy that survives the app being closed.
    private func logRequest(requestID: String, event: String, details: [String: String]) {
        let payload = details
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
        let line = "[AnthropicClient][\(requestID)][\(event)] \(payload)"
        print(line)
        WorkoutGenerationDiagnostics.recordRequestEvent(line)
    }

    /// Exponential backoff with a lower-bounded jitter window (half the nominal delay to the
    /// full delay — deliberately not AWS-style "full jitter", which can collapse toward an
    /// immediate retry). The generator fires several candidates concurrently; without jitter
    /// every one that hits the same 429/5xx retries at the identical instant, reproducing the
    /// burst that caused the throttle on every round instead of spreading it out.
    private func backoff(attempt: Int) -> UInt64 {
        let baseNanos: UInt64 = 1_000_000_000
        let multiplier = UInt64(1 << min(attempt - 1, 4))
        let ceiling = baseNanos * multiplier
        // Never drop below half the nominal delay — jitter should spread a burst, not defeat
        // the backoff.
        return UInt64.random(in: (ceiling / 2)...ceiling)
    }

    /// Honor the server's `retry-after` header (capped at 30s) when present, so a
    /// fixed exponential backoff doesn't immediately trigger another 429 during
    /// real rate limiting. Falls back to exponential backoff otherwise.
    private func retryDelay(for response: HTTPURLResponse, attempt: Int) -> UInt64 {
        if let retryAfter = response.value(forHTTPHeaderField: "retry-after"),
           let seconds = Double(retryAfter.trimmingCharacters(in: .whitespaces)),
           seconds > 0 {
            let directive = UInt64(min(seconds, 30) * 1_000_000_000)
            // Wait at least as long as the server asked, plus up to 1s of spread so
            // concurrent candidates do not all resume on the same tick.
            return directive + UInt64.random(in: 0...1_000_000_000)
        }
        return backoff(attempt: attempt)
    }

    private func shouldRetry(statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
    }

    /// A timeout is retried ONLY when the attempt is PROVEN never to have reached Anthropic.
    ///
    /// Refusing every timeout was the right instinct for the wrong reason: the danger is
    /// double-billing a request that already completed server-side, and that danger is real only
    /// for a request that got on the wire. `ConnectivityWaitRecorder.isFreeToRetry` is the proof
    /// — it requires both a connectivity stall and zero body bytes sent, so the request cannot
    /// have been generated or billed.
    ///
    /// "Stalled on connectivity" ALONE is not that proof, and treating it as such was a
    /// double-billing bug: a signal blip at the start of a request that then succeeds, is billed,
    /// and later times out on genuine model latency would have been retried as though it were
    /// free. Anything short of the full proof keeps the old behaviour: assume it may have been
    /// served and do not pay for it twice.
    ///
    /// A failure on an attempt that started off screen, or during which the app's state changed
    /// at all (locked, switched away, or merely interrupted by Control Center, Notification
    /// Center or a call banner), is held to the same proof. The broad reading can cost a retry
    /// that would have worked (Wi-Fi switched off from Control Center); that costs the owner one
    /// manual retry, not money. Owner, 2026-12-03: week 2 ended with "the network
    /// connection dropped" after a long wait. `.networkConnectionLost` counted as transient and
    /// was retried up to `maxAttempts` times per request, so a phone that auto-locked mid-stream
    /// paid for fresh attempts that could not finish either, and each one lengthened the wait.
    /// A drop while the app stayed on screen (a signal blip) is still retried as before.
    /// Pinned by ConnectivityRetryTests.
    static func shouldRetry(error: Error, isFreeToRetry: Bool, appLeftForeground: Bool) -> Bool {
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return isFreeToRetry
        }
        if appLeftForeground {
            return isFreeToRetry
        }
        return error.isTransientNetworkFailure
    }
}

nonisolated struct AnthropicResponse: Codable {
    let content: [ContentBlock]
    let stopReason: String?

    enum CodingKeys: String, CodingKey {
        case content
        case stopReason = "stop_reason"
    }
}

nonisolated struct ContentBlock: Codable {
    let type: Kind
    let text: String?

    enum Kind: Equatable {
        case text
        case toolUse
        case other(String)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawType = try container.decode(String.self, forKey: .type)

        switch rawType {
        case "text":
            type = .text
        case "tool_use":
            type = .toolUse
        default:
            type = .other(rawType)
        }

        text = try container.decodeIfPresent(String.self, forKey: .text)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch type {
        case .text:
            try container.encode("text", forKey: .type)
        case .toolUse:
            try container.encode("tool_use", forKey: .type)
        case .other(let rawValue):
            try container.encode(rawValue, forKey: .type)
        }

        try container.encodeIfPresent(text, forKey: .text)
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case text
    }
}

nonisolated private struct AnthropicErrorResponse: Decodable {
    let error: AnthropicErrorPayload
}

nonisolated private struct AnthropicErrorPayload: Decodable {
    let message: String
}

nonisolated enum ClaudeError: LocalizedError {
    case apiError(String)
    case emptyResponse
    case parseError(String)
    case noPhotos
    case invalidImage
    /// A generation that ended because the request never completed (connection dropped, timed
    /// out, unreachable, cut off). The message is written for the lifter and shown as-is, with
    /// no "API error:" label (`ClaudeService.networkFailureError`).
    case interrupted(String)

    var errorDescription: String? {
        switch self {
        case .interrupted(let message): return message
        case .apiError(let msg): return "API error: \(msg)"
        case .emptyResponse: return "No response from Claude"
        case .parseError(let detail): return "Parse error: \(detail)"
        case .noPhotos: return "No photos provided"
        case .invalidImage: return "Could not process image"
        }
    }
}

extension Error {
    var isTransientNetworkFailure: Bool {
        if let urlError = self as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return true
            default:
                return false
            }
        }

        if let claudeError = self as? ClaudeError {
            switch claudeError {
            case .apiError(let message):
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.contains("HTTP 408")
                    || trimmed.contains("(408)")
                    || trimmed.contains("HTTP 429")
                    || trimmed.contains("(429)")
                    || trimmed.contains("HTTP 5")
                    || trimmed.hasPrefix("(5")
                    || trimmed.contains("failed after retry")
            default:
                return false
            }
        }

        return false
    }

    var isStructuredResponseEnvelopeFailure: Bool {
        guard let claudeError = self as? ClaudeError else { return false }

        switch claudeError {
        case .parseError(let detail):
            return detail.hasPrefix("Envelope parse failure:")
        default:
            return false
        }
    }

    var isRecoverableStructuredOutputFailure: Bool {
        guard let claudeError = self as? ClaudeError else { return false }

        switch claudeError {
        case .emptyResponse:
            return true
        case .parseError(let detail):
            return detail.hasPrefix("Tool protocol failure:") || detail.hasPrefix("Tool payload decode failure")
        default:
            return false
        }
    }

    var isNutritionPayloadDecodeFailure: Bool {
        guard let claudeError = self as? ClaudeError else { return false }

        switch claudeError {
        case .parseError(let detail):
            return detail.hasPrefix("Could not decode nutrition response.")
                || detail.hasPrefix("Could not encode nutrition response as data.")
        default:
            return false
        }
    }
}
