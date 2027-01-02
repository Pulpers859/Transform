import Foundation

// Repairs to the shape of a whole week, made once its lifts are chosen and before sets are handed out.
// Panel review 2027-01-02: for the owner's split, leg day could lose its only big leg lift or its only
// hip hinge, the Upper day had no back work at all, and the deload left side delts at full volume.
//
// They act on the chosen week rather than on the catalogue order because, from a second block on, the
// previous block's lineup is rebuilt first and never consults that order.

extension ClaudeService {
    /// Loading weeks: one big leg lift, one hip hinge or glute lift, and back work on an Upper day.
    ///
    /// Each repair trades within the slots the week already has. In weeks 2 and 3 a repair runs only to
    /// keep what last week had, so a block already under way never changes its lifts.
    /// EvidenceProfile.md SHAPE-001. Pinned by WeekShapeTests.
    func completingWeekShape(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        weekNumber: Int,
        previousWeekDays: [WorkoutDayResponse],
        lockedPrefixCounts: [Int],
        excluding excludedKeys: Set<String>
    ) -> [[PreSelectedExercise]] {
        guard !MesocyclePhase.isDeloadWeek(weekNumber) else { return menus }
        let lastWeek = previousWeekDays.filter { !$0.isRestDay }.map { day in
            day.exercises.map { (name: $0.exerciseName, target: $0.muscleTarget) }
        }
        func style(_ day: Int) -> String {
            guard blueprint.dayPlans.indices.contains(day), !blueprint.dayPlans[day].isRestDay else { return "" }
            return canonicalTrainingStyle(blueprint.dayPlans[day].style)
        }
        func isAllowed(_ name: String, _ target: String) -> Bool {
            !excludedKeys.contains(ExerciseWeightEntry.canonicalLookupKey(name))
                && !reportedShoulderPainImplicates(exerciseName: name, muscleTarget: target,
                                                   injuryRiskFocus: blueprint.injuryRiskFocus)
        }
        func slot(_ name: String, _ target: String) -> PreSelectedExercise {
            PreSelectedExercise(
                exerciseName: name, muscleTarget: target,
                movementPattern: exerciseMetadata(forExerciseName: name, muscleTarget: target).movementPattern,
                role: proceduralExerciseRole(for: name, muscleTarget: target), prescribedSets: 1)
        }
        func pairs(_ menu: [PreSelectedExercise], without index: Int? = nil) -> [(name: String, target: String)] {
            menu.indices.filter { $0 != index }.map { (name: menu[$0].exerciseName, target: menu[$0].muscleTarget) }
        }
        var updated = menus

        // Weeks 2 and 3 may not add lifts. Week 1's last steps can leave a day at five, and planning
        // the next week filled the sixth slot with something new.
        let lastByStyle = proceduralPreviousExercisesByStyle(from: previousWeekDays)
        var seen: [String: Int] = [:]
        for day in updated.indices where !style(day).isEmpty {
            let occurrence = seen[style(day), default: 0]
            seen[style(day)] = occurrence + 1
            guard let days = lastByStyle[style(day)], days.indices.contains(occurrence) else { continue }
            let known = Set(days[occurrence].map { ExerciseWeightEntry.canonicalLookupKey($0.exerciseName) })
            while updated[day].count > max(5, days[occurrence].count),
                  let added = updated[day].lastIndex(where: { !known.contains(ExerciseWeightEntry.canonicalLookupKey($0.exerciseName)) }) {
                updated[day].remove(at: added)
            }
        }

        // Leg day.
        let legDays = updated.indices.filter { ["Lower", "Legs"].contains(style($0)) && !updated[$0].isEmpty }
        func replaceQuadIsolation(with options: [(name: String, target: String)]) {
            let planned = Set(updated.joined().map { normalizeExerciseName($0.exerciseName) })
            for day in legDays {
                guard let index = updated[day].lastIndex(where: {
                    trains("quads", $0.exerciseName, $0.muscleTarget) && !isBigLegLift($0.exerciseName, $0.muscleTarget)
                }) else { continue }
                guard let option = options.first(where: {
                    isAllowed($0.name, $0.target) && !planned.contains(normalizeExerciseName($0.name))
                        && dayPatternCapAllows(candidateName: $0.name, candidateTarget: $0.target, in: pairs(updated[day], without: index))
                }) else { continue }
                updated[day][index] = slot(option.name, option.target)
                return
            }
        }
        func hasBigLegLift(_ lifts: [(name: String, target: String)]) -> Bool {
            lifts.contains { isBigLegLift($0.name, $0.target) }
        }
        func hasHinge(_ lifts: [(name: String, target: String)]) -> Bool {
            lifts.contains { trains("glutes", $0.name, $0.target) || exerciseMetadata(forExerciseName: $0.name, muscleTarget: $0.target).movementPattern == "Hinge" }
        }
        func wanted(_ hasIt: ([(name: String, target: String)]) -> Bool) -> Bool {
            !legDays.isEmpty && !hasIt(legDays.flatMap { pairs(updated[$0]) })
                && (lastWeek.isEmpty || hasIt(lastWeek.flatMap { $0 }))
        }
        if wanted(hasBigLegLift) {
            replaceQuadIsolation(with: [("Leg Press", "Quads"), ("Hack Squat", "Quads"), ("45-Degree Leg Press", "Quads"),
                                        ("Pendulum Squat", "Quads"), ("Belt Squat", "Quads")])
        }
        // Only with a big leg lift beside it: the isolation may not be the week's last quad work.
        if wanted(hasHinge), hasBigLegLift(legDays.flatMap { pairs(updated[$0]) }) {
            replaceQuadIsolation(with: [("Cable Pull-Through", "Glutes"), ("45-Degree Back Extension", "Glutes"),
                                        ("Barbell Hip Thrust", "Glutes")])
        }

        // Upper day. A back lift moves over from the day that holds most of them, so the week's back
        // work is spread, not increased. On a full day it takes the place of a rear-delt lift, or else
        // of the second of two lifts for the same muscle that is also trained on two other days.
        for upper in updated.indices where style(upper) == "Upper" && !updated[upper].isEmpty {
            func hasBack(_ lifts: [(name: String, target: String)]) -> Bool {
                lifts.contains { trains("back", $0.name, $0.target) }
            }
            let lastUpper = lastByStyle["Upper"]?.first
                .map { lifts in lifts.map { (name: $0.exerciseName, target: $0.muscleTarget) } }
            guard !hasBack(pairs(updated[upper])), lastUpper.map(hasBack) ?? true else { continue }
            func backSlots(_ day: Int) -> [Int] {
                updated[day].indices.filter { trains("back", updated[day][$0].exerciseName, updated[day][$0].muscleTarget) }
            }
            guard let giver = updated.indices.filter({ $0 != upper }).max(by: { backSlots($0).count < backSlots($1).count }),
                  backSlots(giver).count >= 3, updated[giver].count > 5 else { continue }
            let prefix = lockedPrefixCounts.indices.contains(giver) ? lockedPrefixCounts[giver] : 0
            let movable = backSlots(giver).filter { $0 >= prefix && updated[giver][$0].role != .anchor }
            // A row before a pulldown, unless it is the giving day's only row and works the lats: then
            // it is what balances that day's pull-up, and the pulldown moves.
            let rows = backSlots(giver).filter { horizontalPullPatterns.contains(updated[giver][$0].movementPattern) }
            let keepsRow = rows.count == 1 && trains("lats", updated[giver][rows[0]].exerciseName, updated[giver][rows[0]].muscleTarget)
            guard let from = (keepsRow ? nil : movable.last(where: { rows.contains($0) }))
                    ?? movable.last(where: { !rows.contains($0) }) else { continue }
            let moved = updated[giver][from]

            var replaced: Int?
            if updated[upper].count >= 6 {
                let rearDelts = updated[upper].indices.filter { index in
                    let item = updated[upper][index]
                    let metadata = exerciseMetadata(forExerciseName: item.exerciseName, muscleTarget: item.muscleTarget)
                    return metadata.primaryAreas.allSatisfy { normalizedPriorityText($0) == normalizedPriorityText("Rear Deltoids") }
                        && !blueprint.priorityAllocations.contains { exerciseCredits(item, $0.area) }
                }
                let elsewhere = updated.indices.filter { $0 != upper }.contains { day in
                    updated[day].contains { exerciseCredits($0, "Rear Deltoids") }
                }
                let twins = updated[upper].indices.filter { index in
                    let item = updated[upper][index]
                    let areas = exerciseMetadata(forExerciseName: item.exerciseName, muscleTarget: item.muscleTarget).primaryAreas
                    func shares(_ other: PreSelectedExercise) -> Bool {
                        exerciseMetadata(forExerciseName: other.exerciseName, muscleTarget: other.muscleTarget).primaryAreas == areas
                    }
                    return item.role == .accessory && updated[upper][..<index].contains(where: shares)
                        && updated.indices.filter { $0 != upper && updated[$0].contains(where: shares) }.count >= 2
                }
                guard let last = (elsewhere ? rearDelts.last : nil) ?? twins.last else { continue }
                replaced = last
            }
            guard dayPatternCapAllows(candidateName: moved.exerciseName, candidateTarget: moved.muscleTarget,
                                      in: pairs(updated[upper], without: replaced)) else { continue }
            if let replaced { updated[upper][replaced] = moved } else { updated[upper].append(moved) }
            updated[giver].remove(at: from)

            // The row that moved may have been the giving day's only one. Two overhead pulls and no row
            // on Pull day is what the back-balance rule exists to prevent, so the second becomes a row
            // for the same muscle.
            let left = backSlots(giver)
            guard left.count >= 2, left.allSatisfy({ verticalPullPatterns.contains(updated[giver][$0].movementPattern) }),
                  let second = left.last(where: { $0 >= prefix && updated[giver][$0].role != .anchor }) else { continue }
            let planned = Set(updated.joined().map { normalizeExerciseName($0.exerciseName) })
            let target = updated[giver][second].muscleTarget
            if let row = ["Single-Arm Dumbbell Row", "Single-Arm Cable Row"].first(where: { name in
                normalizedPriorityText(target) == normalizedPriorityText("Lats") && isAllowed(name, target)
                    && !planned.contains(normalizeExerciseName(name))
                    && dayPatternCapAllows(candidateName: name, candidateTarget: target, in: pairs(updated[giver], without: second))
            }) {
                updated[giver][second] = slot(row, target)
            }
        }
        // Two versions of one lift in a day are one lift done twice: the cable raise is already done with
        // the cable behind the back, and a rope and a V-bar press the same way. Only as a block starts.
        // Arms day is left to `finalizePressdownReduction`.
        if lastWeek.isEmpty {
            for day in updated.indices where style(day) != "Arms" {
                func second(of isTwin: (String) -> Bool) -> Int? {
                    let found = updated[day].indices.filter { isTwin(updated[day][$0].exerciseName.lowercased()) }
                    return found.count >= 2 ? found.last : nil
                }
                let raise = second(of: { $0 == "cable lateral raise" || $0 == "behind-the-back cable lateral raise" })
                let pressdown = second(of: { $0.contains("pressdown") })
                for (index, options) in [
                    (raise, ["Leaning Dumbbell Lateral Raise", "Dumbbell Lateral Raise", "Machine Lateral Raise"]),
                    (pressdown, ["Overhead Cable Triceps Extension", "EZ-Bar Skull Crusher"])
                ] {
                    guard let index else { continue }
                    let planned = Set(updated.joined().map { normalizeExerciseName($0.exerciseName) })
                    let target = updated[day][index].muscleTarget
                    guard let name = options.first(where: {
                        isAllowed($0, target) && !planned.contains(normalizeExerciseName($0))
                            && dayPatternCapAllows(candidateName: $0, candidateTarget: target, in: pairs(updated[day], without: index))
                    }) else { continue }
                    updated[day][index] = slot(name, target)
                }
            }
        }
        return updated
    }

