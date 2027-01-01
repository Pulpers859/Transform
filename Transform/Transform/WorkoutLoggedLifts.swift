import Foundation

/// What the lifter actually did on each lift, and the rep range the app keeps because of it.
///
/// Until 2026-12-28 generation told the AI about the ten most recently logged lifts only, about two
/// sessions out of a week of up to 31 different lifts. The AI also wrote every rep range, and any
/// change of range re-derives the load (`WorkoutLoadTranslation.shouldTranslate`), so a lifter who
/// beat 8-12 could be told to go lighter because the AI wrote 10-14. A five-member council voted 5-0
/// for the app keeping the range (EvidenceProfile PROG-001, PROG-003).
///
/// The range is decided ONCE, on `PreSelectedExercise.repRange`. The prompt's menu line, the stamp
/// over the AI's answer and the procedural fallback all read that value.
/// Pinned by LoggedLiftTests.

/// Everything the deterministic verdict engine needs, derived once per generation.
struct WorkoutProgressionLookup {
    /// Deload sessions already dropped (`WorkoutProgressionEngine.progressionHistory`).
    let snapshots: [WorkoutPerformanceLogSnapshot]
    /// The range each lift's newest non-deload session was prescribed; an old log that did not
    /// record one falls back to the newest program that ran the lift.
    let repRangesByKey: [String: RepRange]
    /// Set count the graded session was prescribed, from the same session as the range.
    let prescribedSetsByKey: [String: Int]
    /// The program week being generated, so the effort check counts only this block's
    /// sessions (`WorkoutProgressionEngine.currentBlockSessions`).
    var targetWeek: Int? = nil
    /// What the previous week's session ratings say (`WorkoutEffortGovernance`
    /// `signal(governingWeek:)`); "protect recovery" holds every weight suggestion for this
    /// one week, the same rule the day cards apply.
    var sessionRatings: WorkoutEffortGovernance.Signal = .neutral
    /// Display names, for lifts with a log but no summary entry.
    var namesByKey: [String: String] = [:]
    /// Every day with a log, deload sessions included (`TrainingBreak`).
    var trainingDays: [Date] = []
}

extension WorkoutProgressionLookup {
    /// `programs` newest first, archived ones included.
    ///
    /// The range comes from the session the exercise card grades (`SetLoggingService.previousLog`):
    /// the newest non-deload one with sets. That is what makes the kept range stop the card from
    /// re-deriving the load. Pinned by LoggedLiftTests.
    init(performanceLogs: [ExercisePerformanceLog], programs: [WorkoutProgram], targetWeek: Int?,
         sessionRatings: WorkoutEffortGovernance.Signal) {
        // `decodedSetLogs` runs a full JSON decode on every access, so it is read once here.
        let snapshots = WorkoutProgressionEngine.progressionHistory(performanceLogs.map {
            WorkoutPerformanceLogSnapshot(
                canonicalExerciseKey: $0.canonicalExerciseKey,
                loggedAt: $0.loggedAt,
                setLogs: $0.decodedSetLogs,
                prescribedReps: $0.prescribedReps,
                prescribedSets: $0.prescribedSets,
                prescribedTargetRIR: $0.recordedTargetRIR,
                workoutDayNumber: $0.workoutDayNumber
            )
        })

        // What each lift was ACTUALLY prescribed on the graded session wins. Only the newest
        // session with sets gets a vote: one that recorded nothing falls through to the program
        // scan rather than borrowing an older session's range.
        var ranges: [String: RepRange] = [:]
        var sets: [String: Int] = [:]
        var decided: Set<String> = []
        for snapshot in snapshots.sorted(by: { $0.loggedAt > $1.loggedAt }) where !snapshot.setLogs.isEmpty {
            let key = snapshot.canonicalExerciseKey
            guard decided.insert(key).inserted else { continue }
            if let range = RepRange.parse(snapshot.prescribedReps) { ranges[key] = range }
            if snapshot.prescribedSets > 0 { sets[key] = snapshot.prescribedSets }
        }
        for exercise in programs.flatMap(\.sortedDays).flatMap(\.sortedExercises) {
            let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
            guard ranges[key] == nil, let range = RepRange.parse(exercise.reps) else { continue }
            ranges[key] = range
        }
        self.init(snapshots: snapshots, repRangesByKey: ranges, prescribedSetsByKey: sets,
                  targetWeek: targetWeek, sessionRatings: sessionRatings,
                  namesByKey: Dictionary(performanceLogs.map { ($0.canonicalExerciseKey, $0.exerciseName) },
                                         uniquingKeysWith: { first, _ in first }),
                  trainingDays: TrainingBreak.days(of: performanceLogs.map(\.loggedAt)))
    }
}

