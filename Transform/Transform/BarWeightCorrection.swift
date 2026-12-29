import Foundation

/// Adds the bar to barbell weights that were logged as plates only.
///
/// The app reads a barbell weight as the total: equipment steps, the 10% rule for big jumps and every
/// load estimate are shares of it. The owner logged plates only until 2026-12-29 and asked for his
/// past logs to be adjusted. Nothing here runs by itself: Settings lists the lifts and he picks which
/// ones and the bar's weight.
///
/// Every corrected record carries `addedBarLbs`, so a bar cannot be added twice, the change can be
/// undone, and an older backup is still recognised as the same workout (`DataBackupManager`).
/// Pinned by BarWeightCorrectionTests.
@MainActor
enum BarWeightCorrection {
    enum State: Equatable {
        /// Logged weights have not been corrected.
        case platesOnly
        /// Corrected, and nothing has been logged since, so it can be undone exactly.
        case corrected(barLbs: Double)
        /// Corrected, with newer sessions logged as totals. Nothing left to do.
        case settled(barLbs: Double)
    }

    struct Lift: Identifiable, Equatable {
        let key: String
        let name: String
        let sessions: Int
        let lastWeightLbs: Double
        let state: State
        var id: String { key }
    }

    enum Failure: Error { case unreadableLog }

    /// A straight bar weighs 45 lb in almost every gym. EZ, trap and Smith bars vary too much to
    /// switch on by default; their number is only a starting point.
    static func usualBar(for name: String) -> (lbs: Double, isStandard: Bool) {
        let lowered = name.lowercased()
        if lowered.contains("smith") { return (20, false) }
        if lowered.contains("ez") { return (20, false) }
        if lowered.contains("trap") { return (55, false) }
        return (45, true)
    }

    private static func isWork(_ log: ExercisePerformanceLog) -> Bool {
        !log.setLogsJSON.isEmpty || !log.warmupSetsJSON.isEmpty || log.weightLbs > 0
    }

    static func lifts(logs: [ExercisePerformanceLog], entries: [ExerciseWeightEntry]) -> [Lift] {
        let logsByKey = Dictionary(grouping: logs.filter { isWork($0) }, by: \.canonicalExerciseKey)
        let entryByKey = Dictionary(entries.map { ($0.canonicalExerciseKey, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(logsByKey.keys).union(entryByKey.keys).compactMap { key -> Lift? in
            let own = logsByKey[key] ?? []
            guard let name = entryByKey[key]?.exerciseName ?? own.first?.exerciseName,
                  WorkoutProgressionEngine.isBarbellLift(name) else { return nil }
            let bar = max(own.map(\.addedBarLbs).max() ?? 0, entryByKey[key]?.addedBarLbs ?? 0)
            let state: State = bar <= 0 ? .platesOnly
                : (own.allSatisfy { $0.addedBarLbs > 0 } ? .corrected(barLbs: bar) : .settled(barLbs: bar))
            let last = entryByKey[key]?.weightLbs ?? own.max { $0.loggedAt < $1.loggedAt }?.weightLbs ?? 0
            return Lift(key: key, name: name, sessions: own.count, lastWeightLbs: last, state: state)
        }.sorted { $0.name < $1.name }
    }

    /// Adds `barLbs` to every set, warm-up, last and best weight of one lift. All or nothing: a log
    /// whose sets cannot be read stops the change before anything is written.
    static func add(_ barLbs: Double, toLift key: String, logs: [ExercisePerformanceLog], entries: [ExerciseWeightEntry]) throws {
        let own = logs.filter { $0.canonicalExerciseKey == key && isWork($0) }
        let summaries = entries.filter { $0.canonicalExerciseKey == key }
        guard barLbs > 0, own.allSatisfy({ $0.addedBarLbs == 0 }), summaries.allSatisfy({ $0.addedBarLbs == 0 }) else { return }
        try shift(own, by: barLbs, marker: barLbs)
        for entry in summaries { shift(entry, by: barLbs, marker: barLbs) }
    }

    /// Takes the bar back off. Only for a lift with nothing logged since the correction.
    static func undo(lift key: String, logs: [ExercisePerformanceLog], entries: [ExerciseWeightEntry]) throws {
        let own = logs.filter { $0.canonicalExerciseKey == key && isWork($0) }
        guard own.allSatisfy({ $0.addedBarLbs > 0 }) else { return }
        for (bar, group) in Dictionary(grouping: own, by: \.addedBarLbs) { try shift(group, by: -bar, marker: 0) }
        for entry in entries where entry.canonicalExerciseKey == key && entry.addedBarLbs > 0 {
            shift(entry, by: -entry.addedBarLbs, marker: 0)
        }
    }

    /// An older backup holds plates-only copies. A workout it brings back for a lift already
    /// corrected on this phone gets the same bar.
    static func correctRestored(_ log: ExercisePerformanceLog, barLbs: Double) {
        guard barLbs > 0, log.addedBarLbs == 0, isWork(log) else { return }
        try? shift([log], by: barLbs, marker: barLbs)
    }

    private static func shift(_ logs: [ExercisePerformanceLog], by change: Double, marker: Double) throws {
        func moved(_ sets: [SetLogEntry]) -> [SetLogEntry] {
            sets.map { set in
                var copy = set
                copy.weightLbs = max(0, set.weightLbs + change)
                return copy
            }
        }
        // `decodedSetLogs` returns [] for text it cannot read, and writing that back would erase the
        // workout. Read everything before changing anything.
        let read = logs.map { (log: $0, sets: $0.decodedSetLogs, warmups: $0.decodedWarmupSets) }
        guard read.allSatisfy({ ($0.log.setLogsJSON.isEmpty || !$0.sets.isEmpty)
            && ($0.log.warmupSetsJSON.isEmpty || !$0.warmups.isEmpty) }) else { throw Failure.unreadableLog }
        for item in read {
            if !item.sets.isEmpty { item.log.setLogsJSON = ExercisePerformanceLog.encodeSetLogs(moved(item.sets)) }
            if !item.warmups.isEmpty { item.log.warmupSetsJSON = ExercisePerformanceLog.encodeSetLogs(moved(item.warmups)) }
            item.log.weightLbs = max(0, item.log.weightLbs + change)
            item.log.addedBarLbs = marker
        }
    }

    private static func shift(_ entry: ExerciseWeightEntry, by change: Double, marker: Double) {
        let hadBest = entry.hasBestRecord
        entry.weightLbs = max(0, entry.weightLbs + change)
        if hadBest { entry.bestWeightLbs = max(0, entry.bestWeightLbs + change) }
        entry.addedBarLbs = marker
    }
}