    /// Declares core as support on a day that holds last week's core lift. Week 1 declares it when it
    /// moves one there; the held weeks must too, or the checker calls the lift filler and can spend a
    /// paid correction on an exercise the AI is not allowed to change.
    func declaringHeldCoreWork(_ blueprint: ProgramBlueprint, menus: [[PreSelectedExercise]],
                               previousWeekDays: [WorkoutDayResponse]) -> ProgramBlueprint {
        let held = Set(previousWeekDays.flatMap(\.exercises).map { ExerciseWeightEntry.canonicalLookupKey($0.exerciseName) })
        guard !held.isEmpty else { return blueprint }
        let core = "Core/Abs"
        let days = blueprint.dayPlans.enumerated().map { index, plan -> BlueprintDayPlan in
            guard !plan.isRestDay, menus.indices.contains(index), plan.focusArea != core, !plan.supportAreas.contains(core),
                  menus[index].contains(where: { item in
                      item.role == .core && held.contains(ExerciseWeightEntry.canonicalLookupKey(item.exerciseName))
                          && !exerciseMatchesDayStyle(WorkoutExerciseResponse(
                              exerciseName: item.exerciseName, sets: 1, reps: "", tempo: "", restSeconds: 0, notes: "",
                              muscleTarget: item.muscleTarget), style: canonicalTrainingStyle(plan.style))
                  }) else { return plan }
            return BlueprintDayPlan(
                dayIndex: plan.dayIndex, style: plan.style, focusArea: plan.focusArea, supportAreas: plan.supportAreas + [core],
                targetFatigueCap: plan.targetFatigueCap, targetSessionMinutes: plan.targetSessionMinutes,
                targetPrioritySlots: plan.targetPrioritySlots, emphasisPatterns: plan.emphasisPatterns, isRestDay: plan.isRestDay)
        }
        guard days != blueprint.dayPlans else { return blueprint }
        return ProgramBlueprint(
            evidenceVersion: blueprint.evidenceVersion, splitRecommendation: blueprint.splitRecommendation,
            weeklyTrainingDays: blueprint.weeklyTrainingDays, priorityAllocations: blueprint.priorityAllocations, dayPlans: days,
            topLeverageChange: blueprint.topLeverageChange, posturalFocus: blueprint.posturalFocus,
            injuryRiskFocus: blueprint.injuryRiskFocus, programmingNotes: blueprint.programmingNotes, calibration: blueprint.calibration)
    }

