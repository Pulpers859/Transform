import Foundation

/// Keeps barbell weights straight between this phone and its backups.
///
/// The app reads a barbell weight as the total, bar included. The owner logged plates only until
/// 2026-12-29, then added the bar to his past logs with a Settings screen that shipped in sideload 20
/// and was removed at his request on 2026-12-31. The corrected numbers are ordinary stored weights.
///
/// Do not remove this or `addedBarLbs`. Each corrected record carries how far its weight is from what
/// was first logged; without it, importing a backup from before the correction adds every corrected
/// session a second time as plates only. Pinned by BarWeightCorrectionTests.
@MainActor
enum BarWeightCorrection {
    private static func hasAnySets(_ log: ExercisePerformanceLog) -> Bool {
        !log.setLogsJSON.isEmpty || !log.warmupSetsJSON.isEmpty || log.weightLbs > 0
    }

    /// Brings a session from a backup to the way this phone counts the lift, so one lift never mixes
    /// plates-only and total weights. `phoneBar`/`backupBar`: the bar added there, 0 when none.
    ///
    /// Sessions a corrected backup holds without a marker were logged as totals, so on a phone that
    /// still counts plates only they lose the bar too, and the negative marker keeps the backup able
    /// to recognise them.
    static func matchPhone(_ log: ExercisePerformanceLog, phoneHasLift: Bool, phoneBar: Double, backupBar: Double) {
        guard phoneHasLift, hasAnySets(log), isReadable(log) else { return }
        let change: Double
        if phoneBar > 0 {
            // Unmarked here means a total when the backup was corrected, plates only when it was not.
            change = log.addedBarLbs > 0 ? phoneBar - log.addedBarLbs : (backupBar > 0 ? 0 : phoneBar)
        } else {
            change = -backupBar
        }
        if change != 0 { shift(log, by: change) }
    }

    /// The weight as first logged, which backups match sessions by. A warm-up-only row carries the
    /// marker (it blocks a second bar) but its weight never moved.
    static func firstLoggedWeight(_ weightLbs: Double, marker: Double, hasSets: Bool) -> Double {
        !hasSets && weightLbs == 0 ? 0 : weightLbs - marker
    }

    /// Last and best from the logs themselves, for a lift whose two sides had different bars added:
    /// shifting the backup's summary would shift its later totals too.
    static func rebuildSummary(_ entry: ExerciseWeightEntry, from logs: [ExercisePerformanceLog]) {
        let own = logs.filter { $0.canonicalExerciseKey == entry.canonicalExerciseKey && $0.countsTowardSummary }
        guard let latest = own.max(by: { $0.loggedAt < $1.loggedAt }) else { return }
        let top = WorkingSetAnalysis.summaryTop(from: latest.summarySetLogs)
        entry.loggedAt = latest.loggedAt
        entry.weightLbs = top?.weightLbs ?? latest.weightLbs
        entry.repsCompleted = top?.reps ?? latest.repsCompleted
        entry.notes = latest.notes
        entry.setBest(ExerciseBestRule.best(of: own.compactMap(\.summaryCandidate)))
        entry.addedBarLbs = own.map(\.addedBarLbs).max() ?? entry.addedBarLbs
    }

    /// `decodedSetLogs` returns [] for text it cannot read, and writing that back would erase the
    /// workout.
    private static func isReadable(_ log: ExercisePerformanceLog) -> Bool {
        (log.setLogsJSON.isEmpty || !log.decodedSetLogs.isEmpty)
            && (log.warmupSetsJSON.isEmpty || !log.decodedWarmupSets.isEmpty)
    }

    private static func shift(_ log: ExercisePerformanceLog, by change: Double) {
        func moved(_ sets: [SetLogEntry]) -> [SetLogEntry] {
            sets.map { set in
                var copy = set
                copy.weightLbs = max(0, set.weightLbs + change)
                return copy
            }
        }
        let sets = log.decodedSetLogs, warmups = log.decodedWarmupSets
        // A row with only warm-ups keeps its 0: giving it a weight would make it a workout.
        if !sets.isEmpty || log.weightLbs > 0 { log.weightLbs = max(0, log.weightLbs + change) }
        if !sets.isEmpty { log.setLogsJSON = ExercisePerformanceLog.encodeSetLogs(moved(sets)) }
        if !warmups.isEmpty { log.warmupSetsJSON = ExercisePerformanceLog.encodeSetLogs(moved(warmups)) }
        log.addedBarLbs += change
    }
}
