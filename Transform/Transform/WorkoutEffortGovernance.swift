import Foundation

struct WorkoutSessionFeedbackSnapshot: Equatable {
    let effort: Int
    let stimulus: Int
    let jointPain: Int
    let performanceRawValue: String
}

enum WorkoutEffortGovernance {
    enum Signal: Equatable {
        case protectRecovery
        case progressionHeadroom
        case neutral
    }

    static func signal(
        from feedback: [WorkoutSessionFeedbackSnapshot],
        lookback: Int = 3
    ) -> Signal {
        // One severe-pain session is enough, wherever it falls in the week: two easy sessions
        // after a 5/5 say nothing about the joint that hurt (council review 2026-12-27).
        if hasSeverePain(feedback) { return .protectRecovery }

        let recent = Array(feedback.suffix(max(1, lookback)))
        guard recent.count >= 2 else { return .neutral }

        let recoveryFlags = recent.filter { snapshot in
            snapshot.jointPain >= 3
                || snapshot.performanceRawValue.caseInsensitiveCompare("Worse") == .orderedSame
                || snapshot.effort >= 5
        }.count
        if recoveryFlags >= 2 {
            return .protectRecovery
        }

        let headroomFlags = recent.filter { snapshot in
            snapshot.effort <= 3
                && snapshot.jointPain <= 1
                && snapshot.performanceRawValue.caseInsensitiveCompare("Worse") != .orderedSame
        }.count
        if headroomFlags >= 2, !hasNotablePain(feedback) {
            return .progressionHeadroom
        }

        return .neutral
    }

    /// The AI's governance sentence for a week of ratings (exercise-evidence consult
    /// 2026-11-24, round 3). It must agree with what the app does to loads: a week that is hard
    /// on effort alone does NOT hold weights (`signal(governingWeek:)`, pick c), so telling the
    /// AI "hold load progression" there contradicted the app's own "increase load" verdicts in
    /// the same request. Pinned by SessionRatingHoldTests.
    static func guidance(forWeek feedback: [WorkoutSessionFeedbackSnapshot]) -> String {
        if holdsWeights(feedback) { return guidance(for: .protectRecovery) }
        if signal(from: feedback) == .protectRecovery {
            // A week with SOME pain or "Worse" reports, but too few to hold loads, must not be
            // described as pain-free (consult check, round 3).
            let anyFlag = hasNotablePain(feedback) || feedback.suffix(3).contains {
                $0.performanceRawValue.caseInsensitiveCompare("Worse") == .orderedSame
            }
            return anyFlag
                ? "Governance signal: hard sessions, but too few pain or performance-drop reports to pause load progression. The app still sets every weight; keep every set at its prescribed reps in reserve and do not push sets closer to failure."
                : "Governance signal: hard sessions without pain or a performance drop. The app still sets every weight; keep every set at its prescribed reps in reserve and do not push sets closer to failure."
        }
        if hasNotablePain(feedback) {
            return "Governance signal: neutral, with joint pain reported in at least one session. The app still sets every weight; do not describe the week as pain-free or push sets closer to failure."
        }
        return guidance(for: signal(from: feedback))
    }

    /// Joint pain (0 none, 5 severe) at or above this in ANY session of the week holds the next
    /// week's weights. Exercise-evidence consult 2026-12-27, low-moderate confidence: rehab trials
    /// that let people train through pain allowed roughly half of a 0-10 scale (Smith 2017), and 4
    /// of 5 is clearly past it. Holding costs at most one weight step.
    static let severePain = 4
    /// At or above this the week is not praised and the pain is named, without holding weights.
    static let notablePain = 3

    static func hasSeverePain(_ feedback: [WorkoutSessionFeedbackSnapshot]) -> Bool {
        feedback.contains { $0.jointPain >= severePain }
    }

    static func hasNotablePain(_ feedback: [WorkoutSessionFeedbackSnapshot]) -> Bool {
        feedback.contains { $0.jointPain >= notablePain }
    }

    /// The weight-hold rule: any session with severe joint pain, or 2 of the last 3 with joint
    /// pain >= 3 or a "Worse" performance.
    static func holdsWeights(_ feedback: [WorkoutSessionFeedbackSnapshot]) -> Bool {
        if hasSeverePain(feedback) { return true }
        let recent = feedback.suffix(3)
        let flags = recent.filter {
            $0.jointPain >= 3 || $0.performanceRawValue.caseInsensitiveCompare("Worse") == .orderedSame
        }.count
        return recent.count >= 2 && flags >= 2
    }

    static func guidance(for signal: Signal) -> String {
        switch signal {
        case .protectRecovery:
            // No longer asks the AI to cut a set (consult round 3): the menu-locked prompt forbids
            // changing set counts (WorkoutGeneratorService+Requests.swift), and obeying this
            // tripped the menu check and cost a second paid call.
            return "Governance signal: protect recovery. The app is holding load progression this week; keep compounds inside the prescribed effort cap. This is a conservative session-level signal, not a diagnosis."
        case .progressionHeadroom:
            return "Governance signal: progression headroom. Keep the double-progression ladder: add reps before load, and add load only when all working sets meet the rep ceiling."
        case .neutral:
            return "Governance signal: neutral. Use actual per-set performance and the prescribed rep range as the primary progression evidence."
        }
    }

