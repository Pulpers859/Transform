import Foundation

// Three cases where "carry on from last time" is the wrong advice (council review 2026-12-31): after a
// break, when a weight was never realistic, and when reps have stopped moving. Thresholds come from
// the exercise-evidence consult of 2027-01-01; the directions are supported by studies, the exact
// numbers are judgement (EvidenceProfile.md, PROG-005 to PROG-007). Pinned by LoadGuardTests.

/// Coming back after time away.
enum TrainingBreak {
    struct Advice: Equatable {
        let weeks: Int
        /// True when nothing at all was logged; false when only this lift was rotated out.
        let stoppedTraining: Bool
        /// Share of the old weight to take off. 0 means repeat the old weight before adding.
        let cut: Double
    }

    /// Each training day once, oldest first. Every log counts, deload sessions included.
    static func days(of dates: some Sequence<Date>) -> [Date] {
        Set(dates.map { Calendar.current.startOfDay(for: $0) }).sorted()
    }

    /// nil when last time's numbers can simply be built on.
    ///
    /// A break is the longest stretch without any logged training since this lift was last done, if it
    /// ended within the last 8 weeks. So every lift of the first weeks back is covered, not only the
    /// first one logged, and a break long since trained past is not.
    static func advice(lastDone: Date, trainingDays: [Date], now: Date, isOlderAdult: Bool = false) -> Advice? {
        func weeks(from start: Date, to end: Date) -> Int {
            max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: start),
                                                   to: Calendar.current.startOfDay(for: end)).day ?? 0) / 7
        }
        let sinceLift = weeks(from: lastDone, to: now)
        guard sinceLift >= 3 else { return nil }

        let start = Calendar.current.startOfDay(for: lastDone), today = Calendar.current.startOfDay(for: now)
        let points = [start] + trainingDays.filter { $0 > start && $0 < today } + [today]
        let off = zip(points, points.dropFirst())
            .filter { weeks(from: $1, to: now) <= 8 }
            .map { weeks(from: $0, to: $1) }.max() ?? 0

        let stopped = cut(weeksOff: off, isOlderAdult: isOlderAdult).map { Advice(weeks: off, stoppedTraining: true, cut: $0) }
        // The same muscles kept training, so strength is mostly kept: hold, and ease in after half a year.
        let rotated = sinceLift >= 8 ? Advice(weeks: sinceLift, stoppedTraining: false, cut: sinceLift >= 26 ? 0.10 : 0) : nil
        guard let stopped else { return rotated }
        return (rotated?.cut ?? 0) > stopped.cut ? rotated : stopped
    }

    private static func cut(weeksOff: Int, isOlderAdult: Bool) -> Double? {
        let cuts = [0, 0.05, 0.10, 0.15, 0.20, 0.30]
        let row: Int
        switch weeksOff {
        case ..<3: return nil
        case 3: row = 0
        case 4...5: row = 1
        case 6...8: row = 2
        case 9...12: row = 3
        case 13...26: row = 4
        default: row = 5
        }
        // Older adults lose strength faster when they stop, so they start one row lighter.
        return cuts[min(row + (isOlderAdult ? 1 : 0), cuts.count - 1)]
    }

    /// The lighter weight, rounded down to one the equipment makes. nil when the step down would
    /// overshoot by more than a tenth (15 lb dumbbells to 10): easier sets do that job instead.
    static func startingLoad(from weight: Double, cut: Double, exerciseName: String) -> Double? {
        let step = WorkoutProgressionEngine.incrementLbs(forExerciseName: exerciseName)
        let load = (weight * (1 - cut) / step + 0.0001).rounded(.down) * step
        guard cut > 0, load >= step, load < weight, load >= weight * (0.9 - cut) - 0.0001 else { return nil }
        return load
    }

    /// True both on the first day back and weeks later, when a lift comes round again.
    private static func opening(_ advice: Advice) -> String {
        advice.stoppedTraining
            ? "You had \(advice.weeks) weeks without logged training since you last did this."
            : "Last done \(advice.weeks) weeks ago."
    }

    static func cue(_ advice: Advice, weight: Double, load: Double?) -> String {
        let lead = opening(advice)
        if WorkoutProgressionEngine.isBodyweightEquivalent(weight) {
            return advice.cut == 0 ? "\(lead) Match last time before making it harder"
                : "\(lead) Do fewer reps than last time and stop 3 to 4 short of your limit"
        }
        if advice.cut == 0 { return "\(lead) Repeat \(formatWeight(weight)) lb before adding weight" }
        guard let load else { return "\(lead) Keep \(formatWeight(weight)) lb but stop 3 to 4 reps short of your limit" }
        return "\(lead) Start at \(formatWeight(load)) lb instead of \(formatWeight(weight)) and stop 3 to 4 reps short of your limit"
    }

    /// On an assistance machine, lighter means MORE help.
    static func assistedCue(_ advice: Advice, assistLbs: Double) -> String {
        let lead = opening(advice)
        return advice.cut == 0
            ? "\(lead) Start at \(formatWeight(assistLbs)) lb assistance again before using less"
            : "\(lead) Use a bit more help than \(formatWeight(assistLbs)) lb and stop 3 to 4 reps short of your limit"
    }
}

