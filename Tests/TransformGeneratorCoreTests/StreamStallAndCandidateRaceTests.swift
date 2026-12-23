import XCTest
@testable import Transform

/// Pins how long a week generation can hang (INC-11, 2026-12-23).
///
/// Both week-3 requests logged `start` and nothing else for 640 s and 645 s. The per-request
/// timeout is an inactivity timer and pings are bytes, so a stream that pings without finishing
/// never trips it; only URLSession's 900 s resource cap would. Whether 12-23 was that, or an app
/// suspended while away, the log cannot say (see `StreamStallWatch`). The owner's 22 logged successes took 77-119 s, and
/// paired candidates finished at most 9 s apart (computed from his Network Log, 2026-12-23).
@MainActor
final class StreamStallAndCandidateRaceTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_000_000)

    /// Feeds `events` (seconds after start, SSE `type`) and returns the first stall the watch
    /// reports when checked at each event, as the client does on every line.
    private func firstStall(_ events: [(Double, String?)]) -> (at: Double, stall: StreamStallWatch.Stall)? {
        var watch = StreamStallWatch(startedAt: start)
        for (offset, type) in events {
            let now = start.addingTimeInterval(offset)
            watch.observe(eventType: type, at: now)
            if let stall = watch.stall(at: now) { return (offset, stall) }
        }
        return nil
    }

    private func pings(from: Double, to: Double, every: Double = 15) -> [(Double, String?)] {
        stride(from: from, through: to, by: every).map { ($0, "ping") }
    }

    // MARK: - Stall watch

    /// The 2026-12-23 shape: a connection that only ever sends pings.
    func testPingsAloneEndWithinTheFirstProgressLimit() throws {
        let hit = try XCTUnwrap(firstStall(pings(from: 0, to: 645)), "a ping-only stream must stall")
        XCTAssertEqual(hit.stall, .nothingStarted)
        XCTAssertLessThanOrEqual(hit.at, StreamStallWatch.Limits.standard.firstProgress + 15)
    }

    /// The shape of a HEALTHY generation with buffered tool input: the API "buffers and validates
    /// each parameter value before streaming it back" (fine-grained tool streaming docs), and the
    /// whole week is the one `days` parameter. So: start events, the short `weekSummary`, then
    /// only pings until the week is done, then a burst. The first draft of the watch ended this
    /// at 65-75 s (review finding, 2026-12-23); the slowest logged success took 119 s.
    private func bufferedGeneration(endingAt end: Double, pingEvery: Double = 5) -> [(Double, String?)] {
        var events: [(Double, String?)] = [(0.5, nil), (1, "message_start"), (1.2, "content_block_start")]
        events += stride(from: 1.5, through: 4, by: 0.25).map { ($0, "content_block_delta") }
        events += stride(from: 5, through: end - 1, by: pingEvery).map { ($0, "ping") }
        events += stride(from: end - 0.9, through: end - 0.2, by: 0.05).map { ($0, "content_block_delta") }
        events += [(end - 0.1, "content_block_stop"), (end - 0.05, "message_delta"), (end, "message_stop")]
        return events
    }

    func testTheSlowestLoggedGenerationIsNotAStall() {
        XCTAssertNil(firstStall(bufferedGeneration(endingAt: 119)))
        XCTAssertNil(firstStall(bufferedGeneration(endingAt: 119, pingEvery: 15)))
    }

    /// A full 8192-token answer at the slowest logged output rate (53.9 tokens/s) takes 152 s.
    func testAFullLengthAnswerAtTheSlowestLoggedRateIsNotAStall() {
        XCTAssertNil(firstStall(bufferedGeneration(endingAt: 8192 / 53.9 + 5)))
    }

    /// A slow server that pauses before starting (queueing) but starts inside the limit is fine.
    func testALateStartInsideTheLimitIsNotAStall() {
        var events = pings(from: 0, to: 105)
        events += [(110, "message_start")]
        events += stride(from: 115.0, through: 230, by: 5).map { ($0, "ping") }
        events += [(231, "content_block_delta"), (232, "message_stop")]
        XCTAssertNil(firstStall(events))
    }

    /// Steady progress cannot run forever either.
    func testSteadyProgressIsCappedByTheTotal() throws {
        var events: [(Double, String?)] = [(1, "message_start")]
        events += stride(from: 2.0, through: 500, by: 1).map { ($0, "content_block_delta") }
        let hit = try XCTUnwrap(firstStall(events))
        XCTAssertEqual(hit.stall, .overTotal)
        XCTAssertLessThanOrEqual(hit.at, StreamStallWatch.Limits.standard.total + 1)
    }

    /// Blank lines and `event:` lines carry no event and are not progress.
    func testLinesWithoutAnEventAreNotProgress() throws {
        let events: [(Double, String?)] = stride(from: 0.0, through: 200, by: 5).map { ($0, nil) }
        let hit = try XCTUnwrap(firstStall(events))
        XCTAssertEqual(hit.stall, .nothingStarted)
    }

    /// The watch counts what it saw, for the Network Log line that explains a failure.
    func testTheWatchCountsPingsAndProgress() {
        var watch = StreamStallWatch(startedAt: start)
        watch.observe(eventType: "ping", at: start.addingTimeInterval(1))
        watch.observe(eventType: "message_start", at: start.addingTimeInterval(2))
        watch.observe(eventType: "ping", at: start.addingTimeInterval(3))
        watch.observe(eventType: "content_block_delta", at: start.addingTimeInterval(4))
        XCTAssertEqual(watch.pingCount, 2)
        XCTAssertEqual(watch.progressEventCount, 2)
        XCTAssertEqual(watch.firstProgressAt, start.addingTimeInterval(2))
        XCTAssertEqual(watch.lastProgressAt, start.addingTimeInterval(4))
    }

    /// The owner reads this when a generation is ended for stalling.
    func testAStallReadsInPlainWords() {
        let text = ClaudeService.shared.terminalGenerationError(
            while: "generating week 3",
            underlying: AnthropicStreamStall(stall: .nothingStarted, elapsedSeconds: 121)
        ).localizedDescription
        XCTAssertTrue(text.contains("week 3"), text)
        XCTAssertTrue(text.contains("Nothing was changed"), text)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("try again"), text)
        for jargon in ["stall", "stream", "nothingStarted", "error 1", "API"] {
            XCTAssertFalse(text.contains(jargon), "\(jargon): \(text)")
        }
    }

    // MARK: - Candidate race

    private struct Week: Sendable, Equatable { let id: Int }

    /// A week that came back is not held hostage by a stuck sibling.
    func testAStuckSiblingDoesNotHoldAFinishedWeek() async {
        let began = Date()
        let results: [(Int, Result<Week, Error>)] = await CandidateRace.run(count: 2, graceAfterFirstSuccess: .milliseconds(300)) { i in
            if i == 1 { return .success(Week(id: 1)) }
            try? await Task.sleep(for: .seconds(20))
            return .success(Week(id: 2))
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 5, "waited on the stuck candidate")
        XCTAssertEqual(results.map(\.0), [1, 2])
        if case .success(let week) = results[0].1 { XCTAssertEqual(week, Week(id: 1)) } else { XCTFail("candidate 1 lost") }
        if case .success = results[1].1 { XCTFail("the stuck candidate cannot have finished") }
    }

    /// Both back inside the grace: both are kept, so the better one can still be chosen.
    func testSiblingsInsideTheGraceAreBothKept() async {
        let results: [(Int, Result<Week, Error>)] = await CandidateRace.run(count: 2, graceAfterFirstSuccess: .seconds(5)) { i in
            if i == 2 { try? await Task.sleep(for: .milliseconds(200)) }
            return .success(Week(id: i))
        }
        XCTAssertEqual(results.compactMap { try? $0.1.get() }, [Week(id: 1), Week(id: 2)])
    }

    /// A failure does not start the clock: the other candidate may still bring the week.
    func testAFailureDoesNotCutOffTheOtherCandidate() async {
        let results: [(Int, Result<Week, Error>)] = await CandidateRace.run(count: 2, graceAfterFirstSuccess: .milliseconds(100)) { i in
            if i == 1 { return .failure(URLError(.networkConnectionLost)) }
            try? await Task.sleep(for: .milliseconds(600))
            return .success(Week(id: 2))
        }
        XCTAssertEqual(try? results[1].1.get(), Week(id: 2))
    }
}