    /// Deload: a focus muscle trained with many small lifts kept its full volume, because two sets a
    /// lift is what each already had (side delts 10 and 10). One lift at a time gives way to a lift from
    /// last week for an unmarked muscle, until every High focus muscle is at least 15% down.
    /// EvidenceProfile.md DEL-001. Pinned by DeloadDoseTests.
    func restingFocusMuscles(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        previousWeekDays: [WorkoutDayResponse],
        excluding excludedKeys: Set<String>
    ) -> [[PreSelectedExercise]] {
        func key(_ name: String) -> String { ExerciseWeightEntry.canonicalLookupKey(name) }
        let lastWeek = previousWeekDays.flatMap(\.exercises)
        let lastWeekKeys = Set(lastWeek.map { key($0.exerciseName) })
        let focus = blueprint.priorityAllocations.filter { $0.priorityLevel.lowercased() == "high" }.map(\.area)
        var updated = menus
        for area in focus {
            let before = lastWeek.reduce(0.0) { $0 + directSetCredit(for: $1, area: area) }
            func slots(_ day: Int) -> [Int] { updated[day].indices.filter { exerciseCredits(updated[day][$0], area) } }
            for _ in 0..<3 {
                let lifts = updated.indices.reduce(0) { $0 + slots($1).count }
                guard before > 0, Double(lifts * 2) > before * 0.85 else { break }
                // Only a day with two of them gives one up, latest day first, so no training day is lost.
                var swap: (day: Int, index: Int, lift: WorkoutExerciseResponse)?
                for day in updated.indices.reversed() where swap == nil && blueprint.dayPlans.indices.contains(day) {
                    let here = slots(day)
                    guard here.count >= 2 else { continue }
                    let index = here.last(where: { !lastWeekKeys.contains(key(updated[day][$0].exerciseName)) }) ?? here[here.count - 1]
                    let style = canonicalTrainingStyle(blueprint.dayPlans[day].style)
                    let others = updated[day].indices.filter { $0 != index }
                        .map { (name: updated[day][$0].exerciseName, target: updated[day][$0].muscleTarget) }
                    let planned = Set(updated.joined().map { key($0.exerciseName) })
                    let options = lastWeek.filter { lift in
                        !excludedKeys.contains(key(lift.exerciseName))
                            && !others.contains { key($0.name) == key(lift.exerciseName) }
                            && focus.allSatisfy { directSetCredit(for: lift, area: $0) == 0 }
                            && exerciseMatchesDayStyle(lift, style: style)
                            && dayPatternCapAllows(candidateName: lift.exerciseName, candidateTarget: lift.muscleTarget, in: others)
                            && !reportedShoulderPainImplicates(exerciseName: lift.exerciseName, muscleTarget: lift.muscleTarget,
                                                               injuryRiskFocus: blueprint.injuryRiskFocus)
                    }
                    if let lift = options.first(where: { !planned.contains(key($0.exerciseName)) }) ?? options.first {
                        swap = (day, index, lift)
                    }
                }
                guard let (day, index, lift) = swap else { break }
                updated[day][index] = PreSelectedExercise(
                    exerciseName: lift.exerciseName, muscleTarget: lift.muscleTarget,
                    movementPattern: exerciseMetadata(forExerciseName: lift.exerciseName, muscleTarget: lift.muscleTarget).movementPattern,
                    role: proceduralExerciseRole(for: lift.exerciseName, muscleTarget: lift.muscleTarget),
                    prescribedSets: updated[day][index].prescribedSets)
            }
        }
        return updated
    }

    /// A leg lift that works the quads with help from other muscles: squats, presses, lunges. Leg
    /// extensions and sissy squats train the quads alone.
    func isBigLegLift(_ name: String, _ target: String) -> Bool {
        trains("quads", name, target) && !exerciseMetadata(forExerciseName: name, muscleTarget: target).secondaryAreas.isEmpty
    }

    private func trains(_ seed: String, _ name: String, _ target: String) -> Bool {
        exerciseDirectlyTargets(groupAliases: normalizedGroupAliases(forSeed: seed), exerciseName: name, muscleTarget: target)
    }

    private func exerciseCredits(_ item: PreSelectedExercise, _ area: String) -> Bool {
        directSetCredit(for: WorkoutExerciseResponse(
            exerciseName: item.exerciseName, sets: 1, reps: "", tempo: "", restSeconds: 0, notes: "",
            muscleTarget: item.muscleTarget), area: area) > 0
    }
}