extension WorkoutProgressionEngine {
    /// The weight to use when this one was far too heavy and the lifter has never shown otherwise.
    ///
    /// Holding is right after one bad day at a proven weight. A first guess of 95 that got 4, 3 and 2
    /// reps is not a bad day, and 5% steps down took weeks to reach a usable weight. Off when this
    /// weight or a heavier one ever reached the bottom of the range, when the best set missed by only
    /// one rep, and when an old log has no sets to check.
    ///
    /// A lighter weight that landed inside the range today is used as it stands. One done for the top of
    /// the range or more was easy, so it is only a minimum (185 x 4, then 95 x 20, does not mean 95).
    /// Otherwise the number comes from the best set (`WorkoutLoadTranslation`), at most 30% down or one
    /// equipment step, and never under a weight that reached the range before.
    static func loadAfterFarMiss(_ analysis: WorkingSetAnalysis, history: [WorkoutPerformanceLogSnapshot],
                                 repRange: RepRange, prescribedSets: Int?, targetRIR: Int?,
                                 exerciseName: String) -> Double? {
        guard let weight = analysis.workingWeight, !isBodyweightEquivalent(weight),
              !isBodyweightBasedMovement(exerciseName),
              let best = analysis.workingSets.max(by: { $0.reps < $1.reps }),
              best.reps <= repRange.low - 2 else { return nil }
        let tolerance = max(0.5, weight * 0.02)
        let lighter = analysis.backOffSets.filter { $0.reps >= repRange.low }
        var proven = lighter.map(\.weightLbs).max() ?? 0
        let corrected = lighter.contains { $0.weightLbs == proven && $0.reps < repRange.high }
        for session in history {
            guard !session.setLogs.isEmpty else { return nil }
            for set in session.setLogs where set.assistLbs == nil && set.repsCompleted >= repRange.low {
                guard set.weightLbs < weight - tolerance else { return nil }
                proven = max(proven, set.weightLbs)
            }
        }
        if corrected { return proven }

        let step = incrementLbs(forExerciseName: exerciseName)
        guard let estimate = WorkoutLoadTranslation.translate(
            reference: .init(loadLbs: weight, repsAchieved: best.reps, reserveReps: best.rir ?? 0, hitPrescribedCeiling: false),
            target: .init(sets: prescribedSets ?? max(1, analysis.workingSets.count), repFloor: repRange.low,
                          targetRIR: Double(targetRIR ?? 2)),
            incrementLbs: step) else { return nil }
        let lowest = min((weight * 0.7 / step - 0.0001).rounded(.up) * step, reducedLoad(from: weight, exerciseName: exerciseName))
        let load = max(estimate.recommendedLoadLbs, lowest, proven)
        return load < weight - 0.001 ? load : nil
    }

    /// How many sessions have passed at this weight without beating an earlier one; nil under 4, because
    /// reps swing by about one a set from week to week.
    ///
    /// Reps are added over the newest session's set count, plus reps in reserve when every set has them,
    /// so the same reps with more left counts as progress. Sessions with fewer sets are passed over: one
    /// stopped early would leave only first sets to compare. Blocks do not end the run (deload sessions
    /// are already out of the history). Any other weight does, so that the app's own 250 to 255 step is
    /// progress, and so do another rep range, an assisted session, and 3 weeks away.
    static func sessionsWithoutProgress(_ history: [WorkoutPerformanceLogSnapshot], workingWeight: Double,
                                        repRange: RepRange) -> Int? {
        var run: [[WorkingSetAnalysis.AnalyzedSet]] = []
        var newer: Date?
        for session in history.sorted(by: { $0.loggedAt > $1.loggedAt }) where !session.setLogs.isEmpty {
            let analysis = WorkingSetAnalysis.analyze(session.setLogs)
            guard let weight = analysis.workingWeight, !analysis.workingSets.isEmpty,
                  abs(weight - workingWeight) <= 0.5, session.setLogs.allSatisfy({ $0.assistLbs == nil }),
                  (RepRange.parse(session.prescribedReps) ?? repRange) == repRange,
                  newer.map({ $0.timeIntervalSince(session.loggedAt) < 21 * 86_400 }) ?? true else { break }
            newer = session.loggedAt
            if let newest = run.first, analysis.workingSets.count < newest.count { continue }
            run.append(analysis.workingSets.sorted { $0.setNumber < $1.setNumber })
        }
        guard run.count >= 5, let count = run.first?.count else { return nil }
        let compared = run.map { $0.prefix(count) }
        let usesEffort = compared.allSatisfy { $0.allSatisfy { $0.rir != nil } }
        let scores = compared.map { sets in
            sets.reduce(0.0) { $0 + Double($1.reps) + (usesEffort ? min($1.rir ?? 0, mostCreditedRIR) : 0) }
        }
        guard let best = scores.max(), let bestSession = scores.lastIndex(where: { $0 >= best - 0.001 }),
              bestSession >= 4 else { return nil }
        return bestSession
    }

    static func plateauCue(sessions: Int, weight: Double, isLosingFat: Bool) -> String {
        let at = isBodyweightEquivalent(weight) ? "at bodyweight" : "at \(formatWeight(weight)) lb"
        if isLosingFat { return "No new reps in the last \(sessions) sessions \(at). Holding steady while losing fat is a good result" }
        return sessions < 8
            ? "No new reps in the last \(sessions) sessions \(at). Rest a minute longer and push the last set until only 1 rep is left"
            : "No new reps in the last \(sessions) sessions \(at). Time for a change: try a similar lift with Options, Replace exercise"
    }
}
