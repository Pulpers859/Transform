import Foundation

/// Decides when a streamed Messages response has stopped making progress, so the request can be
/// ended in minutes instead of running to URLSession's 900 s resource cap.
///
/// WHY THIS EXISTS
/// ---------------
/// 2026-12-23, week 3: both streamed requests logged `start` and nothing else for 640 s and 645 s,
/// then died with "network connection lost" (INC-11). The per-request timeout is an INACTIVITY
/// timer, and Anthropic's `ping` events are bytes, so a stream that sends pings but no content
/// never trips it. This watch separates pings from progress: any other event type is progress.
///
/// STUB: red-test commit. Never reports a stall; the real rules follow in the fix commit.
struct StreamStallWatch {
    struct Limits: Equatable {
        /// No progress event at all since the attempt started.
        var firstProgress: TimeInterval
        /// No progress event since the last one, once progress has started.
        var progressGap: TimeInterval
        /// The attempt as a whole, however steady its progress.
        var total: TimeInterval

        static let standard = Limits(firstProgress: 120, progressGap: 60, total: 360)
    }

    enum Stall: Equatable {
        case nothingStarted
        case progressStopped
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
    mutating func observe(eventType: String?, at time: Date) {}

    func stall(at now: Date) -> Stall? { nil }
}

/// Thrown when `StreamStallWatch` ends a request. Never retried: the request reached Anthropic and
/// may be billed.
struct AnthropicStreamStall: Error, CustomStringConvertible {
    let stall: StreamStallWatch.Stall
    let elapsedSeconds: Int

    var description: String { "stream stalled (\(stall)) after \(elapsedSeconds)s" }
}
