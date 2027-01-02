import Foundation

struct RepRange: Equatable {
    let low: Int
    let high: Int

    static func parse(_ reps: String) -> RepRange? {
        let cleaned = reps
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")

        if cleaned.contains("-") {
            let parts = cleaned.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, parts[0] > 0, parts[1] >= parts[0] else { return nil }
            return RepRange(low: parts[0], high: parts[1])
        }

        guard let single = Int(cleaned), single > 0 else { return nil }
        return RepRange(low: single, high: single)
    }
}

struct WorkoutProgressionDecision: Equatable {
    let kind: ClaudeService.ProgressionVerdictKind
    let workingWeight: Double
    let minimumWorkingReps: Int?
    let workingSetCount: Int
    let ceilingSetCount: Int
    /// How many working sets finished BELOW the prescribed rep floor.
    ///
    /// The card used to describe any below-range session as "a working set dropped to N",
    /// which reads as one set slipping among good ones. That sentence rendered unchanged for
    /// a session where EVERY set missed the floor (55 lb for 14 and 12 against a 15-20
    /// target), understating the miss to the one person who needed it stated plainly. The
    /// count is the only thing that separates "one set slipped" from "nothing reached the
    /// target", and those two sessions need different coaching.
    let belowFloorSetCount: Int
    /// Consecutive recent sessions at this load that finished under the rep floor, including
    /// this one. Carried so the cue can state how long the stall has run rather than
    /// asserting a stall the lifter has no way to check.
    let belowFloorStreak: Int
    /// How many sets the session was judged against: the prescribed set count when it was
    /// recorded, otherwise the sets logged at the working load plus back-off sets. The add-load
    /// majority is taken of this, and the card's "N of M sets" uses it as M. 0 on the
    /// summary-only path, whose copy never cites a count.
    var setSlotCount: Int = 0
    /// Sets checked against the rep floor (`WorkoutProgressionEngine.judgedSets`): every
    /// working-load set plus any lighter sets that filled the prescription. `belowFloorSetCount`
    /// counts among these. 0 on the summary-only path.
    var judgedSetCount: Int = 0
    /// Fewest reps among the judged sets; may come from a lighter set. `minimumWorkingReps` stays
    /// the working-load sets' own minimum, which is what a "180 lb x N" line reports.
    var lowestJudgedReps: Int? = nil
    /// The reps a set must reach before load goes up, when that is ABOVE the prescribed range
    /// (`WorkoutProgressionEngine.repGoalBeforeAddingLoad`). nil when the top of the range is the
    /// goal, which is the usual case.
    var extendedRepGoal: Int? = nil
    /// The reps earned more load, but the lightest step up is unusable (5 lb dumbbells to 10). The
    /// verdict is then not `.addLoad`: nothing downstream may tell the lifter to add weight.
    var isMaxedOut = false
    /// The load to use when every set was logged as clearly too easy; may be more than one step
    /// (`WorkoutProgressionEngine.loadAfterEasySets`). nil means the ordinary single step.
    var easySetsLoad: Double? = nil
    /// The load to use after a weight that was far too heavy from the start
    /// (`WorkoutProgressionEngine.loadAfterFarMiss`). Only with `.reduceLoad`.
    var farMissLoad: Double? = nil
    let usedPerSetEvidence: Bool
    let effortSignal: WorkoutExerciseEffortSignal
}

struct WorkoutPerformanceLogSnapshot: Equatable {
    let canonicalExerciseKey: String
    let loggedAt: Date
    let setLogs: [SetLogEntry]
    /// The rep prescription this session ran under, empty when it predates the recording.
    /// Carried on the snapshot so the range can be resolved from the SAME decode pass that
    /// produces the sets — decoding every log a second time to read it would reintroduce
    /// the per-render cost `performanceSnapshotsByKey` exists to avoid.
    var prescribedReps: String = ""
    /// Set count the session was prescribed; 0 when it predates the recording. Rides along for
    /// the same reason as `prescribedReps` — one decode pass, not two.
    var prescribedSets: Int = 0
    /// The reps-in-reserve target the session was prescribed; nil when not recorded.
    var prescribedTargetRIR: Int? = nil
    /// `ExercisePerformanceLog.workoutDayNumber`; 0 when not recorded. Lets history readers
    /// recognise deload-week sessions (`progressionHistory`).
    var workoutDayNumber: Int = 0
}

enum WorkoutExerciseEffortSignal: Equatable {
    case protectRecovery
    case progressionHeadroom
    case neutral
    case insufficientEvidence
}