    // MARK: - Session ratings and weight suggestions (council review 2026-11-23)
    //
    // The session card promised "Next week holds load steady" after a painful or tough week, but
    // nothing behind it did: the weight suggestion read only the exercise's own logged reps in
    // reserve. Exercise-evidence consult (2026-11-23), option (a): a week whose ratings say
    // "protect recovery" holds the NEXT week's weight suggestions, on every exercise (a rating
    // names no body part), for that one week only. Evidence is weak (expert consensus that lifters
    // may back off when fatigued; nothing tests holding on ratings); holding costs at most one
    // weight step, progressing through joint pain risks aggravating it. The repeated-miss rule
    // still wins: a load twice missed comes down. Pinned by SessionRatingHoldTests.

    /// The ratings signal that governs `targetWeek`'s weight suggestions: the previous week's
    /// rated sessions only, in day order (the same sessions the card line describes).
    ///
    /// Protect = `holdsWeights`: any severe-pain session, or 2 of the last 3 with joint pain >= 3
    /// or a "Worse" performance. Effort is NOT a
    /// trigger here (consult 2026-11-24, pick c): effort 5 is what week 3 asks for, and the
    /// reps-based check already holds an exercise trained harder than prescribed. Effort still
    /// reaches the AI through `signal(from:)` / `guidance(for:)`. Headroom is reported as
    /// `signal(from:)` reports it; it changes no weight.
    static func signal(governingWeek targetWeek: Int,
                       rated: [(week: Int, dayNumber: Int, feedback: WorkoutSessionFeedbackSnapshot)]) -> Signal {
        let week = rated.filter { $0.week == targetWeek - 1 }.sorted { $0.dayNumber < $1.dayNumber }.map(\.feedback)
        if holdsWeights(week) { return .protectRecovery }
        return signal(from: week) == .progressionHeadroom ? .progressionHeadroom : .neutral
    }

    /// What the previous block's ratings do to a new block's FIRST week.
    ///
    /// A new block otherwise starts on its own ratings, so a 5/5 in the hard week 3 was followed by
    /// a deload and then "add load" on the same joint. Only severe pain carries over, and only when
    /// it is the latest thing the lifter reported: a later rated week without it releases the hold.
    static func signal(startingBlockAfter rated: [(week: Int, dayNumber: Int, feedback: WorkoutSessionFeedbackSnapshot)]) -> Signal {
        guard let latest = rated.map(\.week).max() else { return .neutral }
        return hasSeverePain(rated.filter { $0.week == latest }.map(\.feedback)) ? .protectRecovery : .neutral
    }

    /// Either source protecting means protect. Neutral and headroom ratings change nothing: the
    /// app already adds reps before weight, so headroom needs no extra rule.
    static func mergedEffortSignal(_ repsSignal: WorkoutExerciseEffortSignal, sessionRatings: Signal) -> WorkoutExerciseEffortSignal {
        sessionRatings == .protectRecovery ? .protectRecovery : repsSignal
    }

    /// Why a weight is being held, for the card's hold line. The logged reps win the wording when
    /// both apply, because they are about this exercise.
    static func holdReason(repsSignal: WorkoutExerciseEffortSignal, sessionRatings: Signal) -> String {
        if repsSignal != .protectRecovery && sessionRatings == .protectRecovery {
            return "your recent session ratings flagged pain or a tough week, so recover before adding"
        }
        return "recent sets were close to failure, so recover before adding"
    }

    /// The card line, only where the NEXT week is an ordinary training week (devil's advocate
    /// 2026-11-24): the week before the deload would promise "weights hold steady" beside a
    /// deload card saying go lighter, and the block's last week is followed by a new program
    /// whose week 1 reads only its own ratings.
    static func cardLine(for signal: Signal, ratedWeek: Int, blockWeeks: Int) -> String? {
        guard ratedWeek + 1 < blockWeeks, !MesocyclePhase.isDeloadWeek(ratedWeek + 1) else { return nil }
        return cardLine(for: signal)
    }

    /// The card line for a rated week, from the week's own ratings.
    ///
    /// Weights: `cardLine(for:ratedWeek:blockWeeks:)`. Pain: said in every week, including the ones
    /// before and during the deload, where the weight promise is correctly silent and a 5/5 used
    /// to pass without a word.
    static func cardLine(forWeek feedback: [WorkoutSessionFeedbackSnapshot], ratedWeek: Int, blockWeeks: Int) -> String? {
        let signal: Signal = holdsWeights(feedback)
            ? .protectRecovery
            : (self.signal(from: feedback) == .progressionHeadroom ? .progressionHeadroom : .neutral)
        let weights = cardLine(for: signal, ratedWeek: ratedWeek, blockWeeks: blockWeeks)
        guard hasNotablePain(feedback) else { return weights }
        return [weights, painAdvice].compactMap { $0 }.joined(separator: " ")
    }

    static let painAdvice = "You rated joint pain 3 or higher this week. If one exercise caused it, name it in Settings under Pain / Injury Context, then turn on its Leave out switch."

    /// A rep-range or set-count change can translate the load. In a protected week it may come
    /// down but not go up (consult 2026-11-24, RATE-001 follow-up).
    static func cappedTranslatedLoad(_ load: Double, lastWorkingWeight: Double, sessionRatings: Signal) -> Double {
        sessionRatings == .protectRecovery ? min(load, lastWorkingWeight) : load
    }

    /// The line under a rated session describing what the ratings do to next week.
    static func cardLine(for signal: Signal) -> String? {
        switch signal {
        case .protectRecovery:
            return "Next week, your weight suggestions hold steady so you can recover."
        case .progressionHeadroom:
            return "Good week — keep building reps at your current weights, then add weight once every set reaches the top of its range. If a weight felt too easy, log the RIR on every set and the app can raise it faster."
        case .neutral:
            return nil
        }
    }
}