extension ClaudeService {
    struct LoggedLift {
        let canonicalKey: String
        /// The range the lift was last trained at; nil when none was a plain rep range.
        let lastRange: RepRange?
        /// "3 days ago, 22.5 lb x 11/10/9, RIR 2; beat the target". Facts, never an instruction.
        let facts: String
        /// nil for assisted sets, in a deload week, and after a break (`TrainingBreak`), where the card
        /// gives no "add load" either.
        let verdict: ExerciseProgressionVerdict?
    }

    /// The Last/Best summary of one lift, as a plain value: nothing here can be saved.
    private struct LiftSummary {
        let key: String
        let exerciseName: String
        let loggedAt: Date
        let weightLbs: Double
        let repsCompleted: Int?
        /// The newest session of any kind, assisted ones included.
        var newest: Date
    }

    /// One record per logged lift, newest first. `entries` must be newest first.
    ///
    /// A session done entirely on an assistance machine writes a log but no summary entry
    /// (`AssistedProgression.summarySets`), so lifts are found from both.
    func loggedLifts(from entries: [ExerciseWeightEntry], lookup: WorkoutProgressionLookup, now: Date = .now) -> [LoggedLift] {
        let byKey = Dictionary(grouping: lookup.snapshots, by: \.canonicalExerciseKey)
        var summaries: [String: LiftSummary] = [:]
        for entry in entries where summaries[entry.canonicalExerciseKey] == nil {
            summaries[entry.canonicalExerciseKey] = LiftSummary(
                key: entry.canonicalExerciseKey, exerciseName: entry.exerciseName, loggedAt: entry.loggedAt,
                weightLbs: entry.weightLbs, repsCompleted: entry.repsCompleted,
                newest: entry.loggedAt)
        }
        for (key, name) in lookup.namesByKey {
            guard let newest = byKey[key]?.map(\.loggedAt).max() else { continue }
            var summary = summaries[key] ?? LiftSummary(
                key: key, exerciseName: name, loggedAt: newest, weightLbs: 0, repsCompleted: nil, newest: newest)
            summary.newest = max(summary.newest, newest)
            summaries[key] = summary
        }
        let ordered = summaries.values.sorted { $0.newest != $1.newest ? $0.newest > $1.newest : $0.key < $1.key }
        return ordered.compactMap { entry -> LoggedLift? in
            let key = entry.key
            let snapshots = byKey[key] ?? []
            // Same session `latestUsableSetLogs` picks, so the date belongs to the sets shown.
            let session = snapshots.filter { !$0.setLogs.isEmpty }.max { $0.loggedAt < $1.loggedAt }
            let isAssisted = session.map { AssistedProgression.workingSets($0.setLogs) != nil } ?? false
            guard session != nil || entry.repsCompleted != nil || entry.weightLbs > 0 else { return nil }

            let range = lookup.repRangesByKey[key]
            let lastDone = isAssisted ? (session?.loggedAt ?? entry.loggedAt) : entry.loggedAt
            let breakAdvice = TrainingBreak.advice(lastDone: lastDone, trainingDays: lookup.trainingDays, now: now)
            let isDeload = lookup.targetWeek.map { MesocyclePhase.isDeloadWeek($0) } ?? false
            var verdict: ExerciseProgressionVerdict?
            var farMiss = false
            if let range, entry.weightLbs > 0, !isAssisted, breakAdvice == nil, !isDeload,
               let decision = progressionDecision(for: entry, range: range, snapshots: snapshots, lookup: lookup) {
                verdict = ExerciseProgressionVerdict(
                    canonicalKey: key, exerciseName: entry.exerciseName, kind: decision.kind,
                    weightLbs: decision.workingWeight, previousRepRange: range)
                farMiss = decision.farMissLoad != nil
            }

            var facts = Self.ageText(from: session?.loggedAt ?? entry.loggedAt, to: now) + ", "
                + Self.resultText(entry: entry, sets: session?.setLogs ?? [])
            if let verdict { facts += "; " + Self.statusText(verdict.kind, farMiss: farMiss) }
            if let breakAdvice, breakAdvice.cut > 0 || !breakAdvice.stoppedTraining { facts += "; back after a long break" }
            return LoggedLift(canonicalKey: key, lastRange: range, facts: facts, verdict: verdict)
        }
    }