/// Whether a save just beat the exercise's stored best (review of 2026-11-21: Transform never
/// marked a personal best). Uses the exact record rule of `ExerciseWeightEntry.applyLog`, and
/// compares the stored best BEFORE and AFTER the save, so a set the summary refuses to count
/// (an anomaly, or assisted work) can never trigger it. A first-ever session has nothing to
/// beat, and a tie that merely refreshes the date is not an improvement.
/// Pinned by WarmupAndBestTests.
enum PersonalBestCheck {
    struct Record: Equatable {
        let weightLbs: Double
        let reps: Int?
    }

    static func isImprovement(_ after: Record?, over before: Record?) -> Bool {
        guard let before, let after else { return false }
        if after.weightLbs > before.weightLbs + 0.001 { return true }
        guard abs(after.weightLbs - before.weightLbs) <= 0.001 else { return false }
        return (after.reps ?? 0) > (before.reps ?? 0)
    }

    static func text(_ after: Record, over before: Record) -> String {
        func describe(_ record: Record) -> String {
            let load = record.weightLbs == 0 ? "BW" : "\(formatWeight(record.weightLbs)) lb"
            return record.reps.map { "\(load) × \($0)" } ?? load
        }
        return "New best: \(describe(after)) (was \(describe(before)))"
    }
}

enum WorkoutProgressionEngine {
    /// The history every progression reader should see: per exercise, deload-week sessions are
    /// dropped when that exercise has a non-deload session with sets
    /// (`MesocyclePhase.excludingDeloadSessions`). Applied once where snapshots are built
    /// (generation's `makeProgressionLookup`, the day view's `performanceSnapshotsByKey`), so
    /// the latest-session, stall, effort, rep-range and fatigue readers all agree.
    /// Pinned by DeloadReferenceTests.
    static func progressionHistory(_ snapshots: [WorkoutPerformanceLogSnapshot]) -> [WorkoutPerformanceLogSnapshot] {
        let byKey = Dictionary(grouping: snapshots.indices, by: { snapshots[$0].canonicalExerciseKey })
        var kept = Set<Int>()
        for indices in byKey.values {
            kept.formUnion(MesocyclePhase.excludingDeloadSessions(
                indices,
                workoutDayNumber: { snapshots[$0].workoutDayNumber },
                isUsable: { !snapshots[$0].setLogs.isEmpty }
            ))
        }
        return snapshots.indices.filter { kept.contains($0) }.map { snapshots[$0] }
    }

    /// The leading run of `newestFirst` that belongs to the newest session's block.
    ///
    /// Program days count 1-28 within a block and start again at 1 in the next, so walking back
    /// in time the week number can only fall or stay level inside one block. A session whose
    /// week is LATER than the newer one beside it belongs to an earlier block, and the run
    /// stops there. Sessions without a recorded day (0, legacy) cannot be placed and never
    /// end the run, which is the behaviour before blocks were considered.
    /// Pinned by ProgrammingReviewTests.
    ///
    /// `startingWeek` is the week being trained or generated. Without it the run starts at the
    /// newest logged session, which right after a deload is still the OLD block's week 3
    /// (deload sessions are already gone from `progressionHistory`), so the first week-1 card
    /// and the generation of week 1 must pass it for the old block to drop out.
    static func currentBlockSessions(_ newestFirst: [WorkoutPerformanceLogSnapshot],
                                     startingWeek: Int? = nil) -> [WorkoutPerformanceLogSnapshot] {
        var result: [WorkoutPerformanceLogSnapshot] = []
        var newerWeek: Int? = startingWeek
        for snapshot in newestFirst {
            if snapshot.workoutDayNumber > 0 {
                let week = MesocyclePhase.weekNumber(forDayNumber: snapshot.workoutDayNumber)
                if let newerWeek, week > newerWeek { break }
                newerWeek = week
            }
            result.append(snapshot)
        }
        return result
    }

    static func latestUsableSetLogs(
        for canonicalExerciseKey: String,
        from snapshots: [WorkoutPerformanceLogSnapshot]
    ) -> [SetLogEntry] {
        snapshots
            .filter { $0.canonicalExerciseKey == canonicalExerciseKey }
            .sorted { $0.loggedAt > $1.loggedAt }
            .first { !$0.setLogs.isEmpty }?
            .setLogs ?? []
    }

