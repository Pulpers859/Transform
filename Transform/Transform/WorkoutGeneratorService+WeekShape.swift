import Foundation

// Repairs to the shape of a whole week, made once its lifts are chosen and before sets are handed out.
// Panel review 2027-01-02: for the owner's split, leg day could lose its only big leg lift or its only
// hip hinge, the Upper day had no back work at all, and the deload left side delts at full volume.
//
// They act on the chosen week rather than on the catalogue order because, from a second block on, the
// previous block's lineup is rebuilt first and never consults that order.

extension ClaudeService {
    /// Loading weeks: one big leg lift, one hip hinge or glute lift, back work on an Upper day, and no
    /// more than two rear-delt-only lifts on a Pull day.
    ///
    /// In weeks 2 and 3 a repair runs only to keep what last week had. A lift the lifter swapped for
    /// another with "Prefer this in future workouts" is not brought back: their choice is offered in its
    /// place, and is never traded away here (it may move to another day).
    /// EvidenceProfile.md SHAPE-001. Pinned by WeekShapeTests.
    func completingWeekShape(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        weekNumber: Int,
        previousWeekDays: [WorkoutDayResponse],
        lockedPrefixCounts: [Int],
        excluding excludedKeys: Set<String>,
        savedReplacements: [String: String] = [:]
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
        var updated = menus
        let chosenByLifter = Set(savedReplacements.values.map(ExerciseWeightEntry.canonicalLookupKey))
        func isChosen(_ item: PreSelectedExercise) -> Bool {
            chosenByLifter.contains(ExerciseWeightEntry.canonicalLookupKey(item.exerciseName))
        }
        /// What to offer for each option: the lifter's own choice where they replaced it for good.
        func offered(_ options: [(name: String, target: String)]) -> [(name: String, target: String)] {
            options.map { (name: savedReplacements[ExerciseWeightEntry.canonicalLookupKey($0.name)] ?? $0.name, target: $0.target) }
        }
        func plannedNames() -> Set<String> { Set(updated.joined().map { normalizeExerciseName($0.exerciseName) }) }
        func slot(_ name: String, _ target: String) -> PreSelectedExercise {
            PreSelectedExercise(
                exerciseName: name, muscleTarget: target,
                movementPattern: exerciseMetadata(forExerciseName: name, muscleTarget: target).movementPattern,
                role: proceduralExerciseRole(for: name, muscleTarget: target), prescribedSets: 1)
        }
        func pairs(_ menu: [PreSelectedExercise], without index: Int? = nil) -> [(name: String, target: String)] {
            menu.indices.filter { $0 != index }.map { (name: menu[$0].exerciseName, target: menu[$0].muscleTarget) }
        }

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
            let planned = plannedNames()
            for day in legDays {
                guard let index = updated[day].lastIndex(where: {
                    trains("quads", $0.exerciseName, $0.muscleTarget) && !isBigLegLift($0.exerciseName, $0.muscleTarget)
                        && !isChosen($0)
                }) else { continue }
                guard let option = offered(options).first(where: {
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

        func backSlots(_ day: Int) -> [Int] {
            updated[day].indices.filter { trains("back", updated[day][$0].exerciseName, updated[day][$0].muscleTarget) }
        }
        func weeklyBackLifts() -> Int { updated.indices.reduce(0) { $0 + backSlots($1).count } }
        let rearDeltsAreFocus = blueprint.priorityAllocations.contains {
            exerciseCredits(slot("Reverse Pec Deck", "Rear Deltoids"), $0.area)
        }
        func isRearDeltOnly(_ item: PreSelectedExercise) -> Bool {
            exerciseMetadata(forExerciseName: item.exerciseName, muscleTarget: item.muscleTarget).primaryAreas
                .allSatisfy { normalizedPriorityText($0) == normalizedPriorityText("Rear Deltoids") }
        }
        func locked(_ day: Int) -> Int { lockedPrefixCounts.indices.contains(day) ? lockedPrefixCounts[day] : 0 }
        func firstFit(_ options: [(name: String, target: String)], day: Int, without index: Int?) -> (name: String, target: String)? {
            let planned = plannedNames()
            return offered(options).first {
                isAllowed($0.name, $0.target) && !planned.contains(normalizeExerciseName($0.name))
                    && dayPatternCapAllows(candidateName: $0.name, candidateTarget: $0.target, in: pairs(updated[day], without: index))
            }
        }

        // Upper day. With three back lifts or fewer in the week it gets a row of its own; with four or
        // more, one moves over from the day that holds most. On a full day it takes the place of a
        // rear-delt lift, or else of the second of two lifts for the same muscle that is also trained
        // on two other days.
        for upper in updated.indices where style(upper) == "Upper" && !updated[upper].isEmpty {
            let lastUpperBack = (lastByStyle["Upper"]?.first ?? []).filter { trains("back", $0.exerciseName, $0.muscleTarget) }
            guard backSlots(upper).isEmpty, lastByStyle["Upper"]?.first == nil || !lastUpperBack.isEmpty else { continue }

            var replaced: Int?
            if updated[upper].count >= 6 {
                let elsewhere = updated.indices.filter { $0 != upper }.contains { day in
                    updated[day].contains { exerciseCredits($0, "Rear Deltoids") }
                }
                let rearDelts = rearDeltsAreFocus || !elsewhere ? [] : updated[upper].indices.filter {
                    isRearDeltOnly(updated[upper][$0]) && !isChosen(updated[upper][$0])
                }
                let twins = updated[upper].indices.filter { index in
                    let item = updated[upper][index]
                    let areas = exerciseMetadata(forExerciseName: item.exerciseName, muscleTarget: item.muscleTarget).primaryAreas
                    func shares(_ other: PreSelectedExercise) -> Bool {
                        exerciseMetadata(forExerciseName: other.exerciseName, muscleTarget: other.muscleTarget).primaryAreas == areas
                    }
                    return item.role == .accessory && !isChosen(item) && updated[upper][..<index].contains(where: shares)
                        && updated.indices.filter { $0 != upper && updated[$0].contains(where: shares) }.count >= 2
                }
                guard let last = rearDelts.last ?? twins.last else { continue }
                replaced = last
            }

            var added: PreSelectedExercise?
            if weeklyBackLifts() <= 3 {
                let rows: [(name: String, target: String)] = lastUpperBack.isEmpty
                    ? [("Chest-Supported Row", "Upper Back"), ("Seated Cable Row", "Mid Back"), ("Wide-Grip Cable Row", "Upper Back"), ("Machine Row", "Mid Back")]
                    : lastUpperBack.map { (name: $0.exerciseName, target: $0.muscleTarget) }
                added = firstFit(rows, day: upper, without: replaced).map { slot($0.name, $0.target) }
            } else if let giver = updated.indices.filter({ $0 != upper }).max(by: { backSlots($0).count < backSlots($1).count }),
                      backSlots(giver).count >= 3, updated[giver].count > 5 {
                // A row before a pulldown, unless it is the giving day's only row: that one balances
                // the pull-up, so the pulldown moves.
                let rows = backSlots(giver).filter { horizontalPullPatterns.contains(updated[giver][$0].movementPattern) }
                let movable = backSlots(giver).filter { index in
                    index >= locked(giver) && updated[giver][index].role != .anchor && rows != [index]
                        && dayPatternCapAllows(candidateName: updated[giver][index].exerciseName,
                                               candidateTarget: updated[giver][index].muscleTarget,
                                               in: pairs(updated[upper], without: replaced))
                }
                if let from = movable.last(where: { rows.contains($0) }) ?? movable.last {
                    added = updated[giver].remove(at: from)
                }
            }
            guard let added else { continue }
            if let replaced { updated[upper][replaced] = added } else { updated[upper].append(added) }
        }

        // Pull day, only as a block starts. Without a curl it takes one from a six-lift Arms day, so the
        // biceps train twice a week. A third lift for the rear delts alone gives way to that curl, then to
        // a back lift, or else goes.
        if lastWeek.isEmpty, !rearDeltsAreFocus {
            for day in updated.indices where style(day) == "Pull" {
                let rearDelts = updated[day].indices.filter { isRearDeltOnly(updated[day][$0]) }
                let extra = rearDelts.count >= 3
                    ? rearDelts.last(where: { $0 >= locked(day) && !isChosen(updated[day][$0]) }) : nil
                func curls(_ other: Int) -> [Int] {
                    updated[other].indices.filter { trains("biceps", updated[other][$0].exerciseName, updated[other][$0].muscleTarget) }
                }
                if curls(day).isEmpty, extra != nil || updated[day].count <= 5,
                   let arms = updated.indices.first(where: { style($0) == "Arms" && updated[$0].count > 5 && curls($0).count >= 2 }),
                   let curl = curls(arms).last(where: { index in
                       index >= locked(arms) && dayPatternCapAllows(
                           candidateName: updated[arms][index].exerciseName, candidateTarget: updated[arms][index].muscleTarget,
                           in: pairs(updated[day], without: extra))
                   }) {
                    let moved = updated[arms].remove(at: curl)
                    if let extra { updated[day][extra] = moved } else { updated[day].append(moved) }
                } else if let extra, weeklyBackLifts() <= 3, let lift = firstFit(
                    [("Lat Pulldown", "Lats"), ("Seated Cable Row", "Mid Back"), ("Machine Lat Pulldown", "Lats"), ("Machine Row", "Mid Back")],
                    day: day, without: extra) {
                    updated[day][extra] = slot(lift.name, lift.target)
                } else if let extra, updated[day].count > 5 {
                    updated[day].remove(at: extra)
                }
            }
        }

        // Two versions of one lift in a day are one lift done twice: the cable raise is already done with
        // the cable behind the back, a rope and a V-bar press the same way, and so do two face pulls. Only as
        // a block starts.
        // A six-lift Arms day is left to `finalizePressdownReduction`, which drops one instead.
        if lastWeek.isEmpty {
            for day in updated.indices where style(day) != "Arms" || updated[day].count <= 5 {
                // Never the one the lifter chose. First a lift no other day has, so the week does not
                // gain a lift it cannot pay for: week 2 would drop it again. Then the later one.
                func extra(of isTwin: (String) -> Bool) -> Int? {
                    let found = updated[day].indices.filter { isTwin(updated[day][$0].exerciseName.lowercased()) }
                    guard found.count >= 2 else { return nil }
                    let free = found.filter { !isChosen(updated[day][$0]) }
                    return free.last(where: { index in
                        !updated.indices.contains { other in
                            other != day && updated[other].contains { $0.exerciseName == updated[day][index].exerciseName }
                        }
                    }) ?? free.last
                }
                let twins: [(isTwin: (String) -> Bool, options: [String])] = [
                    ({ $0 == "cable lateral raise" || $0 == "behind-the-back cable lateral raise" },
                     ["Leaning Dumbbell Lateral Raise", "Dumbbell Lateral Raise", "Machine Lateral Raise"]),
                    ({ $0.contains("pressdown") }, ["Overhead Cable Triceps Extension", "EZ-Bar Skull Crusher"]),
                    ({ $0.contains("face pull") }, ["Reverse Pec Deck", "Cable Rear Delt Fly", "Prone Incline Dumbbell Rear Delt Raise"])
                ]
                for (isTwin, options) in twins {
                    guard let index = extra(of: isTwin) else { continue }
                    let target = updated[day][index].muscleTarget
                    guard let option = firstFit(options.map { (name: $0, target: target) }, day: day, without: index) else { continue }
                    var trial = updated
                    trial[day][index] = slot(option.name, option.target)
                    guard maintenanceSlotBudgetsAreFeasible(existingMenus: trial, selectedToday: [], blueprint: blueprint)
                            || !maintenanceSlotBudgetsAreFeasible(existingMenus: updated, selectedToday: [], blueprint: blueprint)
                    else { continue }
                    updated = trial
                }
            }
        }
        return updated
    }

    /// The saved "Prefer this in future workouts" choices that can be used now, by the replaced lift's
    /// key. Follows a chain (A to B, later B to C) to its end; a choice the lifter now leaves out, or
    /// keeps finding taken, is dropped.
    func usableReplacements(_ history: ExerciseHistoryContext?) -> [String: String] {
        guard let history else { return [:] }
        let saved = history.preferredReplacements
        let unwanted = history.painExercises.union(history.equipmentSkipExercises)
        var result: [String: String] = [:]
        for (source, first) in saved {
            var seen: Set<String> = [source]
            var choice = first
            var choiceKey = ExerciseWeightEntry.canonicalLookupKey(first)
            while seen.insert(choiceKey).inserted, let next = saved[choiceKey] {
                choice = next
                choiceKey = ExerciseWeightEntry.canonicalLookupKey(next)
            }
            if choiceKey != source, !unwanted.contains(choiceKey) { result[source] = choice }
        }
        return result
    }

    /// Last week as the lifter wants it repeated: each replaced lift becomes the one chosen for it. The
    /// saved week keeps the original, so the replacement used to arrive as an extra lift and, on a full
    /// day, push an unrelated one out. Pinned by WeekShapeTests.
    func applyingSavedReplacements(_ replacements: [String: String], to days: [WorkoutDayResponse]?) -> [WorkoutDayResponse]? {
        guard let days, !replacements.isEmpty else { return days }
        return days.map { day in
            var keys = Set(day.exercises.map { ExerciseWeightEntry.canonicalLookupKey($0.exerciseName) })
            let exercises = day.exercises.map { lift -> WorkoutExerciseResponse in
                guard let choice = replacements[ExerciseWeightEntry.canonicalLookupKey(lift.exerciseName)],
                      ExerciseReplacement.compatible(originalName: lift.exerciseName, candidateName: choice),
                      keys.insert(ExerciseWeightEntry.canonicalLookupKey(choice)).inserted else { return lift }
                return WorkoutExerciseResponse(
                    exerciseName: choice, sets: lift.sets, reps: lift.reps, tempo: lift.tempo, restSeconds: lift.restSeconds,
                    notes: lift.notes, muscleTarget: lift.muscleTarget, targetRIR: lift.targetRIR, coachingSource: lift.coachingSource)
            }
            return WorkoutDayResponse(dayNumber: day.dayNumber, dayName: day.dayName, muscleGroups: day.muscleGroups,
                                      isRestDay: day.isRestDay, notes: day.notes, exercises: exercises)
        }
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
    /// last week for a muscle that is not a High focus, until every High focus muscle is at least 15% down.
    /// EvidenceProfile.md DEL-001. Pinned by DeloadDoseTests.
    func restingFocusMuscles(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        previousWeekDays: [WorkoutDayResponse],
        excluding excludedKeys: Set<String>
    ) -> [[PreSelectedExercise]] {
        func key(_ name: String) -> String { ExerciseWeightEntry.canonicalLookupKey(name) }
        func primaryAreas(_ name: String, _ target: String) -> Set<String> {
            Set(exerciseMetadata(forExerciseName: name, muscleTarget: target).primaryAreas.map(normalizedPriorityText))
        }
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
                    // The muscle the deload has cut most, a lift not planned yet first. Taking simply the
                    // first put a third triceps lift on Arms day and left triceps at a full week's sets.
                    func setsCut(_ lift: WorkoutExerciseResponse) -> Int {
                        let areas = primaryAreas(lift.exerciseName, lift.muscleTarget)
                        let last = lastWeek.filter { primaryAreas($0.exerciseName, $0.muscleTarget) == areas }.reduce(0) { $0 + $1.sets }
                        return last - 2 * updated.joined().filter { primaryAreas($0.exerciseName, $0.muscleTarget) == areas }.count
                    }
                    let fresh = options.filter { !planned.contains(key($0.exerciseName)) }
                    if let lift = (fresh.isEmpty ? options : fresh).max(by: { setsCut($0) < setsCut($1) }) {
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