    /// The same decision the exercise card shows, from the same helpers.
    private func progressionDecision(for entry: LiftSummary, range: RepRange,
                                     snapshots: [WorkoutPerformanceLogSnapshot],
                                     lookup: WorkoutProgressionLookup) -> WorkoutProgressionDecision? {
        let key = entry.key
        let graded = snapshots.filter { !$0.setLogs.isEmpty }.max { $0.loggedAt < $1.loggedAt }
        let sets = WorkoutProgressionEngine.latestUsableSetLogs(for: key, from: snapshots)
        let analysis = WorkingSetAnalysis.analyze(sets)
        // Off for a deload session, as on the card.
        let targetRIR = graded.flatMap { MesocyclePhase.isDeloadSession(workoutDayNumber: $0.workoutDayNumber) ? nil : $0.prescribedTargetRIR }
        let streak = analysis.workingWeight.map {
            WorkoutProgressionEngine.belowFloorStreak(
                for: key, from: snapshots, workingWeight: $0, repFloor: range.low)
        } ?? 0
        return WorkoutProgressionEngine.evaluate(
            latestSetLogs: sets,
            summaryWeight: entry.weightLbs,
            summaryReps: entry.repsCompleted,
            repRange: range,
            effortSignal: WorkoutEffortGovernance.mergedEffortSignal(
                WorkoutProgressionEngine.effortSignal(for: key, from: snapshots, currentWeek: lookup.targetWeek),
                sessionRatings: lookup.sessionRatings),
            belowFloorStreak: streak,
            prescribedSets: lookup.prescribedSetsByKey[key],
            exerciseName: entry.exerciseName,
            targetRIR: targetRIR,
            farMissLoad: WorkoutProgressionEngine.loadAfterFarMiss(
                analysis, history: snapshots, repRange: range, prescribedSets: lookup.prescribedSetsByKey[key],
                targetRIR: targetRIR, exerciseName: entry.exerciseName)
        )
    }

    private static func ageText(from date: Date, to now: Date) -> String {
        let calendar = Calendar.current
        let days = max(0, calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0)
        switch days {
        case 0: return "today"
        case 1: return "yesterday"
        case ..<14: return "\(days) days ago"
        default: return "\(days / 7) weeks ago"
        }
    }

    private static func resultText(entry: LiftSummary, sets: [SetLogEntry]) -> String {
        if let assisted = AssistedProgression.workingSets(sets) {
            return "assisted (\(formatWeight(assisted.assist)) lb of help) x "
                + assisted.sets.map { String($0.repsCompleted) }.joined(separator: "/")
        }
        let analysis = WorkingSetAnalysis.analyze(sets)
        let weight = analysis.workingWeight ?? entry.weightLbs
        let load: String
        if WorkoutProgressionEngine.isBodyweightEquivalent(weight) {
            load = "bodyweight"
        } else if WorkoutProgressionEngine.isBodyweightBasedMovement(entry.exerciseName) {
            load = "bodyweight + \(formatWeight(weight)) lb"
        } else {
            load = "\(formatWeight(weight)) lb"
        }
        guard !analysis.workingSets.isEmpty else {
            return entry.repsCompleted.map { "\(load) x \($0)" } ?? load
        }
        let reps = analysis.workingSets.map { String($0.reps) }.joined(separator: "/")
        let rir = analysis.workingSets.compactMap(\.rir).min().map { ", RIR \(formatWeight($0))" } ?? ""
        return "\(load) x \(reps)\(rir)"
    }