    static func evaluate(
        analysis: WorkingSetAnalysis,
        summaryWeight: Double?,
        summaryReps: Int?,
        repRange: RepRange,
        effortSignal: WorkoutExerciseEffortSignal = .insufficientEvidence,
        belowFloorStreak: Int = 0,
        prescribedSets: Int? = nil,
        exerciseName: String? = nil,
        targetRIR: Int? = nil,
        farMissLoad: Double? = nil
    ) -> WorkoutProgressionDecision? {
        // Without a name the equipment step is unknown, so the range's own top is the goal.
        func repGoal(at weight: Double) -> Int {
            exerciseName.map {
                repGoalBeforeAddingLoad(repRange: repRange, workingWeight: weight, exerciseName: $0)
            } ?? repRange.high
        }
        func stepIsUnusable(at weight: Double) -> Bool {
            exerciseName.map { nextStepIsUnusable(from: weight, exerciseName: $0) } ?? false
        }
        if let workingWeight = analysis.workingWeight, !analysis.workingSets.isEmpty {
            let reps = analysis.workingSets.map(\.reps)
            let minimumReps = reps.min()
            let goal = repGoal(at: workingWeight)
            let ceilingCount = reps.filter { $0 >= goal }.count
            let workingCount = reps.count
            // Load goes up when most of the PRESCRIBED sets reached the ceiling at the working
            // load. Counting against the prescription, not against what was logged, means a lone
            // heavy set with lighter ones cannot earn load whatever order the rows were entered
            // in, and an extra lighter set after the prescription was finished (a burnout) does
            // not count against it. Without a recorded prescription, back-off sets stand in; a
            // lighter set numbered BEFORE the top load is then read as a ramp, so that legacy
            // case still depends on entry order (BackOffSetProgressionTests).
            let judged = judgedSets(analysis, prescribedSets: prescribedSets)
            let slots = judged.slots
            let lowestJudgedReps = judged.reps.min()
            let belowFloorCount = judged.reps.filter { $0 < repRange.low }.count
            let majority = max(1, Int(ceil(Double(slots) * 0.67)))

            // And every judged set must have been done AT the working load. A set the lifter
            // dropped the weight for, or a prescribed set not logged yet, means the load is not
            // owned, however many reps the lighter set got. Without this, 180 x 15 x 3 then
            // 175 x 4 earned "Try 185" while 180 x 15 x 3 then 180 x 10 held
            // (BackOffSetProgressionTests, ProgressionStressTests property 7).
            let easySetsLoad = exerciseName.flatMap {
                loadAfterEasySets(analysis, slots: slots, repRange: repRange, targetRIR: targetRIR, exerciseName: $0)
            }
            let repKind: ClaudeService.ProgressionVerdictKind
            if let lowestJudgedReps, lowestJudgedReps < repRange.low {
                repKind = .holdBelowRange
            } else if easySetsLoad != nil {
                repKind = .addLoad
            } else {
                repKind = ceilingCount >= majority && workingCount >= slots ? .addLoad : .addRepsInRange
            }
            // Holding is the right answer the FIRST time a session lands under the floor —
            // one hard session proves nothing about the load. It stops being the right
            // answer once holding has already been tried and the reps still did not come
            // back: at that point repeating "hold and build reps" just prescribes the same
            // failed session again. Two is the threshold because one is noise (a bad night,
            // a rushed session) and waiting for three spends another week under load the
            // lifter has already shown they cannot use.
            //
            // Recovery protection cannot outrank this. Both say "back off", but only this
            // one names the load, and holding a load that is too heavy is not protection.
            let isMaxedOut = repKind == .addLoad && stepIsUnusable(at: workingWeight)
            let kind: ClaudeService.ProgressionVerdictKind
            let farMiss = repKind == .holdBelowRange ? farMissLoad : nil
            if farMiss != nil || (repKind == .holdBelowRange && belowFloorStreak >= 2) {
                kind = .reduceLoad
            } else if effortSignal == .protectRecovery && repKind != .holdBelowRange {
                kind = .holdForRecovery
            } else {
                kind = isMaxedOut ? .addRepsInRange : repKind
            }

            return WorkoutProgressionDecision(
                kind: kind,
                workingWeight: workingWeight,
                minimumWorkingReps: minimumReps,
                workingSetCount: workingCount,
                ceilingSetCount: ceilingCount,
                belowFloorSetCount: belowFloorCount,
                belowFloorStreak: belowFloorStreak,
                setSlotCount: slots,
                judgedSetCount: judged.reps.count,
                lowestJudgedReps: lowestJudgedReps,
                extendedRepGoal: goal > repRange.high ? goal : nil,
                isMaxedOut: isMaxedOut,
                easySetsLoad: kind == .addLoad ? easySetsLoad : nil,
                farMissLoad: farMiss,
                usedPerSetEvidence: true,
                effortSignal: effortSignal
            )
        }

        // Weight 0 is a valid bodyweight summary; nil means no usable log at all.
        guard let summaryWeight, summaryWeight >= 0, let summaryReps, summaryReps > 0 else {
            return nil
        }

        let goal = repGoal(at: summaryWeight)
        let kind: ClaudeService.ProgressionVerdictKind
        let isMaxedOut = summaryReps >= goal && stepIsUnusable(at: summaryWeight)
        if summaryReps >= goal {
            kind = isMaxedOut ? .addRepsInRange : .addLoad
        } else if summaryReps < repRange.low {
            kind = .holdBelowRange
        } else {
            kind = .addRepsInRange
        }

        return WorkoutProgressionDecision(
            kind: kind,
            workingWeight: summaryWeight,
            minimumWorkingReps: summaryReps,
            workingSetCount: 0,
            ceilingSetCount: summaryReps >= goal ? 1 : 0,
            // No per-set evidence means no analysed working sets to count, matching
            // `workingSetCount: 0` above. The copy for this path never cites a count.
            belowFloorSetCount: 0,
            // A streak is a per-set property; summary-only records cannot establish one,
            // so this path can never reach `.reduceLoad`.
            belowFloorStreak: 0,
            extendedRepGoal: goal > repRange.high ? goal : nil,
            isMaxedOut: isMaxedOut,
            usedPerSetEvidence: false,
            effortSignal: .insufficientEvidence
        )
    }

