import Foundation
#if os(iOS)
import BackgroundTasks
#endif

/// The pure parts of `ContinuedProcessingClaim`, so they run in the headless tests.
nonisolated enum ContinuedProcessingPlan {
    /// The Info.plist entry that permits these tasks, `<bundle id>.generation.*` (Transform-Info.plist).
    static let permittedIdentifiersKey = "BGTaskSchedulerPermittedIdentifiers"

    /// A fresh identifier under the first wildcard entry the app's Info.plist permits.
    ///
    /// Fresh every time because "the system kills the app on the second registration of the same
    /// task identifier" (BGTaskScheduler `register` docs), and a second generation in one launch
    /// is ordinary. Read from the plist rather than built from the bundle id so the two cannot
    /// disagree if a re-signing tool rewrites one of them. nil when nothing is permitted.
    static func taskIdentifier(permitted: [String]?, unique: String) -> String? {
        guard let wildcard = permitted?.first(where: { $0.hasSuffix(".*") && $0.count > 2 }) else {
            return nil
        }
        return String(wildcard.dropLast()) + unique
    }

    /// Typical length of a generation, for the progress estimate: the owner's 22 logged
    /// successes took 77-119 s (2026-12-23).
    static let expectedSeconds: TimeInterval = 120

    /// Percent shown on the Lock Screen. An ESTIMATE from elapsed time: the API sends nothing
    /// that measures how far along a week is (its tool input arrives buffered). It must keep
    /// moving, because "tasks that do not report any progress will be expired" (WWDC25 227), and
    /// it never reaches 100 before the work actually ends.
    static func estimatedPercent(elapsed: TimeInterval) -> Int64 {
        guard elapsed > 0 else { return 1 }
        // Fast to 90 % over the expected time, then creeps toward 99 so it never stalls.
        let early = min(90, elapsed / expectedSeconds * 90)
        let late = elapsed > expectedSeconds ? min(9, (elapsed - expectedSeconds) / 30) : 0
        return Int64(max(1, min(99, (early + late).rounded(.down))))
    }
}

/// Asks iOS to keep a user-started generation running if the owner locks the phone or leaves
/// the app, with progress on the Lock Screen (BGContinuedProcessingTask, iOS 26). Owned by
/// `BackgroundWorkGrace`.
///
/// What it does NOT cover, per Apple: "The system cancels any running tasks if a person closes the
/// app in the app switcher, but the app doesn't receive an indication of cancellation in that
/// case." The system can also end it under resource pressure, and the owner can cancel it from
/// the Live Activity; `wasStoppedBySystem` reports those.
///
/// Whether iOS grants it on a build re-signed by Signulous is unknown; every outcome is written
/// to the Network Log as `[ContinuedProcessing]` so a device test answers it. Not covered by a
/// test: the BackgroundTasks calls. `ContinuedProcessingPlan` is pinned by
/// ContinuedProcessingPlanTests.
@MainActor
final class ContinuedProcessingClaim {
    private(set) var wasStoppedBySystem = false
    private let label: String
    private let onSystemStop: @MainActor () -> Void
    private var finished = false
    private let startedAt = Date()
    #if os(iOS)
    private var task: BGContinuedProcessingTask?
    private var progressTicker: Task<Void, Never>?
    #endif

    init(title: String, subtitle: String, onSystemStop: @escaping @MainActor () -> Void) {
        self.onSystemStop = onSystemStop
        self.label = String(UUID().uuidString.prefix(8))
        #if os(iOS)
        let permitted = Bundle.main.object(forInfoDictionaryKey: ContinuedProcessingPlan.permittedIdentifiersKey) as? [String]
        guard let identifier = ContinuedProcessingPlan.taskIdentifier(permitted: permitted, unique: UUID().uuidString) else {
            log("unavailable", ["reason": "no_permitted_identifier"])
            return
        }
        // `.main`, so the handler runs where this main-actor object lives.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: DispatchQueue.main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self else {
                    // The generation, and this claim with it, ended before iOS started the task.
                    task.setTaskCompleted(success: false)
                    return
                }
                self.attach(task)
            }
        }
        guard registered else {
            log("unavailable", ["reason": "register_refused", "identifier": identifier])
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Fail rather than queue: a queued task could start after the generation has finished.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            log("submitted", ["identifier": identifier])
        } catch {
            log("submit_failed", ["error": String(describing: error)])
        }
        #endif
    }

    #if os(iOS)
    private func attach(_ bgTask: BGTask) {
        guard let continued = bgTask as? BGContinuedProcessingTask else {
            bgTask.setTaskCompleted(success: false)
            return
        }
        guard !finished else {
            // The work ended before iOS started the task.
            continued.setTaskCompleted(success: true)
            return
        }
        task = continued
        continued.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor in self?.systemStopped() }
        }
        continued.progress.totalUnitCount = 100
        continued.progress.completedUnitCount = ContinuedProcessingPlan.estimatedPercent(elapsed: 0)
        log("granted", [:])
        progressTicker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, let task = self.task, !self.finished else { return }
                task.progress.completedUnitCount = ContinuedProcessingPlan.estimatedPercent(
                    elapsed: Date().timeIntervalSince(self.startedAt)
                )
            }
        }
    }

    /// iOS ended the background task. Apple: "The system cancels a `fail` task right away if it
    /// can't begin processing the task immediately", which can happen while the app is still on
    /// screen. There the generation itself is fine and keeps running in the foreground; only an
    /// app actually in the background loses its work (review finding, 2026-12-23).
    private func systemStopped() {
        guard !finished else { return }
        let elapsed = "\(Int(Date().timeIntervalSince(startedAt)))"
        guard AppLifecycleMonitor.shared.snapshot().phase != .active else {
            log("stopped_while_on_screen", ["elapsed_s": elapsed])
            complete(success: false)
            return
        }
        wasStoppedBySystem = true
        log("stopped_by_system", ["elapsed_s": elapsed])
        onSystemStop()
        complete(success: false)
    }
    #endif

    /// Call when the work is over. Safe to call more than once.
    func end(success: Bool) {
        guard !finished else { return }
        #if os(iOS)
        complete(success: success)
        #else
        finished = true
        #endif
    }

    #if os(iOS)
    private func complete(success: Bool) {
        finished = true
        progressTicker?.cancel()
        progressTicker = nil
        if let task {
            task.progress.completedUnitCount = 100
            task.setTaskCompleted(success: success)
            log("completed", ["success": "\(success)"])
        }
        task = nil
    }
    #endif

    private func log(_ event: String, _ details: [String: String]) {
        let payload = details.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        WorkoutGenerationDiagnostics.recordRequestEvent("[ContinuedProcessing][\(label)][\(event)] \(payload)")
    }
}
