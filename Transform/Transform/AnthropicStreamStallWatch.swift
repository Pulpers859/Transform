import Foundation

/// Decides when a streamed Messages response has stopped making progress, so the request can be
/// ended in minutes instead of running to URLSession's 900 s resource cap.
///
/// WHY THIS EXISTS
/// ---------------
/// 2026-12-23, week 3: both streamed requests logged `start` and nothing else for 640 s and 645 s,
/// then died with "network connection lost" (INC-11). The per-request timeout is an INACTIVITY
/// timer and Anthropic's `ping` events are bytes, so a stream that pings without finishing never
/// trips it; only URLSession's 900 s resource cap would. Whether that is what happened on 12-23 is
/// a hypothesis: the log cannot tell a stream that pinged in the foreground from an app that was
/// suspended and found its sockets dead on return (`lifecycle_transitions` now separates them).
///
/// WHAT IT CANNOT DO: judge progress mid-generation. The week arrives as one tool parameter
/// (`days`), and without `eager_input_streaming` the API "buffers and validates each parameter
/// value before streaming it back" (Anthropic fine-grained tool streaming docs), so a HEALTHY
/// generation is pings for most of its length and then a burst. A "no content for N seconds"
/// rule would end every normal generation; a review caught one in the first draft of this type.
///
/// LIMITS (owner's Network Log, 22 successful generations, computed 2026-12-23): the slowest took
/// 119 s end to end, and the slowest output rate was 53.9 tokens/s, at which a full 8192-token
/// answer takes 152 s. `firstProgress` 120 s: `message_start` is sent when the server begins, so
/// two minutes without even that is a request that never started. `total` 300 s is about twice
/// the full-length answer at the slowest rate. Pinned by StreamStallAndCandidateRaceTests.
nonisolated struct StreamStallWatch {
    struct Limits: Equatable {
        /// No event other than `ping` since the attempt started.
        var firstProgress: TimeInterval
        /// The attempt as a whole, whatever arrived.
        var total: TimeInterval

        static let standard = Limits(firstProgress: 120, total: 300)
    }

    enum Stall: Equatable {
        case nothingStarted
        case overTotal
    }

    let startedAt: Date
    let limits: Limits
    private(set) var pingCount = 0
    private(set) var progressEventCount = 0
    private(set) var firstProgressAt: Date?
    private(set) var lastProgressAt: Date?

    init(startedAt: Date, limits: Limits = .standard) {
        self.startedAt = startedAt
        self.limits = limits
    }

    /// `eventType` is the SSE payload's `type`, or nil for a line that carried no event.
    /// Every type except `ping` is progress, including `message_start` and `error`.
    mutating func observe(eventType: String?, at time: Date) {
        guard let eventType else { return }
        if eventType == "ping" {
            pingCount += 1
            return
        }
        progressEventCount += 1
        if firstProgressAt == nil { firstProgressAt = time }
        lastProgressAt = time
    }

    /// Checked on every line the stream delivers; pings keep that loop turning while the answer
    /// is buffered. Total silence is URLSession's inactivity timeout to catch.
    func stall(at now: Date) -> Stall? {
        let elapsed = now.timeIntervalSince(startedAt)
        if elapsed > limits.total { return .overTotal }
        if firstProgressAt == nil, elapsed > limits.firstProgress { return .nothingStarted }
        return nil
    }
}

/// Thrown when `StreamStallWatch` ends a request. Never retried: the request reached Anthropic and
/// may be billed.
nonisolated struct AnthropicStreamStall: Error, CustomStringConvertible {
    let stall: StreamStallWatch.Stall
    let elapsedSeconds: Int

    var description: String { "stream stalled (\(stall)) after \(elapsedSeconds)s" }
}