    static func evaluate(
        latestSetLogs: [SetLogEntry],
        summaryWeight: Double?,
        summaryReps: Int?,
        repRange: RepRange,
        effortSignal: WorkoutExerciseEffortSignal = .insufficientEvidence,
        belowFloorStreak: Int = 0,
        prescribedSets: Int? = nil,
        exerciseName: String? = nil,
        targetRIR: Int? = nil,
        farMissLoad: Double? = nil
    ) -> WorkoutProgressionDecision? {
        evaluate(
            analysis: WorkingSetAnalysis.analyze(latestSetLogs),
            summaryWeight: summaryWeight,
            summaryReps: summaryReps,
            repRange: repRange,
            effortSignal: effortSignal,
            belowFloorStreak: belowFloorStreak,
            prescribedSets: prescribedSets,
            exerciseName: exerciseName,
            targetRIR: targetRIR,
            farMissLoad: farMissLoad
        )
    }

    /// Uses only explicit RIR captured on working sets. Reps and load prove whether a
    /// double-progression step is mechanically available; they do not prove proximity to
    /// failure. Two corroborating sessions are required before effort can override that step.
    ///
    /// Each session is judged against the RIR it was PRESCRIBED, not a fixed bar. The fixed
    /// "average RIR <= 1" bar flagged the owner for logging exactly the RIR 1 his card asked
    /// for (2026-10-27). A session counts as harder than asked when it averages at least one
    /// full rep closer to failure than its target (half a rep until 2026-11-21: lifters misjudge
    /// reps in reserve by about one rep on average, Halperin 2022 Sports Med 52:377-390, so
    /// half a rep was inside the noise), and as having headroom when it averages two or more
    /// reps further. Only sessions of the CURRENT block count (`currentBlockSessions`): the
    /// hard week 3 before a deload must not hold the load in week 1 after it. Sessions without a recorded target are judged against RIR 1, the
    /// lowest target the app sets on its own (`proceduralTargetRIR`), which keeps the old
    /// behaviour for genuinely to-failure history. Pinned by OwnerWorkoutFeedbackTests and
    /// GeneratorTroubleshootingTests.
    static func effortSignal(
        for canonicalExerciseKey: String,
        from snapshots: [WorkoutPerformanceLogSnapshot],
        lookback: Int = 3,
        currentWeek: Int? = nil
    ) -> WorkoutExerciseEffortSignal {
        let recent = currentBlockSessions(snapshots
            .filter { $0.canonicalExerciseKey == canonicalExerciseKey }
            .sorted { $0.loggedAt > $1.loggedAt }, startingWeek: currentWeek)
            .prefix(max(1, lookback))

        let sessions: [(rirs: [Double], target: Double)] = recent.compactMap { snapshot in
            let workingSets = WorkingSetAnalysis.analyze(snapshot.setLogs).workingSets
            let values = workingSets.compactMap { rir -> Double? in
                guard let value = rir.rir, (0...6).contains(value) else { return nil }
                return value
            }
            guard !workingSets.isEmpty,
                  values.count == workingSets.count || (workingSets.count == 1 && values.count == 1)
            else { return nil }
            return (values, Double(snapshot.prescribedTargetRIR ?? 1))
        }

        guard sessions.count >= 2 else { return .insufficientEvidence }
        let gaps = sessions.map { session in
            session.rirs.reduce(0, +) / Double(session.rirs.count) - session.target
        }
        if gaps.filter({ $0 <= -1.0 }).count >= 2 { return .protectRecovery }
        if gaps.filter({ $0 >= 2 }).count >= 2 { return .progressionHeadroom }
        return .neutral
    }

