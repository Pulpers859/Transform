import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Whether the phone should be kept from auto-locking while a workout day is on screen.
///
/// Owner, 2026-11-21: the screen went to sleep between sets, so every set started with an
/// unlock. Keeping it awake for as long as a session is merely "open" would be wrong the
/// other way: a day is open from its first set until it is finished, and a lifter who walks
/// away without tapping Finish would leave the screen lit, draining the battery, for as long
/// as the day stays on screen. So the screen stays awake only while the session has seen
/// activity recently: its latest stamp (`sessionStartedAt`, or `sessionEndedAt`, which every
/// logged set pushes forward in `SessionLifecycle.noteSetLogged`) is within `idleLimit` of now.
/// Pinned by ScreenAwakePolicyTests.
enum ScreenAwakePolicy {
    /// Far longer than any rest the app accepts (the fallback plan uses up to 150 s and the
    /// validator accepts AI rest up to 240 s) plus a long set and a chat; short enough that a
    /// forgotten session stops holding the screen within the half hour. Heuristic, not measured.
    static let idleLimit: TimeInterval = 20 * 60

    static func shouldKeepAwake(
        dayIsCompleted: Bool,
        sessionIsClosed: Bool,
        sessionStartedAt: Date?,
        sessionEndedAt: Date?,
        now: Date
    ) -> Bool {
        guard !dayIsCompleted, !sessionIsClosed, let start = sessionStartedAt else { return false }
        let lastActivity = max(start, sessionEndedAt ?? start)
        let idle = now.timeIntervalSince(lastActivity)
        // A stamp in the future (clock change, edited times) is not "recent activity".
        return idle >= -60 && idle <= idleLimit
    }

    /// Everything currently asking for the screen to stay on. Each owner changes only its own
    /// claim, so neither can switch the screen off under the other.
    @MainActor private static var claims = ScreenAwakeClaims()

    /// The workout day's claim (`shouldKeepAwake` above). Kept as `apply` so the day screen's
    /// call sites read as before; it no longer overrides a paid AI call in flight.
    @MainActor
    static func apply(_ keepAwake: Bool) {
        claims.workoutSession = keepAwake
        push()
    }

    /// A paid AI call (week generation, body analysis) started or ended. See
    /// `BackgroundWorkGrace`, which is the only caller.
    @MainActor
    static func beginAICall() {
        claims.beginAICall()
        push()
    }

    @MainActor
    static func endAICall() {
        claims.endAICall()
        push()
    }

    /// Applies the combined decision to the device. UIKit only; not covered by a test.
    @MainActor
    private static func push() {
        #if canImport(UIKit)
        let keepAwake = claims.keepAwake
        if UIApplication.shared.isIdleTimerDisabled != keepAwake {
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        #endif
    }
}

/// Who wants the screen kept on right now.
///
/// Owner, 2026-12-03: week 2 failed with "the network connection dropped" after a long wait.
/// Nothing kept the screen on while a week generated, so auto-lock could fire mid-call; a
/// locked phone sends Transform to the background, iOS suspends it once its short grace runs
/// out, and the open connection to Anthropic dies. (That chain is reasoned from the code, not
/// reproduced on his phone.) A running AI call now holds the screen on, as an active workout
/// day already did. The two are separate claims because the day screen clears its own when it
/// closes, and that must not release the screen while a week is still generating. A counter,
/// not a flag, because calls can overlap. Pinned by ScreenAwakePolicyTests.
nonisolated struct ScreenAwakeClaims: Equatable {
    var workoutSession = false
    private(set) var aiCallsInFlight = 0

    var keepAwake: Bool { workoutSession || aiCallsInFlight > 0 }

    mutating func beginAICall() { aiCallsInFlight += 1 }

    /// Never below zero, so an unmatched end cannot cancel a later call's claim.
    /// (`BackgroundWorkGrace` already ends each claim once; this is the second guard.)
    mutating func endAICall() { aiCallsInFlight = max(0, aiCallsInFlight - 1) }
}