    private static func statusText(_ kind: ProgressionVerdictKind, farMiss: Bool) -> String {
        switch kind {
        case .addLoad: return "beat the target"
        case .addRepsInRange: return "inside the target"
        case .holdBelowRange: return "fell short of the target"
        case .reduceLoad: return farMiss ? "the weight was far too heavy for the target" : "stuck short of the target for several sessions"
        case .holdForRecovery: return "recovery is low after hard or painful sessions"
        }
    }

    /// Puts each lift's history and rep range on its menu slot.
    ///
    /// A lift with a logged rep range keeps it, on every day it appears and across blocks. In week 1
    /// a single number ("10", where one missed rep is a miss) or a range more than one band from the
    /// lift's usual one goes back to the usual range, so one odd choice cannot last forever. New lifts and carries have no locked range; the AI picks those.
    func lockingRepRanges(in menus: [[PreSelectedExercise]], lifts: [LoggedLift], weekNumber: Int) -> [[PreSelectedExercise]] {
        let byKey = Dictionary(lifts.map { ($0.canonicalKey, $0) }, uniquingKeysWith: { first, _ in first })
        return menus.map { menu in
            menu.map { slot in
                guard let lift = byKey[ExerciseWeightEntry.canonicalLookupKey(slot.exerciseName)] else { return slot }
                var locked = slot
                locked.lastResult = lift.facts
                guard var range = lift.lastRange, slot.movementPattern != "Carry" else { return locked }
                let usual = proceduralRepRange(for: weekNumber, exerciseName: slot.exerciseName, muscleTarget: slot.muscleTarget)
                if weekNumber == 1, let usualRange = RepRange.parse(usual),
                   range.low == range.high || WorkoutLoadTranslation.bandJump(from: range, to: usualRange) > 1 {
                    range = usualRange
                }
                locked.repRange = range.low == range.high ? "\(range.low)" : "\(range.low)-\(range.high)"
                return locked
            }
        }
    }

    /// Verdicts for the note check, for lifts in this week, newest first.
    ///
    /// Still at most ten, on purpose: the check guesses from wording, and a wrong guess shows the
    /// lifter a warning. The range check that shares the list cannot fire on a locked lift, because
    /// the app stamps the range.
    func progressionVerdicts(for menus: [[PreSelectedExercise]], lifts: [LoggedLift]) -> [ExerciseProgressionVerdict] {
        var rangeByKey: [String: RepRange] = [:]
        var inWeek = Set<String>()
        for slot in menus.joined() {
            let key = ExerciseWeightEntry.canonicalLookupKey(slot.exerciseName)
            inWeek.insert(key)
            if let range = slot.repRange.flatMap({ RepRange.parse($0) }) { rangeByKey[key] = range }
        }
        return Array(lifts.compactMap { lift -> ExerciseProgressionVerdict? in
            guard inWeek.contains(lift.canonicalKey), var verdict = lift.verdict else { return nil }
            verdict.previousRepRange = rangeByKey[lift.canonicalKey] ?? verdict.previousRepRange
            return verdict
        }.prefix(10))
    }

    /// The end of a menu line: the locked range or who picks it, then what was last lifted.
    func menuRepText(for slot: PreSelectedExercise, weekNumber: Int) -> String {
        let range: String
        if let locked = slot.repRange {
            range = "\(locked) reps"
        } else if slot.movementPattern == "Carry" {
            range = "CHOOSE REPS, time or distance"
        } else {
            let usual = proceduralRepRange(for: weekNumber, exerciseName: slot.exerciseName, muscleTarget: slot.muscleTarget)
            range = "CHOOSE REPS (usual \(usual))"
        }
        return range + " | " + (slot.lastResult.map { "last: \($0)" } ?? "new lift")
    }
}