    /// Loads at or under this are treated as bodyweight work. Covers true bodyweight
    /// logs (0) AND the historical workaround records where a bodyweight exercise was
    /// logged as "1 lb" because the logger once required a positive weight — those
    /// records are reinterpreted here rather than rewritten (no destructive migration).
    static let bodyweightEquivalentThresholdLbs = 1.0

    static func isBodyweightEquivalent(_ weight: Double) -> Bool {
        weight <= bodyweightEquivalentThresholdLbs
    }

    /// The sets a session is judged on against the rep floor, and the set count it is judged
    /// against.
    ///
    /// Slots are the prescribed set count when recorded, else working-load plus back-off sets.
    /// Every working-load set is judged. When fewer working-load sets than slots were logged, the
    /// back-off sets that filled the gap are judged too, in set order: a set the lifter dropped
    /// the weight for still has to reach the floor (180 x 15 then 175 x 8, 175 x 6, 170 x 5 is a
    /// miss, not "inside the target"; BackOffSetProgressionTests).
    ///
    /// Back-offs only, never `.warmup` rows: a ramp typed into the work rows before the top load
    /// (100 x 10, 150 x 8, then 180 x 15 x 3 against 5 sets) is not a failed set, and judging it
    /// held, then dropped, a load every real set had beaten (stress review 2026-12-13). The
    /// price is that hold-vs-add-reps can depend on row order; the add-load decision cannot,
    /// because it requires every slot at the working load (ProgressionStressTests property 1).
    /// Back-offs beyond the slots, such as a burnout after the prescription, are not judged.
    static func judgedSets(_ analysis: WorkingSetAnalysis, prescribedSets: Int?) -> (reps: [Int], slots: Int) {
        let working = analysis.workingSets.map(\.reps)
        let slots: Int
        if let prescribedSets, prescribedSets > 0 {
            slots = prescribedSets
        } else {
            slots = working.count + analysis.backOffSets.count
        }
        let fill = max(0, slots - working.count)
        let filling = analysis.backOffSets.sorted { $0.setNumber < $1.setNumber }.prefix(fill).map(\.reps)
        return (working + filling, slots)
    }

    /// How many of the most recent consecutive sessions at THIS load finished under the
    /// rep floor. Counting stops at the first session that broke the pattern.
    ///
    /// Consecutive-and-at-the-same-load is the whole point. A session at a different weight
    /// ends the streak because it is a different experiment, and a session that reached the
    /// floor ends it because the load demonstrably works. Without both conditions this would
    /// count unrelated hard sessions scattered across a training block and recommend
    /// dropping a load that is fine.
    ///
    /// The session being graded is normally itself the newest snapshot, so a streak of 2
    /// means "this one and the one before it" — the first miss alone never trips it.
    static func belowFloorStreak(
        for canonicalExerciseKey: String,
        from snapshots: [WorkoutPerformanceLogSnapshot],
        workingWeight: Double,
        repFloor: Int,
        lookback: Int = 4
    ) -> Int {
        let recent = snapshots
            .filter { $0.canonicalExerciseKey == canonicalExerciseKey }
            .sorted { $0.loggedAt > $1.loggedAt }
            .prefix(max(1, lookback))

        var streak = 0
        for snapshot in recent {
            let analysis = WorkingSetAnalysis.analyze(snapshot.setLogs)
            guard let weight = analysis.workingWeight, !analysis.workingSets.isEmpty else { break }
            // Same tolerance the analyzer uses to call two logged loads "the same weight".
            guard abs(weight - workingWeight) <= max(0.5, workingWeight * 0.02) else { break }
            // Back-offs that filled a RECORDED prescription and fell under the floor count toward
            // a stall. A session with no recorded set count judges working-load sets only here,
            // so a light burnout in an old log cannot add up to "drop the load".
            let judgedReps = snapshot.prescribedSets > 0
                ? judgedSets(analysis, prescribedSets: snapshot.prescribedSets).reps
                : analysis.workingSets.map(\.reps)
            guard let lowest = judgedReps.min(), lowest < repFloor else { break }
            streak += 1
        }
        return streak
    }

