import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Protects a paid AI call in flight (week generation, body analysis) from the app being
/// suspended, and hands everything back as soon as the work ends.
///
/// Two protections:
/// - The screen is kept on until the call's owner calls `end()` (`ScreenAwakePolicy.beginAICall`),
///   including after a trip away from the app outlasts the grace period below. Without it
///   auto-lock could fire during a minutes-long generation: a locked phone sends Transform to
///   the background, iOS suspends it, and the connection to Anthropic dies (owner, 2026-12-03,
///   week 2: "the network connection dropped"). A call cut off that way can still be billed,
///   and trying again pays a second time.
/// - iOS's short background grace period (often around 30 seconds, at the system's
///   discretion), which covers a quick glance at another app, not a locked phone.
/// Not covered by a test: UIKit lifecycle behaviour. The screen-claim bookkeeping is pinned by
/// ScreenAwakePolicyTests.
@MainActor
final class BackgroundWorkGrace {
    #if canImport(UIKit)
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    #endif
    /// Separate from `identifier`: iOS can refuse the background task (`.invalid`), and the
    /// screen claim must still be released exactly once.
    private var holdsScreen = false

    init(name: String) {
        ScreenAwakePolicy.beginAICall()
        holdsScreen = true
        #if canImport(UIKit)
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // Called when the grace period runs out: the task MUST be ended here or iOS
            // terminates the app. Only the background time is handed back; the screen claim
            // stays until the call itself ends, so coming back to the app mid-call (retries,
            // the correction pass) still runs with the screen held on.
            self?.endBackgroundTime()
        }
        #endif
    }

    /// Ends everything. Call when the AI work is over. Safe to call more than once.
    func end() {
        if holdsScreen {
            holdsScreen = false
            ScreenAwakePolicy.endAICall()
        }
        endBackgroundTime()
    }

    private func endBackgroundTime() {
        #if canImport(UIKit)
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
        #endif
    }
}
