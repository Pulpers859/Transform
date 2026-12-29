import Foundation

/// Adds the bar to barbell weights that were logged as plates only.
///
/// The app reads a barbell weight as the total: equipment steps, the 10% rule for big jumps and every
/// load estimate are shares of it. The owner logged plates only until 2026-12-29 and asked for his
/// past logs to be adjusted. Nothing here runs by itself: Settings lists the lifts and he picks which
/// ones and the bar's weight.
///
/// Every changed record carries `addedBarLbs`: how far its weight is from what was first logged. That
/// is what stops a bar being added twice and lets a backup recognise the same workout.
/// Pinned by BarWeightCorrectionTests.
@MainActor
enum BarWeightCorrection {
    struct Lift: Identifiable, Equatable {
        let key: String
        let name: String
        let sessions: Int
        let firstLogged: Date?
        let lastLogged: Date?
        let lastWeightLbs: Double
        /// The bar already added, or nil when this lift has not been corrected.
        let barLbs: Double?
        var id: String { key }
    }

    enum Failure: Error { case unreadableLog, changedSince }

    /// What a correction replaced, kept only while the screen is open. Undo puts the original text
    /// and numbers back, and refuses if anything was logged or edited in between.
    struct Change {
        fileprivate struct LogState: Equatable {
            let sets: String, warmups: String, weight: Double, marker: Double
            @MainActor init(_ log: ExercisePerformanceLog) {
                sets = log.setLogsJSON
                warmups = log.warmupSetsJSON
                weight = log.weightLbs
                marker = log.addedBarLbs
            }
        }
        fileprivate struct EntryState: Equatable {
            let weight: Double, best: Double, marker: Double, date: Date, reps: Int?
            @MainActor init(_ entry: ExerciseWeightEntry) {
                weight = entry.weightLbs
                best = entry.bestWeightLbs
                marker = entry.addedBarLbs
                date = entry.loggedAt
                reps = entry.repsCompleted
            }
        }
        fileprivate var logs: [(log: ExercisePerformanceLog, before: LogState, after: LogState)] = []
        fileprivate var entries: [(entry: ExerciseWeightEntry, before: EntryState, after: EntryState)] = []
    }

    /// A starting number only. Bars vary, EZ, trap and Smith bars most of all.
    static func usualBar(for name: String) -> Double {
        let lowered = name.lowercased()
        if lowered.contains("smith") || lowered.contains("ez") { return 20 }
        return lowered.contains("trap") ? 55 : 45
    }

    private static func hasAnySets(_ log: ExercisePerformanceLog) -> Bool {
        !log.setLogsJSON.isEmpty || !log.warmupSetsJSON.isEmpty || log.weightLbs > 0
    }

    static func lifts(logs: [ExercisePerformanceLog], entries: [ExerciseWeightEntry]) -> [Lift] {
        let logsByKey = Dictionary(grouping: logs.filter { hasAnySets($0) }, by: \.canonicalExerciseKey)
        let entryByKey = Dictionary(entries.map { ($0.canonicalExerciseKey, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(logsByKey.keys).union(entryByKey.keys).compactMap { key -> Lift? in
            let own = (logsByKey[key] ?? []).sorted { $0.loggedAt < $1.loggedAt }
            let entry = entryByKey[key]
            guard let name = entry?.exerciseName ?? own.last?.exerciseName,
                  WorkoutProgressionEngine.isBarbellLift(name) else { return nil }
            let bar = max(own.map(\.addedBarLbs).max() ?? 0, entry?.addedBarLbs ?? 0)
            return Lift(key: key, name: name, sessions: own.count,
                        firstLogged: own.first?.loggedAt ?? entry?.loggedAt, lastLogged: own.last?.loggedAt ?? entry?.loggedAt,
                        lastWeightLbs: entry?.weightLbs ?? own.last?.weightLbs ?? 0, barLbs: bar > 0 ? bar : nil)
        }.sorted { $0.name < $1.name }
    }

    /// Adds each lift's bar to every set, warm-up, last and best weight. All or nothing across every
    /// lift given: one log whose sets cannot be read stops it before anything is written. A lift
    /// already corrected is skipped.
    static func add(_ bars: [String: Double], logs: [ExercisePerformanceLog], entries: [ExerciseWeightEntry]) throws -> Change {
        let corrected = Set(logs.filter { $0.addedBarLbs > 0 }.map(\.canonicalExerciseKey))
            .union(entries.filter { $0.addedBarLbs > 0 }.map(\.canonicalExerciseKey))
        func bar(_ key: String) -> Double? {
            guard let bar = bars[key], bar > 0, !corrected.contains(key) else { return nil }
            return bar
        }
        let ownLogs = logs.filter { bar($0.canonicalExerciseKey) != nil && hasAnySets($0) }
        guard ownLogs.allSatisfy({ isReadable($0) }) else { throw Failure.unreadableLog }

        var change = Change()
        for log in ownLogs {
            guard let bar = bar(log.canonicalExerciseKey) else { continue }
            let before = Change.LogState(log)
            shift(log, by: bar)
            change.logs.append((log, before, Change.LogState(log)))
        }
        for entry in entries {
            guard let bar = bar(entry.canonicalExerciseKey) else { continue }
            let before = Change.EntryState(entry), hadBest = entry.hasBestRecord
            entry.weightLbs += bar
            if hadBest { entry.bestWeightLbs += bar }
            entry.addedBarLbs += bar
            change.entries.append((entry, before, Change.EntryState(entry)))
        }
        return change
    }

    /// Puts back exactly what `add` replaced, or throws and changes nothing if any of it has moved.
    static func undo(_ change: Change) throws {
        guard change.logs.allSatisfy({ Change.LogState($0.log) == $0.after }),
              change.entries.allSatisfy({ Change.EntryState($0.entry) == $0.after }) else { throw Failure.changedSince }
        for item in change.logs {
            item.log.setLogsJSON = item.before.sets
            item.log.warmupSetsJSON = item.before.warmups
            item.log.weightLbs = item.before.weight
            item.log.addedBarLbs = item.before.marker
        }
        for item in change.entries {
            item.entry.weightLbs = item.before.weight
            item.entry.bestWeightLbs = item.before.best
            item.entry.addedBarLbs = item.before.marker
        }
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