    /// One increment DOWN, mirroring `nextLoad`, so a reduce-load cue names a load the
    /// lifter's equipment can actually make. Never returns a load at or below zero: the
    /// smallest real increment is the floor, and a bodyweight movement has nothing to drop.
    static func reducedLoad(from weight: Double, exerciseName: String) -> Double {
        guard !isBodyweightEquivalent(weight) else { return 0 }
        let isDumbbell = isDumbbellLift(exerciseName)
        let step = incrementLbs(forExerciseName: exerciseName)
        // At least 5% off, then DOWN to a rung. From a rung that is always one full step or more;
        // from an in-between weight it is the nearest rung that is a real reduction (12.5 lb
        // dumbbells drop to 10, not to 5 as subtracting a whole step first did).
        let cappedDrop = min(weight * 0.05, isDumbbell ? 15.0 : 10.0)
        // DOWN, never nearest. Rounding a reduce-load cue up would hand back part of the drop
        // the lifter is being told to take, on the one verdict that fires because the current
        // load is already too heavy.
        return min(weight, max(step, ((weight - cappedDrop) / step).rounded(.down) * step))
    }

    static func reductionPromptCue(
        from weight: Double,
        exerciseName: String,
        formatLoad: (Double) -> String
    ) -> String {
        let reduced = reducedLoad(from: weight, exerciseName: exerciseName)
        guard reduced < weight else {
            return "no smaller load step is available; cue an easier variation rather than claiming the same load is a reduction"
        }
        return "cue REDUCING LOAD to \(formatLoad(reduced)) lb"
    }

    /// Movements whose real resistance is the lifter's own body, where any logged number is
    /// ADDED load rather than the load being lifted.
    ///
    /// `isBodyweightEquivalent` answers a different question — it catches a log of 0 or the
    /// legacy 1 lb stand-in. It cannot catch a hanging knee raise logged at 5 lb, where the
    /// resistance is ~200 lb of bodyweight and the 5 lb is a dumbbell between the feet.
    /// Converting THAT 5 lb across rep ranges is meaningless arithmetic, and it showed: a real
    /// generation printed "6-10 reps -> 5 lb | 10-14 reps -> 5 lb | 15-20 reps -> 5 lb",
    /// three identical numbers presented to the model as a choice.
    ///
    /// Name-based like `isDumbbellLift`, because equipment metadata is not available on every
    /// path that needs this answer.
    static func isBodyweightBasedMovement(_ name: String) -> Bool {
        let lowered = name.lowercased()
        // Validated against the canonical names in `WorkoutGeneratorService+MetadataProfiles`
        // rather than written from general knowledge. The first version of this list was
        // generic and missed "Sissy Squat" and "Dead Bug" — both real entries in this app's
        // own catalog, both bodyweight-dominant, both sometimes logged with a small held
        // dumbbell, which is exactly the case the list exists to catch. Several markers below
        // match nothing in the catalog today and are kept only so a later addition is covered
        // on arrival; anything ADDED to the catalog needs checking against this list.
        let markers = [
            "pull-up", "pull up", "pullup", "chin-up", "chin up", "chinup",
            "dip", "push-up", "push up", "pushup", "knee raise", "leg raise",
            "hanging", "hanging knee", "nordic", "sit-up", "sit up", "plank",
            "muscle-up", "muscle up", "inverted row", "pistol squat", "glute-ham raise",
            "sissy squat", "dead bug"
        ]
        return markers.contains { lowered.contains($0) }
    }

    /// Core lifts made harder by reach and pauses. "Add 2.5 lb" means nothing on an ab wheel.
    static func takesNoAddedWeight(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return ["ab wheel", "rollout", "dead bug", "plank", "bird dog"].contains { lowered.contains($0) }
    }

    static func incrementLbs(forExerciseName name: String, override: Double = 0) -> Double {
        if override > 0 { return override }
        // Total barbell load changes by 5 lb (2.5 on each side); cable add-ons remain
        // 2.5 lb. BarbellIncrementTests covers the equipment boundary and consumers.
        return isDumbbellLift(name) || isBarbellLift(name) ? 5.0 : 2.5
    }

    static func nextLoad(from weight: Double, exerciseName: String) -> Double {
        // From bodyweight (or a fake ~1 lb record), the first external step is one
        // small increment, not percentage math off a meaningless base.
        guard !isBodyweightEquivalent(weight) else {
            return incrementLbs(forExerciseName: exerciseName)
        }
        let isDumbbell = isDumbbellLift(exerciseName)
        let step = incrementLbs(forExerciseName: exerciseName)
        // An in-between weight (a 12.5 lb pair) goes to the next rung up, 15. Adding a whole step
        // and rounding sent it to 20. A rung less than 40% of a step away is not a real increase
        // (12 to 12.5 on a cable), so that case falls through to the ordinary step.
        let nearestRung = (weight / step).rounded() * step
        let rungAbove = (weight / step).rounded(.up) * step
        if abs(nearestRung - weight) > 0.01, rungAbove - weight >= step * 0.4 {
            return rungAbove
        }
        let rawJump = max(weight * 0.025, step)
        let cappedJump = min(rawJump, isDumbbell ? 15.0 : 10.0)
        return ((weight + cappedJump) / step).rounded() * step
    }

