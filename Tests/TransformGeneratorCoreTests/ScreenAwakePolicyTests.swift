import XCTest
@testable import Transform

/// Owner, 2026-11-21: keep the screen on between sets, but never hold it on for a session
/// that has gone quiet (a forgotten, unfinished day).
final class ScreenAwakePolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func awake(started: TimeInterval?, ended: TimeInterval? = nil,
                       completed: Bool = false, closed: Bool = false) -> Bool {
        ScreenAwakePolicy.shouldKeepAwake(
            dayIsCompleted: completed, sessionIsClosed: closed,
            sessionStartedAt: started.map { now.addingTimeInterval(-$0) },
            sessionEndedAt: ended.map { now.addingTimeInterval(-$0) },
            now: now)
    }

    func testNoSessionMeansNormalLocking() {
        XCTAssertFalse(awake(started: nil))
    }

    func testActiveSessionKeepsTheScreenOn() {
        // Started 40 min ago, last set logged 2 min ago.
        XCTAssertTrue(awake(started: 40 * 60, ended: 2 * 60))
    }

    func testJustStartedTimerKeepsTheScreenOn() {
        XCTAssertTrue(awake(started: 30))
    }

    func testQuietSessionReleasesTheScreen() {
        XCTAssertTrue(awake(started: 60 * 60, ended: ScreenAwakePolicy.idleLimit))
        XCTAssertFalse(awake(started: 60 * 60, ended: ScreenAwakePolicy.idleLimit + 1))
    }

    func testFinishedOrClosedSessionReleasesTheScreen() {
        XCTAssertFalse(awake(started: 40 * 60, ended: 60, completed: true))
        XCTAssertFalse(awake(started: 40 * 60, ended: 60, closed: true))
    }

    func testAStampFarInTheFutureIsNotActivity() {
        XCTAssertFalse(awake(started: -3600))
    }

    // MARK: - Claims (owner, 2026-12-03: week 2 dropped its connection after a long wait)
    // Written with the fix: `ScreenAwakeClaims` is new, so there was no red step to run.

    func testAnAICallKeepsTheScreenOnWithNoWorkoutOpen() {
        var claims = ScreenAwakeClaims()
        XCTAssertFalse(claims.keepAwake)
        claims.beginAICall()
        XCTAssertTrue(claims.keepAwake)
        claims.endAICall()
        XCTAssertFalse(claims.keepAwake)
    }

    /// Leaving a workout day clears only the day's claim; a week still generating keeps the
    /// screen on.
    func testClosingTheWorkoutDayDoesNotReleaseAGeneratingWeek() {
        var claims = ScreenAwakeClaims()
        claims.workoutSession = true
        claims.beginAICall()
        claims.workoutSession = false
        XCTAssertTrue(claims.keepAwake)
        claims.endAICall()
        XCTAssertFalse(claims.keepAwake)
    }

    /// Overlapping calls release the screen only when the last one ends, and a stray extra end
    /// cannot cancel a later call's claim.
    func testOverlappingCallsAndAStrayEndKeepTheCountHonest() {
        var claims = ScreenAwakeClaims()
        claims.beginAICall()
        claims.beginAICall()
        claims.endAICall()
        XCTAssertTrue(claims.keepAwake)
        claims.endAICall()
        claims.endAICall()
        XCTAssertFalse(claims.keepAwake)
        claims.beginAICall()
        XCTAssertTrue(claims.keepAwake)
    }
}