    // MARK: - Light loads, where one step is a big jump
    //
    // Fixed dumbbells go up 5 lb a hand, so 15 lb lateral raises step to 20: 33% heavier. Adding
    // load at the top of 10-14 then left the lifter under 10 reps, held, dropped back, and earned
    // the same jump again. Exercise-evidence consult 2026-12-27: when the next step is more than
    // 10% heavier, keep the weight and earn the step with extra reps first. ACSM 2009 advises
    // 2-10% increases; Plotkin 2022 found adding reps grew muscle about as well as adding load.
    // The principle has moderate support; the exact numbers are heuristic. Pinned by
    // LightLoadProgressionTests.

    /// A step above this share of the working load is a big jump.
    static let bigStepFraction = 0.10
    /// A step above this share is never suggested: the lifter could not be expected to manage it.
    static let unusableStepFraction = 0.50
    static let highestExtendedReps = 25

    /// The next step as a share of the working load, or nil where that share says nothing about
    /// how much harder the movement gets: bodyweight work, and lifts where the lifter's own body
    /// is most of the resistance (5 lb more on a goblet squat or a lunge is a small step).
    static func nextStepFraction(from weight: Double, exerciseName: String) -> Double? {
        guard !isBodyweightEquivalent(weight),
              !isBodyweightBasedMovement(exerciseName),
              !liftsMostOfBodyweight(exerciseName) else { return nil }
        return nextLoad(from: weight, exerciseName: exerciseName) / weight - 1
    }

    /// Reps every counted set must reach before the load goes up: the top of the range, or more
    /// when the next step is a big jump.
    ///
    /// The extended goal is the reps from which Epley (the formula `WorkoutLoadTranslation` uses)
    /// predicts the range's floor, with one in reserve, at the next load. Where that would take
    /// more than 20 reps it settles for landing up to 3 reps under the floor, and never asks for
    /// more than `highestExtendedReps`.
    static func repGoalBeforeAddingLoad(repRange: RepRange, workingWeight: Double, exerciseName: String) -> Int {
        guard let step = nextStepFraction(from: workingWeight, exerciseName: exerciseName),
              step > bigStepFraction + 0.0001 else { return repRange.high }
        func repsToLand(on floor: Int) -> Double {
            30 * ((1 + step) * (1 + Double(floor + 1) / 30) - 1) - 1
        }
        let goal = min(repsToLand(on: repRange.low), max(20, repsToLand(on: max(5, repRange.low - 3))))
        return max(repRange.high, min(highestExtendedReps, Int((goal + 0.0001).rounded(.down))))
    }

    /// True when the lightest available step up is more than half again the load (5 lb dumbbells
    /// to 10). The honest cue is a smaller step or another version, not a number.
    static func nextStepIsUnusable(from weight: Double, exerciseName: String) -> Bool {
        (nextStepFraction(from: weight, exerciseName: exerciseName) ?? 0) > unusableStepFraction + 0.0001
    }

    // MARK: - Sets that were clearly too easy (PROG-004)

    /// Reps left beyond this are counted as this many: guesses get worse far from failure.
    static let mostCreditedRIR = 5.0
    /// How far past the top of the range the WORST set could have gone at its target effort.
    static let easySpareReps = 2.0
    static let largestEasyJump = 0.10

    /// The load after a session where every prescribed set was logged with plenty left, else nil.
    ///
    /// Beating the range with six reps left earned the same single step as beating it with one
    /// (council review 2026-12-27). Exercise-evidence consult 2026-12-29, moderate confidence in the
    /// direction, low in the numbers: ACSM 2009 advises 2-10% more once reps run 1-2 over target,
    /// and Halperin 2022 found lifters guess about one rep too FEW left, the safe way round.
    ///
    /// Picks the heaviest reachable load, up to 10% more, at which Epley still predicts the middle
    /// of the range at the target effort. May fire below the top of the range: 11 reps with 5 left
    /// is not a reason to grind out one more rep. Off without a recorded target, on bodyweight
    /// work, and where one step is over 10%, which `repGoalBeforeAddingLoad` owns.
    /// Pinned by EasySetsTests.
    static func loadAfterEasySets(_ analysis: WorkingSetAnalysis, slots: Int, repRange: RepRange,
                                  targetRIR: Int?, exerciseName: String) -> Double? {
        guard let targetRIR, let weight = analysis.workingWeight,
              !isBodyweightEquivalent(weight), !isBodyweightBasedMovement(exerciseName),
              analysis.workingSets.count >= max(1, slots) else { return nil }
        let target = Double(targetRIR)
        let couldHaveDone = analysis.workingSets.compactMap { set in
            set.rir.map { Double(set.reps) + min($0, mostCreditedRIR) - target }
        }
        guard couldHaveDone.count == analysis.workingSets.count, let worst = couldHaveDone.min(),
              worst >= Double(repRange.high) + easySpareReps else { return nil }
        let step = nextLoad(from: weight, exerciseName: exerciseName)
        guard step > weight, step <= weight * (1 + largestEasyJump) + 0.0001 else { return nil }
        let middle = Double(repRange.low + repRange.high) / 2
        let predicted = weight * (1 + (worst + target) / 30) / (1 + (middle + target) / 30)
        let limit = min(predicted, weight * (1 + largestEasyJump)) + 0.0001
        var load = step
        var next = nextLoad(from: load, exerciseName: exerciseName)
        while next > load, next <= limit {
            load = next
            next = nextLoad(from: load, exerciseName: exerciseName)
        }
        return load
    }

    /// The load to put in the weight box for a session that has not started, when the verdict
    /// names one. nil means "last time's weight", which the caller already has. Without this the
    /// card said "Try 105 lb" above a box holding 100.
    static func startingLoad(for decision: WorkoutProgressionDecision, exerciseName: String) -> Double? {
        guard !isBodyweightEquivalent(decision.workingWeight) else { return nil }
        switch decision.kind {
        case .addLoad:
            return decision.easySetsLoad ?? nextLoad(from: decision.workingWeight, exerciseName: exerciseName)
        case .reduceLoad:
            if let load = decision.farMissLoad { return load }
            let reduced = reducedLoad(from: decision.workingWeight, exerciseName: exerciseName)
            return reduced < decision.workingWeight ? reduced : nil
        case .addRepsInRange, .holdBelowRange, .holdForRecovery:
            return nil
        }
    }

    /// The card's sentence while reps are being built past the range.
    static func extendedRepCue(weight: Double, repRange: RepRange, goal: Int, exerciseName: String) -> String {
        guard !nextStepIsUnusable(from: weight, exerciseName: exerciseName) else {
            return "Stay at \(formatWeight(weight)) lb and build past \(repRange.high) to \(goal) reps. The next step up is too big a jump"
        }
        let next = nextLoad(from: weight, exerciseName: exerciseName)
        let percent = Int(((next / weight - 1) * 100).rounded())
        return "Stay at \(formatWeight(weight)) lb and build past \(repRange.high) to \(goal) reps. \(formatWeight(next)) lb is a \(percent)% jump, so earn it with reps first"
    }

    /// The card's sentence once the reps are maxed and the next step is still unusable.
    static func unusableStepCue(weight: Double) -> String {
        "\(formatWeight(weight)) lb is maxed out and the next step is too big. Use an in-between weight if your gym has one, or a cable version"
    }

    /// Free-weight and standing lifts that also raise most of the lifter's own body. Seated calf
    /// raises, leg curls and leg extensions are deliberately absent: only the weight moves.
    static func liftsMostOfBodyweight(_ name: String) -> Bool {
        let lowered = ExerciseNameDisambiguation.resolved(name).lowercased()
        return [
            "lunge", "squat", "step-up", "step up", "hip thrust", "glute bridge", "deadlift",
            "back extension", "good morning", "standing calf", "donkey calf", "weighted crunch"
        ].contains { lowered.contains($0) }
    }

    private static func isDumbbellLift(_ name: String) -> Bool {
        let lowered = name.lowercased()
        if lowered.contains("dumbbell") { return true }
        let tokens = lowered.split { !$0.isLetter }
        return tokens.contains("db")
    }

    static func isBarbellLift(_ name: String) -> Bool {
        // Resolve legacy aliases for this calculation only; never rewrite saved names/keys.
        let resolved = ExerciseNameDisambiguation.resolved(name).lowercased()
        let tokens = resolved.split { !$0.isLetter }.map(String.init)
        if tokens.contains("barbell") || tokens.contains("bb") || tokens.contains("smith") { return true }
        if tokens.contains("bar") && (tokens.contains("ez") || tokens.contains("trap")) { return true }
        return tokens == ["back", "squat"] || tokens == ["front", "squat"]
    }
}
