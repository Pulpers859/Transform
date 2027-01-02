import Foundation

extension ClaudeService {

    func exerciseResponse(
        _ exercise: WorkoutExerciseResponse,
        withSets sets: Int
    ) -> WorkoutExerciseResponse {
        WorkoutExerciseResponse(
            exerciseName: exercise.exerciseName,
            sets: sets,
            reps: exercise.reps,
            tempo: exercise.tempo,
            restSeconds: exercise.restSeconds,
            notes: exercise.notes,
            muscleTarget: exercise.muscleTarget,
            targetRIR: exercise.targetRIR,
            // Set-count adjustment does not change who wrote the note. This helper is the
            // shared rebuild path for repair and trimming, so dropping provenance here would
            // erase it from every repaired day at once.
            coachingSource: exercise.coachingSource
        )
    }

    func retainedAnchorExercises(
        from previousExercises: [WorkoutExerciseResponse],
        style: String
    ) -> [WorkoutExerciseResponse] {
        // EvidenceProfile.md ORD-001 / CONT-001 [confidence: moderate]
        previousExercises
            .enumerated()
            .filter { _, exercise in
                let key = normalizeExerciseName(exercise.exerciseName)
                return !key.isEmpty && exerciseMatchesDayStyle(exercise, style: style)
            }
            .sorted { lhs, rhs in
                let lhsRole = proceduralExerciseRole(for: lhs.element.exerciseName, muscleTarget: lhs.element.muscleTarget)
                let rhsRole = proceduralExerciseRole(for: rhs.element.exerciseName, muscleTarget: rhs.element.muscleTarget)
                if lhsRole != rhsRole {
                    return proceduralExerciseRolePriority(lhsRole) < proceduralExerciseRolePriority(rhsRole)
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Ordering-only main-lift programming default, not an anatomical compound classifier.
    /// Roles still govern dosage/fatigue elsewhere. A secondary role alone is insufficient:
    /// Nordic curls and carries also have fatigue cost 2. Exact canonical families keep those
    /// out while admitting machine presses, dips, lunges and hip thrusts. Low-fatigue support
    /// work stays accessory even if its movement involves more than one joint.
    func isSessionMainLift(role: ProceduralExerciseRole, movementPattern: String) -> Bool {
        if role == .anchor { return true }
        guard role == .secondary else { return false }
        switch movementPattern {
        case "Horizontal Press", "Incline Press", "Vertical Press", "Landmine Press",
             "Close-Grip Press", "Press", "Row", "Vertical Pull", "Squat",
             "Split Squat", "Lunge", "Hinge", "Hip Thrust", "Dip", "Upright Row":
            return true
        default:
            return false
        }
    }

    /// ORD-001 bands precede focus ordering: anchors, other main lifts, accessories, then core.
    /// A genuinely accessory/core-only session may still put its core focus first. No-anchor
    /// alone is not that exception: a machine-press or leg-press day still has a main lift.
    /// The AI inherits this locked menu order; downstream coaching cannot repair its sequence.
    func sessionOrderingBand(role: ProceduralExerciseRole, isMainLift: Bool, dayHasMainLift: Bool) -> Int {
        if role == .anchor { return 0 }
        if isMainLift { return 1 }
        if role == .core && dayHasMainLift { return 3 }
        return 2
    }

    func arrangeProceduralSelection(
        _ exercises: [(name: String, target: String)],
        lockedPrefixCount: Int,
        focusIntent: MusclePriorityIntent?
    ) -> [(name: String, target: String)] {
        // EvidenceProfile.md ORD-001 [confidence: moderate]
        let safeLockedCount = max(0, min(lockedPrefixCount, exercises.count))
        let locked = Array(exercises.prefix(safeLockedCount))
        let remaining = Array(exercises.dropFirst(safeLockedCount))

        // Read the WHOLE day: a retained main lift in the locked prefix still keeps core behind
        // accessories in the sortable tail. The prefix itself always wins over the default.
        let dayHasMainLift = exercises.contains { exercise in
            isSessionMainLift(
                role: proceduralExerciseRole(for: exercise.name, muscleTarget: exercise.target),
                movementPattern: exerciseMetadata(forExerciseName: exercise.name, muscleTarget: exercise.target).movementPattern
            )
        }

        let orderedRemaining = remaining
            .enumerated()
            .sorted { lhs, rhs in
                let lhsRole = proceduralExerciseRole(for: lhs.element.name, muscleTarget: lhs.element.target)
                let rhsRole = proceduralExerciseRole(for: rhs.element.name, muscleTarget: rhs.element.target)

                let lhsBand = sessionOrderingBand(role: lhsRole, isMainLift: isSessionMainLift(role: lhsRole,
                    movementPattern: exerciseMetadata(forExerciseName: lhs.element.name, muscleTarget: lhs.element.target).movementPattern),
                    dayHasMainLift: dayHasMainLift)
                let rhsBand = sessionOrderingBand(role: rhsRole, isMainLift: isSessionMainLift(role: rhsRole,
                    movementPattern: exerciseMetadata(forExerciseName: rhs.element.name, muscleTarget: rhs.element.target).movementPattern),
                    dayHasMainLift: dayHasMainLift)
                if lhsBand != rhsBand { return lhsBand < rhsBand }

                if let focusIntent {
                    let lhsFocusPriority = focusOrderingPriority(
                        exerciseName: lhs.element.name,
                        muscleTarget: lhs.element.target,
                        focusArea: focusIntent.area
                    )
                    let rhsFocusPriority = focusOrderingPriority(
                        exerciseName: rhs.element.name,
                        muscleTarget: rhs.element.target,
                        focusArea: focusIntent.area
                    )
                    if lhsFocusPriority != rhsFocusPriority { return lhsFocusPriority < rhsFocusPriority }
                }

                let lhsPriority = proceduralExerciseRolePriority(lhsRole)
                let rhsPriority = proceduralExerciseRolePriority(rhsRole)
                if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }

                return lhs.offset < rhs.offset
            }
            .map(\.element)

        return locked + orderedRemaining
    }

    func focusExerciseTargetCount(for intent: MusclePriorityIntent) -> Int {
        // EvidenceProfile.md SLOT-001 / VOL-001 [confidence: moderate]
        let exposures = max(1, intent.weeklyDayTarget)
        let slotDrivenTarget = Int(ceil(Double(intent.weeklyExerciseTarget) / Double(exposures)))
        // Set-arithmetic floor: enough exercises per exposure that the session's share of
        // the weekly direct-set target never forces a single exercise above ~4 sets.
        let setDrivenTarget = Int(ceil(intent.weeklyDirectSetTarget / Double(exposures) / 4.0))
        return max(1, min(3, max(slotDrivenTarget, setDrivenTarget)))
    }

    // MARK: - Within-Day Movement-Pattern Cap

    /// Movement pattern used for the within-day redundancy cap; nil when metadata has no
    /// usable pattern so unrecognized exercises never share one blocking bucket.
    func menuMovementPattern(forExerciseName name: String, muscleTarget: String) -> String? {
        let pattern = exerciseMetadata(forExerciseName: name, muscleTarget: muscleTarget)
            .movementPattern
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return pattern.isEmpty ? nil : pattern
    }

    /// Free-standing barbell squats — the axial-loaded, high-skill squat variants capped at
    /// ONE per session (SEQ-001). Machine/guided/implement squats (hack, pendulum, sissy,
    /// belt, Smith, goblet, landmine, dumbbell, kettlebell) are NOT free-barbell squats even
    /// though they share the "Squat" movement pattern, and leg presses live in the separate
    /// "Press" pattern entirely — none of those trip this cap.
    func isFreeBarbellSquat(exerciseName: String, muscleTarget: String) -> Bool {
        guard menuMovementPattern(forExerciseName: exerciseName, muscleTarget: muscleTarget) == "Squat" else {
            return false
        }
        let name = normalizeExerciseName(exerciseName)
        guard name.contains("squat") else { return false }
        let guidedOrImplementSignals = [
            "hack", "pendulum", "sissy", "belt", "smith", "machine",
            "goblet", "landmine", "dumbbell", "kettlebell"
        ]
        return !guidedOrImplementSignals.contains { name.contains($0) }
    }

    /// Wording that changes only how you HOLD a movement, not what the movement is.
    ///
    /// Deliberately NOT a general "these names look similar" list, and the exclusions are the
    /// load-bearing part. Stance words stay out because Standing and Seated Calf Raise train
    /// different muscles (gastrocnemius vs soleus). Unilateral words stay out because a
    /// single-leg or single-arm version is a genuinely different demand, not a relabelling.
    /// Implement words ("machine", "dumbbell", "cable") stay out because swapping the implement
    /// is normal, useful variation. Only grips and handles belong here.
    var gripVariantQualifiers: [String] {
        [
            "neutral grip", "wide grip", "close grip", "narrow grip", "reverse grip",
            "underhand", "overhand", "supinated", "pronated",
            "rope", "v bar", "ez bar", "straight bar"
        ]
    }

    /// An exercise name with its grip/handle wording removed, used ONLY to recognise two
    /// spellings of one movement inside a single session.
    func gripVariantStem(forExerciseName name: String) -> String {
        var words = normalizeExerciseName(name)
            .components(separatedBy: " ")
            .filter { !$0.isEmpty }

        for qualifier in gripVariantQualifiers {
            let phrase = qualifier.components(separatedBy: " ").filter { !$0.isEmpty }
            guard !phrase.isEmpty else { continue }
            // Never strip a name down to nothing or to a single generic word: what survives has
            // to still name a movement. "EZ-Bar Curl" reducing to "curl" would collide with
            // every other curl in the catalogue, which is the opposite of the intent.
            guard words.count > phrase.count + 1 else { continue }
            let lastStart = words.count - phrase.count
            guard let start = (0...lastStart).first(where: { index in
                Array(words[index..<(index + phrase.count)]) == phrase
            }) else { continue }
            words.removeSubrange(start..<(start + phrase.count))
        }

        return words.joined(separator: " ")
    }

    /// Whether two exercises are the same movement wearing two labels: same movement pattern,
    /// same primary muscles, and identical names once grip/handle wording is removed.
    ///
    /// Live example this exists for: a single Upper day shipped `Lat Pulldown` (3 sets) and
    /// `Neutral-Grip Lat Pulldown` (3 sets) back to back with identical reps, rest, tempo and
    /// effort target — six sets spent on one exercise while the same week contained no rowing
    /// at all. The two-per-pattern cap allowed it because they are exactly two.
    ///
    /// All three conditions are required. Pattern alone would block Standing + Seated Calf
    /// Raise; primary muscles alone would block a barbell and a machine version of the same
    /// press. The stem comparison is what separates "another way to train this" from "the same
    /// thing twice".
    func isGripVariantDuplicate(
        candidateName: String,
        candidateTarget: String,
        of otherName: String,
        otherTarget: String
    ) -> Bool {
        guard let candidatePattern = menuMovementPattern(
            forExerciseName: candidateName,
            muscleTarget: candidateTarget
        ), candidatePattern != "Unknown" else { return false }
        guard let otherPattern = menuMovementPattern(
            forExerciseName: otherName,
            muscleTarget: otherTarget
        ), candidatePattern == otherPattern else { return false }

        let candidateMetadata = exerciseMetadata(
            forExerciseName: candidateName,
            muscleTarget: candidateTarget
        )
        let otherMetadata = exerciseMetadata(
            forExerciseName: otherName,
            muscleTarget: otherTarget
        )
        let candidateAreas = Set(candidateMetadata.primaryAreas.map(normalizedPriorityText))
        guard !candidateAreas.isEmpty,
              candidateAreas == Set(otherMetadata.primaryAreas.map(normalizedPriorityText))
        else { return false }

        let candidateStem = gripVariantStem(forExerciseName: candidateName)
        guard !candidateStem.isEmpty else { return false }
        return candidateStem == gripVariantStem(forExerciseName: otherName)
    }

    /// A single session gets at most 2 exercises of the same movement pattern. This is the
    /// selection-time guard against menus like four vertical pulls or three flat presses in
    /// one day — previously only penalized during fatigue trimming, never prevented.
    ///
    /// Free-barbell squats carry a stricter cap of ONE (SEQ-001): two axial-loaded free
    /// squats back-to-back (e.g. Back Squat + Front Squat) are redundant quad stimulus at
    /// high skill and systemic-fatigue cost. Stable machine/guided squats and leg presses
    /// are exempt, so a barbell squat can still be paired with a hack squat or leg press.
    ///
    /// Grip variants of one movement are capped at ONE regardless of pattern budget — see
    /// `isGripVariantDuplicate`. Two of them are not two exercises.
    func dayPatternCapAllows(
        candidateName: String,
        candidateTarget: String,
        in selected: [(name: String, target: String)]
    ) -> Bool {
        let duplicatesAnExistingGrip = selected.contains { existing in
            isGripVariantDuplicate(
                candidateName: candidateName,
                candidateTarget: candidateTarget,
                of: existing.name,
                otherTarget: existing.target
            )
        }
        if duplicatesAnExistingGrip { return false }

        if isFreeBarbellSquat(exerciseName: candidateName, muscleTarget: candidateTarget) {
            let barbellSquatsAlready = selected.contains {
                isFreeBarbellSquat(exerciseName: $0.name, muscleTarget: $0.target)
            }
            if barbellSquatsAlready { return false }
        }

        guard let pattern = menuMovementPattern(forExerciseName: candidateName, muscleTarget: candidateTarget) else {
            return true
        }
        let matches = selected.filter {
            menuMovementPattern(forExerciseName: $0.name, muscleTarget: $0.target) == pattern
        }.count
        return matches < 2
    }

    func metadataFocusExerciseCatalog(for focusArea: String) -> [(name: String, target: String)] {
        let aliases = Set(stimulusAreaAliases(for: focusArea))
        guard !aliases.isEmpty else { return [] }
        // Catalog position is the tiebreak, because Swift's sort is NOT stable: entries
        // sharing a fatigueCost had unspecified relative order, so an edit that touched
        // neither the cost nor the catalog order could still reorder the day. Renaming
        // exercises surfaced this — the deterministic menu snapshot moved with a pure rename,
        // which means "deterministic generation" was resting on an implementation detail of
        // the sort. Ordering is now a property of the catalog, which is reviewable.
        return exerciseMetadataEntries
            .filter { !aliases.isDisjoint(with: Set($0.primaryAreas)) }
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.fatigueCost != rhs.element.fatigueCost {
                    return lhs.element.fatigueCost < rhs.element.fatigueCost
                }
                return lhs.offset < rhs.offset
            }
            .map { ($0.element.canonicalName, $0.element.primaryAreas.first ?? focusArea) }
    }

    func enforceFocusExerciseCoverage(
        _ selected: [(name: String, target: String)],
        targetCount: Int,
        focusIntent: MusclePriorityIntent,
        selectionLimit: Int,
        protectedPrefixCount: Int = 0,
        usedAcrossDays: Set<String> = [],
        avoidedExercises: Set<String> = [],
        selectionAllowed: (([(name: String, target: String)]) -> Bool)? = nil
    ) -> [(name: String, target: String)] {
        var result = selected

        func focusMatchCount(in exercises: [(name: String, target: String)]) -> Int {
            exercises.filter { exerciseMatchesTrainingIntent(name: $0.name, target: $0.target, intent: focusIntent) }.count
        }

        func injectFocusCandidates(from catalog: [(name: String, target: String)]) {
            let orderedCandidates = catalog.enumerated().sorted { lhs, rhs in
                let lhsUsed = usedAcrossDays.contains(normalizeExerciseName(lhs.element.name))
                let rhsUsed = usedAcrossDays.contains(normalizeExerciseName(rhs.element.name))
                if lhsUsed != rhsUsed { return !lhsUsed }
                return lhs.offset < rhs.offset
            }.map(\.element)

            for candidate in orderedCandidates {
                guard focusMatchCount(in: result) < targetCount else { return }
                guard exerciseMatchesTrainingIntent(name: candidate.name, target: candidate.target, intent: focusIntent) else { continue }
                let candidateKey = normalizeExerciseName(candidate.name)
                guard !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(candidate.name)) else { continue }
                guard !result.contains(where: { normalizeExerciseName($0.name) == candidateKey }) else { continue }
                guard dayPatternCapAllows(candidateName: candidate.name, candidateTarget: candidate.target, in: result) else { continue }

                var proposed = result
                if proposed.count >= selectionLimit {
                    guard let removalIndex = proposed.indices.reversed().first(where: { index in
                        index >= protectedPrefixCount &&
                        !exerciseMatchesTrainingIntent(name: proposed[index].name, target: proposed[index].target, intent: focusIntent)
                    }) else {
                        return
                    }
                    proposed.remove(at: removalIndex)
                }
                proposed.append(candidate)
                guard selectionAllowed?(proposed) ?? true else { continue }
                result = proposed
            }
        }

        injectFocusCandidates(from: priorityAccessoryCatalog(for: focusIntent))

        if focusMatchCount(in: result) < targetCount {
            injectFocusCandidates(from: metadataFocusExerciseCatalog(for: focusIntent.area))
        }

        return result
    }

    func enforceSupportExerciseCoverage(
        _ selected: [(name: String, target: String)],
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent],
        selectionLimit: Int,
        protectedPrefixCount: Int = 0,
        usedAcrossDays: Set<String> = [],
        avoidedExercises: Set<String> = [],
        selectionAllowed: (([(name: String, target: String)]) -> Bool)? = nil
    ) -> [(name: String, target: String)] {
        var result = selected

        for supportIntent in supportIntents {
            let alreadyCovered = result.contains {
                exerciseMatchesTrainingIntent(name: $0.name, target: $0.target, intent: supportIntent)
            }
            if alreadyCovered { continue }

            let catalogs: [[(name: String, target: String)]] = [
                priorityAccessoryCatalog(for: supportIntent),
                metadataFocusExerciseCatalog(for: supportIntent.area)
            ]

            var added = false
            for catalog in catalogs where !added {
                let orderedCandidates = catalog.enumerated().sorted { lhs, rhs in
                    let lhsUsed = usedAcrossDays.contains(normalizeExerciseName(lhs.element.name))
                    let rhsUsed = usedAcrossDays.contains(normalizeExerciseName(rhs.element.name))
                    if lhsUsed != rhsUsed { return !lhsUsed }
                    return lhs.offset < rhs.offset
                }.map(\.element)

                for candidate in orderedCandidates {
                    guard exerciseMatchesTrainingIntent(name: candidate.name, target: candidate.target, intent: supportIntent) else { continue }
                    let candidateKey = normalizeExerciseName(candidate.name)
                    guard !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(candidate.name)) else { continue }
                    guard !result.contains(where: { normalizeExerciseName($0.name) == candidateKey }) else { continue }
                    guard dayPatternCapAllows(candidateName: candidate.name, candidateTarget: candidate.target, in: result) else { continue }

                    var proposed = result
                    if proposed.count >= selectionLimit {
                        guard let removalIndex = proposed.indices.reversed().first(where: { index in
                            guard index >= protectedPrefixCount else { return false }
                            if let focusIntent,
                               exerciseMatchesTrainingIntent(
                                   name: proposed[index].name,
                                   target: proposed[index].target,
                                   intent: focusIntent
                               ) {
                                return false
                            }
                            return !supportIntents.contains { intent in
                                exerciseMatchesTrainingIntent(
                                    name: proposed[index].name,
                                    target: proposed[index].target,
                                    intent: intent
                                )
                            }
                        }) else {
                            break
                        }
                        proposed.remove(at: removalIndex)
                    }
                    proposed.append(candidate)
                    guard selectionAllowed?(proposed) ?? true else { continue }
                    result = proposed
                    added = true
                    break
                }
            }
        }

        return result
    }

    func balancedProceduralExercises(
        _ exercises: [WorkoutExerciseResponse],
        weekNumber: Int,
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent],
        targetFatigueCap: Int,
        menuLocked: Bool = false
    ) -> [WorkoutExerciseResponse] {
        var balanced = exercises

        if let focusIntent {
            if !menuLocked {
                let focusCap = blueprintAllocation(for: focusIntent).maxFocusSessionDirectSets
                balanced = rebalanceDirectSets(
                    in: balanced,
                    for: focusIntent,
                    allowedCap: focusCap
                )
                balanced = trimExcessPriorityExerciseMatches(
                    in: balanced,
                    for: focusIntent,
                    maxMatches: focusExerciseTargetCount(for: focusIntent)
                )
            }
        }

        if !menuLocked {
            for supportIntent in supportIntents {
                balanced = trimExcessPriorityExerciseMatches(
                    in: balanced,
                    for: supportIntent,
                    maxMatches: 1
                )
            }

            balanced = rebalanceDayFatigue(
                in: balanced,
                weekNumber: weekNumber,
                focusIntent: focusIntent,
                supportIntents: supportIntents,
                targetFatigueCap: targetFatigueCap
            )

            while balanced.count > 5 && estimatedDayFatigue(for: balanced) > targetFatigueCap {
                guard let removalIndex = fatigueTrimCandidateIndex(
                    in: balanced,
                    focusIntent: focusIntent,
                    supportIntents: supportIntents
                ) else {
                    break
                }
                balanced.remove(at: removalIndex)
            }

        } else {
            balanced = setOnlyFatigueRebalance(
                balanced,
                weekNumber: weekNumber,
                focusIntent: focusIntent,
                supportIntents: supportIntents,
                targetFatigueCap: targetFatigueCap
            )
        }

        return balanced
    }

    func setOnlyFatigueRebalance(
        _ exercises: [WorkoutExerciseResponse],
        weekNumber: Int,
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent],
        targetFatigueCap: Int
    ) -> [WorkoutExerciseResponse] {
        var balanced = exercises

        while estimatedDayFatigue(for: balanced) > targetFatigueCap {
            guard let idx = volumeReductionCandidateIndex(
                in: balanced, weekNumber: weekNumber,
                focusIntent: focusIntent, supportIntents: supportIntents
            ) else { break }
            guard balanced[idx].sets > minimumSetFloor(for: balanced[idx]) else { break }
            balanced[idx] = exerciseResponse(balanced[idx], withSets: balanced[idx].sets - 1)
        }

        return balanced
    }

    func trimExcessPriorityExerciseMatches(
        in exercises: [WorkoutExerciseResponse],
        for intent: MusclePriorityIntent,
        maxMatches: Int
    ) -> [WorkoutExerciseResponse] {
        guard maxMatches >= 0 else { return exercises }

        var trimmed = exercises
        let minimumExerciseCount = 5

        func matchingIndices(in source: [WorkoutExerciseResponse]) -> [Int] {
            source.indices.filter { index in
                directPrioritySetContribution(
                    exerciseName: source[index].exerciseName,
                    muscleTarget: source[index].muscleTarget,
                    intent: intent,
                    sets: source[index].sets
                ) > 0
            }
        }

        while matchingIndices(in: trimmed).count > maxMatches, trimmed.count > minimumExerciseCount {
            let candidates = matchingIndices(in: trimmed)
            guard let removalIndex = candidates.max(by: { lhs, rhs in
                priorityExerciseRemovalScore(
                    for: trimmed[lhs],
                    at: lhs,
                    intent: intent
                ) < priorityExerciseRemovalScore(
                    for: trimmed[rhs],
                    at: rhs,
                    intent: intent
                )
            }) else {
                break
            }
            trimmed.remove(at: removalIndex)
        }

        return trimmed
    }

    func priorityExerciseRemovalScore(
        for exercise: WorkoutExerciseResponse,
        at index: Int,
        intent: MusclePriorityIntent
    ) -> Int {
        let role = proceduralExerciseRole(for: exercise.exerciseName, muscleTarget: exercise.muscleTarget)
        let kind = focusStimulusKind(
            exerciseName: exercise.exerciseName,
            muscleTarget: exercise.muscleTarget,
            focusArea: intent.area
        )

        var score = index * 10
        score += exercise.sets * 2

        switch kind {
        case .support:
            score += 20
        case .secondary:
            score += 10
        case .prime:
            score -= 20
        case .none:
            score += 30
        }

        switch role {
        case .accessory:
            score += 8
        case .secondary:
            score += 4
        case .anchor:
            score -= 8
        case .core:
            score += 2
        }

        return score
    }

    func estimatedDayFatigue(for exercises: [WorkoutExerciseResponse]) -> Int {
        exercises.reduce(0) { partialResult, exercise in
            partialResult + fatigueContribution(for: exercise, metadata: exerciseMetadata(for: exercise))
        }
    }

    func fatigueTrimCandidateIndex(
        in exercises: [WorkoutExerciseResponse],
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent]
    ) -> Int? {
        let patternCounts = Dictionary(grouping: exercises.indices, by: { index in
            exerciseMetadata(for: exercises[index]).movementPattern
        }).mapValues(\.count)

        return exercises.indices.max { lhs, rhs in
            removalPriority(
                for: exercises[lhs],
                at: lhs,
                within: exercises,
                patternCounts: patternCounts,
                focusIntent: focusIntent,
                supportIntents: supportIntents
            ) < removalPriority(
                for: exercises[rhs],
                at: rhs,
                within: exercises,
                patternCounts: patternCounts,
                focusIntent: focusIntent,
                supportIntents: supportIntents
            )
        }
    }

    func removalPriority(
        for exercise: WorkoutExerciseResponse,
        at index: Int,
        within exercises: [WorkoutExerciseResponse],
        patternCounts: [String: Int],
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent]
    ) -> Int {
        let metadata = exerciseMetadata(for: exercise)
        let role = proceduralExerciseRole(for: exercise.exerciseName, muscleTarget: exercise.muscleTarget)
        let focusKind = focusIntent.map {
            focusStimulusKind(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                focusArea: $0.area
            )
        } ?? .none
        let supportsCompanionPriority = supportIntents.contains { intent in
            directPrioritySetContribution(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                intent: intent,
                sets: exercise.sets
            ) > 0
        }

        var score = index

        switch focusKind {
        case .none:
            score += 10
        case .support:
            score += 7
        case .secondary:
            score += 3
        case .prime:
            score -= 12
        }

        if supportsCompanionPriority {
            score -= 6
        }

        if patternCounts[metadata.movementPattern, default: 0] > 1 {
            score += 8
        }

        switch role {
        case .anchor:
            score += metadata.fatigueCost >= 3 ? 9 : 4
        case .secondary:
            score += 5
        case .accessory:
            score += 2
        case .core:
            score += 1
        }

        if metadata.primaryAreas.contains("Upper Chest"),
           exercises.contains(where: { other in
               other.exerciseName != exercise.exerciseName
                   && exerciseMetadata(for: other).primaryAreas.contains("Upper Chest")
           }) {
            score += 4
        }

        if metadata.primaryAreas.contains("Quads"),
           metadata.movementPattern == "Squat",
           exercises.contains(where: { other in
               other.exerciseName != exercise.exerciseName
                   && exerciseMetadata(for: other).movementPattern == "Squat"
           }) {
            score += 5
        }

        return score
    }

    func rebalanceDirectSets(
        in exercises: [WorkoutExerciseResponse],
        for intent: MusclePriorityIntent,
        allowedCap: Double
    ) -> [WorkoutExerciseResponse] {
        var rebalanced = exercises

        while totalDirectSets(in: rebalanced, for: intent) > allowedCap + 0.01 {
            let candidateIndices = rebalanced.indices.filter { index in
                directPrioritySetContribution(
                    exerciseName: rebalanced[index].exerciseName,
                    muscleTarget: rebalanced[index].muscleTarget,
                    intent: intent,
                    sets: rebalanced[index].sets
                ) > 0 && rebalanced[index].sets > minimumSetFloor(for: rebalanced[index])
            }

            guard let reductionIndex = candidateIndices.max(by: { lhs, rhs in
                directSetReductionPriority(
                    for: rebalanced[lhs],
                    index: lhs,
                    focusArea: intent.area
                ) < directSetReductionPriority(
                    for: rebalanced[rhs],
                    index: rhs,
                    focusArea: intent.area
                )
            }) else {
                break
            }

            let updatedSets = rebalanced[reductionIndex].sets - 1
            rebalanced[reductionIndex] = exerciseResponse(
                rebalanced[reductionIndex],
                withSets: updatedSets
            )
        }

        return rebalanced
    }

    func rebalanceDayFatigue(
        in exercises: [WorkoutExerciseResponse],
        weekNumber: Int,
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent],
        targetFatigueCap: Int
    ) -> [WorkoutExerciseResponse] {
        var rebalanced = exercises

        while estimatedDayFatigue(for: rebalanced) > targetFatigueCap {
            guard let reductionIndex = volumeReductionCandidateIndex(
                in: rebalanced,
                weekNumber: weekNumber,
                focusIntent: focusIntent,
                supportIntents: supportIntents
            ) else {
                break
            }

            let minimumSets = minimumSetFloor(for: rebalanced[reductionIndex])
            if rebalanced[reductionIndex].sets > minimumSets {
                let updatedSets = rebalanced[reductionIndex].sets - 1
                rebalanced[reductionIndex] = exerciseResponse(
                    rebalanced[reductionIndex],
                    withSets: updatedSets
                )
                continue
            }

            if weekNumber > 1 && rebalanced.count > 5 {
                rebalanced.remove(at: reductionIndex)
                continue
            }

            break
        }

        return rebalanced
    }

    func volumeReductionCandidateIndex(
        in exercises: [WorkoutExerciseResponse],
        weekNumber: Int,
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent]
    ) -> Int? {
        let canRemoveExercise = weekNumber > 1 && exercises.count > 5
        let candidateIndices = exercises.indices.filter { index in
            exercises[index].sets > minimumSetFloor(for: exercises[index]) || canRemoveExercise
        }

        return candidateIndices.max { lhs, rhs in
            volumeReductionPriority(
                for: exercises[lhs],
                index: lhs,
                focusIntent: focusIntent,
                supportIntents: supportIntents
            ) < volumeReductionPriority(
                for: exercises[rhs],
                index: rhs,
                focusIntent: focusIntent,
                supportIntents: supportIntents
            )
        }
    }

    func volumeReductionPriority(
        for exercise: WorkoutExerciseResponse,
        index: Int,
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent]
    ) -> Int {
        let metadata = exerciseMetadata(for: exercise)
        let role = proceduralExerciseRole(for: exercise.exerciseName, muscleTarget: exercise.muscleTarget)
        let isFocusDirect = focusIntent.map {
            directPrioritySetContribution(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                intent: $0,
                sets: exercise.sets
            ) > 0
        } ?? false
        let isSupportDirect = supportIntents.contains { intent in
            directPrioritySetContribution(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                intent: intent,
                sets: exercise.sets
            ) > 0
        }

        var score = index
        if !isFocusDirect { score += 12 } else { score -= 10 }
        if !isSupportDirect { score += 4 } else { score -= 4 }
        score += exercise.sets
        score += metadata.fatigueCost * 4

        switch role {
        case .anchor:
            score += 8
        case .secondary:
            score += 5
        case .accessory:
            score += 2
        case .core:
            score += 1
        }

        return score
    }

    func totalDirectSets(in exercises: [WorkoutExerciseResponse], for intent: MusclePriorityIntent) -> Double {
        exercises.reduce(0) { partialResult, exercise in
            partialResult + directPrioritySetContribution(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                intent: intent,
                sets: exercise.sets
            )
        }
    }

    func directPrioritySetContribution(
        exerciseName: String,
        muscleTarget: String,
        intent: MusclePriorityIntent,
        sets: Int
    ) -> Double {
        let exercise = WorkoutExerciseResponse(
            exerciseName: exerciseName,
            sets: sets,
            reps: "",
            tempo: "",
            restSeconds: 0,
            notes: "",
            muscleTarget: muscleTarget
        )
        return directSetCredit(for: exercise, area: intent.area)
    }

    func directSetReductionPriority(
        for exercise: WorkoutExerciseResponse,
        index: Int,
        focusArea: String
    ) -> Int {
        let role = proceduralExerciseRole(for: exercise.exerciseName, muscleTarget: exercise.muscleTarget)
        let kind = focusStimulusKind(
            exerciseName: exercise.exerciseName,
            muscleTarget: exercise.muscleTarget,
            focusArea: focusArea
        )

        var score = index + exercise.sets
        switch kind {
        case .prime:
            score -= 8
        case .secondary:
            score += 4
        case .support:
            score += 10
        case .none:
            score += 12
        }

        switch role {
        case .anchor:
            score += 6
        case .secondary:
            score += 3
        case .accessory:
            score += 1
        case .core:
            score += 0
        }

        return score
    }

    func minimumSetFloor(for exercise: WorkoutExerciseResponse) -> Int {
        minimumSetFloor(
            forExerciseName: exercise.exerciseName,
            muscleTarget: exercise.muscleTarget
        )
    }

    /// The floor depends only on the exercise's ROLE, so the set count is irrelevant. The dose
    /// gates need it per candidate and must not pay to build a full `WorkoutExerciseResponse`
    /// (rep/tempo/rest strings) just to read a name and a target.
    func minimumSetFloor(forExerciseName exerciseName: String, muscleTarget: String) -> Int {
        switch proceduralExerciseRole(for: exerciseName, muscleTarget: muscleTarget) {
        case .anchor:
            return 3
        case .secondary:
            return 2
        case .accessory, .core:
            return 2
        }
    }

    /// The floor for a given week. The deload runs two sets of everything, main lifts included
    /// (DEL-001), so a main lift's usual three-set floor does not apply there.
    func minimumSetFloor(for exercise: WorkoutExerciseResponse, weekNumber: Int) -> Int {
        let floor = minimumSetFloor(for: exercise)
        return MesocyclePhase.isDeloadWeek(weekNumber) ? min(floor, 2) : floor
    }

    /// The deload's own priority targets, from the menu it actually planned.
    ///
    /// The loading-week target (12 sets for a High priority) is not the goal of a deload, and
    /// leaving it in place made the AI, the notes and the validator all grade a correct deload as a
    /// shortfall. The target becomes what the two-set menu delivers, but never under half the
    /// loading target: below that the week has dropped the priority rather than rested it, and
    /// the ordinary "missed its direct-set target" finding should still fire.
    func deloadBlueprint(_ blueprint: ProgramBlueprint, deliveredBy menus: [[PreSelectedExercise]]) -> ProgramBlueprint {
        let accounting = weeklyExerciseAccounting(for: menus, blueprint: blueprint).exercises
        let allocations = blueprint.priorityAllocations.enumerated().map { index, allocation -> BlueprintPriorityAllocation in
            var direct = 0.0
            var weighted = 0.0
            for day in menus.indices {
                for slot in menus[day].indices {
                    let sets = Double(menus[day][slot].prescribedSets)
                    direct += sets * accounting[day][slot].unitDirect[index]
                    weighted += sets * accounting[day][slot].unitWeighted[index]
                }
            }
            func deloadTarget(_ loading: Double, delivered: Double) -> Double {
                min(loading, max(loading * 0.5, delivered))
            }
            return BlueprintPriorityAllocation(
                area: allocation.area,
                priorityLevel: allocation.priorityLevel,
                rationale: allocation.rationale,
                targetFrequency: allocation.targetFrequency,
                targetExerciseSlots: allocation.targetExerciseSlots,
                directSetTarget: deloadTarget(allocation.directSetTarget, delivered: direct),
                weightedStimulusTarget: deloadTarget(allocation.weightedStimulusTarget, delivered: weighted),
                maxPerSessionDirectSets: allocation.maxPerSessionDirectSets,
                maxFocusSessionDirectSets: allocation.maxFocusSessionDirectSets,
                preferredStyles: allocation.preferredStyles,
                preferredMovementPatterns: allocation.preferredMovementPatterns,
                volumeBias: allocation.volumeBias,
                directWorkBias: allocation.directWorkBias
            )
        }
        return ProgramBlueprint(
            evidenceVersion: blueprint.evidenceVersion,
            splitRecommendation: blueprint.splitRecommendation,
            weeklyTrainingDays: blueprint.weeklyTrainingDays,
            priorityAllocations: allocations,
            dayPlans: blueprint.dayPlans,
            topLeverageChange: blueprint.topLeverageChange,
            posturalFocus: blueprint.posturalFocus,
            injuryRiskFocus: blueprint.injuryRiskFocus,
            programmingNotes: blueprint.programmingNotes,
            calibration: blueprint.calibration,
            isDeloadDose: true
        )
    }

    func proceduralExerciseRole(for exerciseName: String, muscleTarget: String) -> ProceduralExerciseRole {
        let metadata = exerciseMetadata(
            forExerciseName: exerciseName,
            muscleTarget: muscleTarget
        )

        if isDirectCoreHypertrophyMovement(
            exerciseName: exerciseName,
            muscleTarget: muscleTarget,
            reps: ""
        ) {
            return .core
        }
        if metadata.fatigueCost >= 3 {
            return .anchor
        }
        if metadata.fatigueCost == 2 {
            return .secondary
        }
        return .accessory
    }

    func proceduralExerciseRolePriority(_ role: ProceduralExerciseRole) -> Int {
        switch role {
        case .anchor: return 0
        case .secondary: return 1
        case .accessory: return 2
        case .core: return 3
        }
    }

    func orderedExerciseCatalog(
        for style: String,
        focusIntent: MusclePriorityIntent?,
        selectionContext: ExerciseSelectionContext? = nil
    ) -> [(name: String, target: String)] {
        let catalog = exerciseCatalog(for: style)
        guard let focusIntent else {
            // A day without a focus muscle used to skip the pain check entirely, because the check
            // lives in the focus ranking below. Keep the catalogue's own order and move only the
            // riskier shoulder movements the report reaches behind everything else.
            guard let selectionContext,
                  hasShoulderRisk(injuryRiskFocus: selectionContext.injuryRiskFocus) else { return catalog }
            func isRiskyAndReported(_ item: (name: String, target: String)) -> Bool {
                let metadata = exerciseMetadata(forExerciseName: item.name, muscleTarget: item.target)
                // 3 and up is every vertical press, dip and upright row.
                return (metadata.shoulderRisk >= 3 || metadata.avoidContexts.contains("shoulder_risk"))
                    && reportedShoulderPainImplicates(exerciseName: item.name, muscleTarget: item.target,
                                                      injuryRiskFocus: selectionContext.injuryRiskFocus)
            }
            return catalog.filter { !isRiskyAndReported($0) } + catalog.filter(isRiskyAndReported)
        }

        return catalog
            .enumerated()
            .sorted { lhs, rhs in
                let lhsFocusPriority = focusOrderingPriority(
                    exerciseName: lhs.element.name,
                    muscleTarget: lhs.element.target,
                    focusArea: focusIntent.area
                )
                let rhsFocusPriority = focusOrderingPriority(
                    exerciseName: rhs.element.name,
                    muscleTarget: rhs.element.target,
                    focusArea: focusIntent.area
                )
                if lhsFocusPriority != rhsFocusPriority { return lhsFocusPriority < rhsFocusPriority }
                if let selectionContext {
                    let lhsScore = exerciseSelectionScore(
                        exerciseName: lhs.element.name,
                        muscleTarget: lhs.element.target,
                        focusIntent: focusIntent,
                        selectionContext: selectionContext
                    )
                    let rhsScore = exerciseSelectionScore(
                        exerciseName: rhs.element.name,
                        muscleTarget: rhs.element.target,
                        focusIntent: focusIntent,
                        selectionContext: selectionContext
                    )
                    if lhsScore != rhsScore { return lhsScore > rhsScore }
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    func orderedGenericExerciseCatalog(
        focusIntent: MusclePriorityIntent?,
        selectionContext: ExerciseSelectionContext? = nil
    ) -> [(name: String, target: String)] {
        let catalog = genericExerciseCatalog()
        guard let focusIntent else { return catalog }

        return catalog
            .enumerated()
            .sorted { lhs, rhs in
                let lhsFocusPriority = focusOrderingPriority(
                    exerciseName: lhs.element.name,
                    muscleTarget: lhs.element.target,
                    focusArea: focusIntent.area
                )
                let rhsFocusPriority = focusOrderingPriority(
                    exerciseName: rhs.element.name,
                    muscleTarget: rhs.element.target,
                    focusArea: focusIntent.area
                )
                if lhsFocusPriority != rhsFocusPriority { return lhsFocusPriority < rhsFocusPriority }
                if let selectionContext {
                    let lhsScore = exerciseSelectionScore(
                        exerciseName: lhs.element.name,
                        muscleTarget: lhs.element.target,
                        focusIntent: focusIntent,
                        selectionContext: selectionContext
                    )
                    let rhsScore = exerciseSelectionScore(
                        exerciseName: rhs.element.name,
                        muscleTarget: rhs.element.target,
                        focusIntent: focusIntent,
                        selectionContext: selectionContext
                    )
                    if lhsScore != rhsScore { return lhsScore > rhsScore }
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    func exerciseSelectionScore(
        exerciseName: String,
        muscleTarget: String,
        focusIntent: MusclePriorityIntent?,
        selectionContext: ExerciseSelectionContext
    ) -> Int {
        let metadata = exerciseMetadata(
            forExerciseName: exerciseName,
            muscleTarget: muscleTarget
        )
        var score = 0

        if let focusIntent {
            switch focusStimulusKind(
                exerciseName: exerciseName,
                muscleTarget: muscleTarget,
                focusArea: focusIntent.area
            ) {
            case .prime:
                score += 30
            case .secondary:
                score += 20
            case .support:
                score += 8
            case .none:
                break
            }
        }

        if metadata.preferredContexts.contains("hypertrophy") {
            score += 8
        }

        if selectionContext.calibration.recoveryConstrained {
            score -= metadata.systemicFatigue * 4
            if metadata.preferredContexts.contains("shift_work_friendly") {
                score += 10
            }
            if metadata.avoidContexts.contains("shift_work_friendly") {
                score -= 12
            }
        } else {
            score -= metadata.systemicFatigue * 2
        }

        if selectionContext.calibration.lowPerformanceDataQuality {
            score -= metadata.stabilityDemand * 4
            if metadata.preferredContexts.contains("low_data_quality") {
                score += 8
            }
            if metadata.avoidContexts.contains("low_data_quality") {
                score -= 8
            }
        }

        // Promoting a shoulder-friendly option costs no other movement anything, so it stays on
        // the broad gate. PENALISING is the half that must be earned: it is applied only to
        // movements the lifter's own report actually implicates. See
        // `reportedShoulderPainImplicates`.
        if hasShoulderRisk(injuryRiskFocus: selectionContext.injuryRiskFocus),
           metadata.preferredContexts.contains("shoulder_risk")
            || metadata.preferredContexts.contains("shoulder_friendly") {
            score += 10
        }
        if reportedShoulderPainImplicates(
            exerciseName: exerciseName,
            muscleTarget: muscleTarget,
            injuryRiskFocus: selectionContext.injuryRiskFocus
        ) {
            score -= metadata.shoulderRisk * 5
            if metadata.avoidContexts.contains("shoulder_risk") {
                score -= 14
            }
        }

        if let focusIntent,
           normalizedPriorityText(focusIntent.area).contains("lateral delt"),
           metadata.preferredContexts.contains("lateral_delt_priority") {
            score += 12
        }

        if canonicalTrainingStyle(selectionContext.style) == "Arms" {
            if metadata.avoidContexts.contains("arms_pump_day") {
                score -= 12
            }
            if metadata.exerciseClass == "Isolation" {
                score += 6
            }
            // Rescued from the deleted short-session block, which gated this on the day's clock.
            // The gate was wrong but the preference was not: that block only ever fired on Arms
            // days, because Arms is the one style whose session cap sits at or below 60, so this
            // was in practice an Arms-day rule wearing a clock's clothes. Systemically fatiguing
            // work is a poor fit for a pump-biased arm day for RECOVERY reasons that have nothing
            // to do with how long the session runs, so it moves to the gate that actually
            // described it. Removing the clock should not have quietly cost a recovery
            // preference; an audit caught that it had.
            score -= max(0, metadata.systemicFatigue - 1) * 2
        }

        if metadata.exerciseClass == "Heavy Compound" && selectionContext.calibration.lowPerformanceDataQuality {
            score -= 6
        }

        return score
    }

    /// Whether the lifter's OWN report implicates THIS movement.
    ///
    /// `hasShoulderRisk` answers "is there a shoulder problem at all", and that is the wrong
    /// question to ask about an individual exercise. Asking it anyway did real damage: one
    /// sentence about shoulder pain switched on a blanket penalty driven by a hardcoded keyword
    /// list, so movements the lifter had never mentioned were pushed down the catalogue and
    /// flagged by the validator. On the 2026-09-08 week that list cost "Dip (Assisted or
    /// Weighted)" 34 points of selection score and produced a finding about it, for a lifter whose
    /// report names only overhead pressing. His instruction is exact: "dips don't bother it. Don't
    /// attack exercises that I don't mark or talk about hurting."
    ///
    /// So caution is per-movement and evidence-bound. A movement is implicated only when his own
    /// words name it — by name, or by the family the movement belongs to. Anything he has actually
    /// MARKED in the app is a separate and stronger channel that already worked: a `.skippedPain`
    /// log becomes `painExercises`, which `preSelectedExerciseMenu` excludes outright.
    ///
    /// The families are deliberately small and literal. This reads a sentence a language model
    /// wrote about a body part; inferring beyond what it says is how the blanket penalty happened.
    ///
    /// Matching is whole-token (`containsPluralTolerantPriorityPhrase`), never raw substring.
    /// An earlier version of this comment argued a substring test was tolerable because "the
    /// direction of the error is one extra movement treated carefully". That was wrong, and
    /// wrong in the dangerous direction. The same phrase list is what `reportNamesAnyMovement`
    /// asks "did he name a movement at all", so a phrase matching by accident does not add
    /// caution — it SUBTRACTS it, by making a vague report look specific and switching off the
    /// general fallback. "narrowing of the subacromial space" is ordinary impingement language
    /// and contains the substring "row"; under the old test it cleared every press and
    /// implicated every row.
    ///
    /// They are keyed off `movementPattern`, so a pattern with no family here can only be reached
    /// by name. The catalogue's shoulder-relevant patterns are covered — Vertical Press, Incline
    /// Press, Horizontal Press, Close-Grip Press, Dip, Upright Row, Lateral Raise, and Fly (which
    /// also catches "Rear Delt Fly"). The generic "Press" pattern is deliberately NOT given a
    /// family: a bare "press" phrase would match almost any report mentioning pressing and would
    /// re-create the blanket behaviour through the widest possible door. Adding a family is the
    /// right response to a real report this failed to match, never to a hypothetical one.
    /// - Parameter treatAsMovementPattern: overrides the pattern the metadata would infer. Pass it
    ///   where the CALLER already knows the family — a validator whose own keyword list defines
    ///   one — because inference from a model-invented name is unreliable in exactly the cases a
    ///   shoulder rule must not miss. "Behind-the-Neck Lat Pulldown" infers as a Vertical Pull,
    ///   and "Push Press" carrying `muscleTarget: "Triceps"` infers as a Close-Grip Press; both
    ///   would then match no family and the caution would vanish with no trace. A shoulder rule
    ///   failing OPEN is the one direction this must never fail in.
    func reportedShoulderPainImplicates(
        exerciseName: String,
        muscleTarget: String,
        injuryRiskFocus: String,
        treatAsMovementPattern: String? = nil
    ) -> Bool {
        guard hasShoulderRisk(injuryRiskFocus: injuryRiskFocus) else { return false }

        let reported = normalizedPriorityText(shoulderMovementMatchingText(injuryRiskFocus))
        let metadata = exerciseMetadata(forExerciseName: exerciseName, muscleTarget: muscleTarget)

        // Named outright ("dips hurt", "the overhead press bothers my shoulder").
        //
        // The empty filter stays, now belt-and-braces rather than the only guard. It was written
        // against `containsAny`, a raw substring test where Swift's `String.contains("")` is TRUE
        // — a blank name matched every report ever written and implicated the movement
        // unconditionally. `containsPluralTolerantPriorityPhrase` refuses an empty token list
        // outright, so the hole is closed twice. A blank name is reachable either way:
        // `exerciseMetadata`'s fallback sets `canonicalName` to whatever name it was handed, so a
        // model response with an empty name propagates one.
        let namedOutright = [
            normalizedPriorityText(metadata.canonicalName),
            normalizedPriorityText(exerciseName)
        ].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if containsPluralTolerantPriorityPhrase(in: reported, keywords: namedOutright) {
            return true
        }

        let pattern = normalizedPriorityText(treatAsMovementPattern ?? metadata.movementPattern)
        let familyPhrases = shoulderFamilyPhrases(forMovementPattern: pattern)
        if !familyPhrases.isEmpty,
           containsPluralTolerantPriorityPhrase(in: reported, keywords: familyPhrases) {
            return true
        }

        // A report that describes a shoulder problem but names NO movement falls back to the broad
        // behaviour, and this is the most important line in the function.
        //
        // `hasShoulderRisk`'s first arm matches pure diagnoses — "shoulder impingement", "rotator
        // cuff", "labral", "ac joint", "internal rotation", "upper crossed", "shoulder health" —
        // none of which contains a movement word. Without this, such a report matched no family
        // and no name, so this returned false for EVERY exercise in the catalogue and switched off
        // all five gated rules at once. That is the fail-open direction the override above exists
        // to prevent, arriving through the front door instead. `InjuryTimeAndSessionBudgetTests`
        // lists five reports that must register and four of them are exactly this shape.
        //
        // The owner's instruction is about SPECIFICITY, not about doing less: he objected to dips
        // being penalised by a report that named only overhead pressing. When his report names no
        // movement at all there is nothing to be specific about, so the app is cautious generally —
        // which is the behaviour he never objected to. Be specific when he was specific; be
        // general when he was not.
        guard reportNamesAnyMovement(reported) else { return true }
        return false
    }

    /// Everyday phrases a lifter might use for the movement family a pattern belongs to.
    ///
    /// Keyed off `movementPattern`, so a pattern absent from this table can only be reached by
    /// exact name. Two audits have found gaps here, both in the same direction — a genuine
    /// complaint reaching nothing — so the table now covers every shoulder-relevant pattern the
    /// catalogue declares AND every one `inferredExerciseMetadata` can invent, including its
    /// "Shoulder" and "Rear Delt" catch-alls.
    ///
    /// The generic "Press" pattern is deliberately absent. A bare "press" phrase would match
    /// almost any report that mentions pressing at all, which is the blanket behaviour this whole
    /// mechanism exists to end, entering through the widest door available.
    func shoulderFamilyPhrases(forMovementPattern pattern: String) -> [String] {
        if pattern.contains("vertical press") {
            return [
                "overhead press", "overhead pressing", "press overhead", "pressing overhead",
                "shoulder press", "military press", "strict press", "vertical press", "overhead"
            ]
        }
        if pattern.contains("landmine press") {
            return ["landmine"]
        }
        if pattern.contains("dip") {
            return ["dip"]
        }
        if pattern.contains("upright row") {
            return ["upright row"]
        }
        if pattern.contains("close-grip press") {
            return ["close grip", "close-grip"]
        }
        if pattern.contains("incline press") {
            return ["incline press", "incline pressing", "incline bench"]
        }
        if pattern.contains("horizontal press") {
            return ["bench press", "bench pressing", "horizontal press", "flat press"]
        }
        if pattern.contains("lateral raise") {
            return ["lateral raise", "side raise"]
        }
        // Checked before "fly" and "row", because both catalogue rear-delt patterns are named
        // "Rear Delt Fly" and "Rear Delt Row" and would otherwise be claimed by the generic
        // branch. The family therefore has to carry BOTH movement vocabularies, or a report
        // saying "flyes hurt" or "rows hurt" would reach neither.
        if pattern.contains("rear delt") {
            return [
                "rear delt", "rear deltoid", "reverse fly", "reverse flye",
                "fly", "flye", "flies", "row", "rowing"
            ]
        }
        if pattern.contains("face pull") {
            return ["face pull"]
        }
        if pattern.contains("scapular raise") {
            return ["pull apart", "pull-apart", "y raise", "y-raise", "scapular"]
        }
        if pattern.contains("pullover") {
            return ["pullover", "straight arm", "straight-arm"]
        }
        if pattern.contains("vertical pull") {
            return ["pulldown", "pull down", "pull up", "pull-up", "chin up", "chin-up"]
        }
        if pattern.contains("row") {
            return ["row", "rowing"]
        }
        if pattern.contains("fly") {
            // "flies" is listed because it is IRREGULAR. The plural tolerance in
            // `containsPluralTolerantPriorityPhrase` adds "s" or "es" to the last token, which
            // reaches "flys" and "flyes" and never reaches the spelling most people write.
            return ["fly", "flye", "flies", "pec deck"]
        }
        // The inferred catch-all for anything whose name or target says shoulder or delt.
        if pattern.contains("shoulder") {
            return ["shoulder", "delt"]
        }
        return []
    }

    /// Whether a shoulder report names ANY movement, in any family.
    ///
    /// This is what separates "my shoulder hurts when I press overhead" from "rotator cuff
    /// irritation". The first is specific and caution should follow it; the second names no
    /// movement, so there is nothing to narrow to.
    func reportNamesAnyMovement(_ normalizedReport: String) -> Bool {
        let report = shoulderMovementMatchingText(normalizedReport)
        return containsPluralTolerantPriorityPhrase(in: report, keywords: shoulderSpecificMovementPhrases())
    }

    private func shoulderMovementMatchingText(_ report: String) -> String {
        guard report.range(of: "no pain on ", options: .caseInsensitive) != nil else { return report }
        return ShoulderSymptomText.movementMatchingText(report, movementPhrases: shoulderSpecificMovementPhrases())
    }

    private func shoulderSpecificMovementPhrases() -> [String] {
        // Joint and muscle words are stripped out, and getting this wrong silently undoes the
        // fallback it exists to trigger. `shoulderFamilyPhrases` gives the "Shoulder" catch-all
        // pattern the phrases "shoulder" and "delt" — correct there, because a movement whose
        // pattern IS "Shoulder" is reached by a report naming the shoulder. Left in this union
        // they are fatal: `hasShoulderRisk` already requires the report to name the joint, so
        // EVERY report that gets this far contains "shoulder" or "delt", this would always return
        // true, the fallback would never fire, and the fail-open hole would still be open behind
        // a fix that looked like it closed it. Same for "rear delt" and "rear deltoid", which name
        // a muscle rather than a movement.
        // "scapular" and "straight arm" are the same trap one word further out, and both are
        // ordinary in a POSTURE analysis: "scapular dyskinesis", "poor scapular control", "pain
        // with straight arm elevation". Each names anatomy or a position, not a movement, yet
        // each sits in a real family here ("Scapular Raise", "Pullover"). Left in this union they
        // make a diagnosis-only report read as specific, and caution then narrows onto band
        // pull-aparts and Y-raises — the two corrective movements a hurting shoulder most wants —
        // while clearing every press. They stay in their families, where a report naming them
        // SHOULD reach those movements; they are only disqualified from proving specificity.
        // "overhead" is the same trap again and the most common of all of them. It is a
        // POSITION, not a lift: "pain with overhead reaching", "provoked by overhead activity",
        // "limits overhead range" are all ordinary shoulder prose that name no exercise. Left in
        // this union they made such a report read as SPECIFIC, so caution narrowed to the
        // shoulder press and cleared the other fifteen movements — dips and lateral raises with
        // them. It stays in the Vertical Press family, so "overhead press" and "pressing
        // overhead" still narrow exactly as before; only the bare word stops counting as proof.
        let jointAndMuscleWords: Set<String> = [
            "shoulder", "delt", "rear delt", "rear deltoid",
            "scapular", "straight arm", "straight-arm", "overhead"
        ]
        let movementPhrases = [
            "Vertical Press", "Landmine Press", "Dip", "Upright Row", "Close-Grip Press",
            "Incline Press", "Horizontal Press", "Lateral Raise", "Rear Delt", "Face Pull",
            "Scapular Raise", "Pullover", "Vertical Pull", "Row", "Fly", "Shoulder"
        ]
        .flatMap { shoulderFamilyPhrases(forMovementPattern: normalizedPriorityText($0)) }
        .filter { !jointAndMuscleWords.contains($0) }
        return movementPhrases
    }

    /// Whether the analysis's injury field describes a shoulder the week must work around.
    ///
    /// Whether there is a shoulder problem AT ALL. It is no longer the single gate for shoulder
    /// caution, and the difference matters: asking this question of an individual exercise is what
    /// let one sentence about a shoulder penalise movements the lifter had never mentioned.
    /// Anything that acts AGAINST a specific movement now goes through
    /// `reportedShoulderPainImplicates`, which asks whether his own words reach that movement.
    ///
    /// What hangs off this broad gate directly: the +10 preference for shoulder-friendly options
    /// during selection, `avoidEndRangeShoulder` in the fallback's cue generation, and
    /// `validateInjuryRiskAlignment`, which consults it before its own per-movement check.
    ///
    /// Everything else reaches it THROUGH `reportedShoulderPainImplicates`, whose first line is a
    /// guard on this function — the selection penalty, the Arms-day rule, the shoulder joint-stress
    /// charge and the substitution risk-delta check. So a phrasing this does not recognise still
    /// disables shoulder caution everywhere at once, and it stays deliberately broad for exactly
    /// that reason.
    ///
    /// An earlier version of this comment said the two joint-stress rules "do not consult this at
    /// all — they police accumulated load for every lifter and are not injury rules". That was
    /// true when it was written and false one commit later, when the owner asked for those rules
    /// to stay off movements he had not flagged. Two comments in one tree asserted opposite things
    /// about the same rule until an audit caught it.
    ///
    /// It used to match five named conditions and nothing else. Real analyses do not write
    /// diagnoses — the owner's read "Left anterior shoulder pain during neutral-grip overhead
    /// pressing is the key flag", which names no condition and matched none of them. Shoulder
    /// caution was therefore off for a lifter whose own analysis opens on shoulder pain, and the
    /// week containing no overhead pressing was a coincidence of which patterns the priorities
    /// happened to want rather than anything this code decided.
    ///
    /// The descriptive arm below is deliberately broad. This field exists only to describe injury
    /// risk, so "shoulder" plus a word for hurting is a strong signal, and the cost of a false
    /// positive is conservative exercise scoring plus a warning — never a discarded week. Being
    /// slightly too careful about a joint is the correct bias; missing a real one is not.
    func hasShoulderRisk(injuryRiskFocus: String) -> Bool {
        let normalized = normalizedPriorityText(injuryRiskFocus)
        if containsAny(
            normalized,
            keywords: [
                "shoulder impingement", "internal rotation", "internally rotated", "upper crossed",
                "shoulder health", "rotator cuff", "labral", "labrum", "ac joint",
                // Anatomy that IS the shoulder and never spells the word. Without these,
                // "Subacromial impingement on the left" registered as no injury at all — not
                // narrowed caution, ZERO caution, through the one gate everything hangs off.
                // Every term here names a structure that exists nowhere else in the body, so
                // widening cannot reach a knee or a back.
                "subacromial", "glenohumeral", "supraspinatus", "infraspinatus",
                "acromial", "acromion", "scapular dyskinesis"
            ]
        ) {
            return true
        }

        let namesTheJoint = containsAny(normalized, keywords: ["shoulder", "deltoid", "delt"])
        let namesAProblem = containsAny(
            normalized,
            keywords: [
                "pain", "painful", "discomfort", "ache", "aching", "injury", "injured",
                "irritat", "flare", "tender", "sore", "instability", "impinge"
            ]
        )
        // Everyday words the elbow, back and knee list already had, plus "cranky", which the app's
        // own check-in example uses. They must sit in the same clause as the shoulder and not be
        // denied there: "elbow hurts on skull crushers, shoulders are fine" is not a shoulder report.
        //
        // Checked last and only for a report that names the shoulder: this runs inside the
        // catalogue's sort comparators, once per exercise per comparison.
        guard namesTheJoint else { return false }
        return namesAProblem || Self.blamesShoulder(in: normalized)
    }

    // MARK: - Week-over-Week Plan Diff

    func weekDiff(
        currentDays: [WorkoutDayResponse],
        previousDays: [WorkoutDayResponse]
    ) -> [WeekDiffEntry] {
        let currentByStyle = groupedTrainingDaysByStyle(currentDays)
        let previousByStyle = groupedTrainingDaysByStyle(previousDays)
        var entries: [WeekDiffEntry] = []

        // This list is rendered as the week-over-week change log. Dictionary/Set iteration order
        // is unspecified, and the closing `sorted(by: dayNumber)` is not a stable sort, so rows
        // within a day previously shuffled between reads of the same two weeks. Walk every
        // collection in a defined order instead.
        for style in currentByStyle.keys.sorted() {
            guard let currentStyleDays = currentByStyle[style],
                  let previousStyleDays = previousByStyle[style] else { continue }

            for index in 0..<min(currentStyleDays.count, previousStyleDays.count) {
                let current = currentStyleDays[index]
                let previous = previousStyleDays[index]

                let currentKeys = Dictionary(
                    current.exercises.map { (normalizeExerciseName($0.exerciseName), $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let previousKeys = Dictionary(
                    previous.exercises.map { (normalizeExerciseName($0.exerciseName), $0) },
                    uniquingKeysWith: { first, _ in first }
                )

                for key in previousKeys.keys.sorted() where currentKeys[key] == nil {
                    guard let exercise = previousKeys[key] else { continue }
                    entries.append(WeekDiffEntry(
                        dayNumber: current.dayNumber,
                        dayName: current.dayName,
                        kind: .removed,
                        exerciseName: exercise.exerciseName,
                        detail: "\(exercise.sets) sets × \(exercise.reps)"
                    ))
                }

                for key in currentKeys.keys.sorted() where previousKeys[key] == nil {
                    guard let exercise = currentKeys[key] else { continue }
                    entries.append(WeekDiffEntry(
                        dayNumber: current.dayNumber,
                        dayName: current.dayName,
                        kind: .added,
                        exerciseName: exercise.exerciseName,
                        detail: "\(exercise.sets) sets × \(exercise.reps)"
                    ))
                }

                for key in currentKeys.keys.sorted() {
                    guard let currentExercise = currentKeys[key],
                          let previousExercise = previousKeys[key] else { continue }
                    if currentExercise.sets != previousExercise.sets {
                        entries.append(WeekDiffEntry(
                            dayNumber: current.dayNumber,
                            dayName: current.dayName,
                            kind: .setsChanged,
                            exerciseName: currentExercise.exerciseName,
                            detail: "\(previousExercise.sets) → \(currentExercise.sets) sets"
                        ))
                    }
                    if currentExercise.reps != previousExercise.reps {
                        entries.append(WeekDiffEntry(
                            dayNumber: current.dayNumber,
                            dayName: current.dayName,
                            kind: .repsChanged,
                            exerciseName: currentExercise.exerciseName,
                            detail: "\(previousExercise.reps) → \(currentExercise.reps)"
                        ))
                    }
                }
            }
        }

        // Insertion order is the tiebreak, because Swift's sort is not stable: rows sharing a
        // dayNumber otherwise had unspecified relative order even from identical input.
        return entries
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.dayNumber != rhs.element.dayNumber {
                    return lhs.element.dayNumber < rhs.element.dayNumber
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: - Pre-Selected Exercise Menu (deterministic selection layer)

    /// A maintenance budget must constrain exercise identity as well as set dosage. With a
    /// meaningful two-set floor, an 8-set recovery-tight budget can support at most four
    /// movements for a non-priority group; selecting more creates fragmented token work before
    /// the set allocator even runs.
    /// `meaningfulDoseSets` is the per-movement dose the weekly ceiling must be able to pay for.
    /// It drops to 2 only on the last-resort sweeps that rescue a menu shorter than five
    /// exercises: a short menu is a validator hard failure and a deterministic dead-end, which
    /// outranks dose hygiene exactly as it already outranks the pattern cap and the priority-dose
    /// gate. Normal selection never passes anything but the default.
    func maintenanceSlotBudgetsAreFeasible(
        existingMenus: [[PreSelectedExercise]],
        selectedToday: [(name: String, target: String)],
        blueprint: ProgramBlueprint,
        meaningfulDoseSets: Int = 3
    ) -> Bool {
        let recoveryTight = blueprint.calibration.recoveryConstrained
            || blueprint.calibration.poorNutritionAdherence
        // How many DISTINCT movements a non-priority group may hold is decided by what its
        // weekly ceiling can pay for at a dose worth programming. That dose is three sets, not
        // two.
        //
        // This divisor used to be 2, and it is the direct cause of the fragmentation the owner
        // reported: a recovery-tight ceiling of 8 admitted 4 movements, the maintenance loop
        // fills round-robin from a seed of 1, and 4 movements hit 2 sets apiece exactly as the
        // ceiling closes. Every quad, hamstring, glute, back and triceps movement in that week
        // read 2×8-12. The tell was calves — the only group that drew fewer movements — landing
        // on 3 sets each.
        //
        // Two hard sets is below what drives hypertrophy on a movement, and it is also too thin
        // for the app's own progression tracker to read a trend from, so the fragmentation cost
        // the owner twice. At a 3-set divisor the same ceiling admits 3 movements and the loop
        // lands 3/3/2 — same total, two movements at a real dose instead of none.
        //
        // Rounds UP so the ceiling still gets spent: floor(8/3) would admit only 2 movements and
        // strand 2 of the 8 available sets.
        //
        // At the default dose of 3 this yields 3 movements for a ceiling of 8 and 4 for a ceiling
        // of 10 — one fewer than before in both cases. The rescue sweeps pass 2, which reproduces
        // the previous numbers exactly (4 and 5), so tightening dose quality can never be the
        // reason a day menu ends up too short to ship.
        //
        // The ceiling is per group (`WorkoutSetBudgetPolicy.maintenanceCeiling`): back holds 10 on
        // short recovery too, so it may hold a fourth movement there.

        // Prioritized groups are no longer skipped outright. They are counted on their RESIDUE —
        // the movements no priority allocation pays for — because that residue is funded from the
        // maintenance ceiling in `allocateWeeklySetPrescription` and is subject to exactly the
        // same arithmetic. Without this the residue could seat more movements than the ceiling can
        // dose, and the allocator would strand the surplus below the two-set floor.
        for group in majorMuscleGroups {
            let aliases = normalizedGroupAliases(forSeed: group.seed)
            let countsForGroup: (String, String) -> Bool = { name, target in
                self.exerciseCountsTowardMaintenance(
                    groupSeed: group.seed,
                    groupAliases: aliases,
                    exerciseName: name,
                    muscleTarget: target,
                    blueprint: blueprint
                )
            }

            var distinctNames = Set<String>()
            for exercise in existingMenus.joined()
            where countsForGroup(exercise.exerciseName, exercise.muscleTarget) {
                distinctNames.insert(normalizeExerciseName(exercise.exerciseName))
            }
            for exercise in selectedToday where countsForGroup(exercise.name, exercise.target) {
                distinctNames.insert(normalizeExerciseName(exercise.name))
            }

            let ceiling = Int(WorkoutSetBudgetPolicy.maintenanceCeiling(recoveryTight: recoveryTight, group: group.label))
            guard distinctNames.count <= (ceiling + meaningfulDoseSets - 1) / meaningfulDoseSets else { return false }
        }
        return true
    }

    /// Priority companion to `maintenanceSlotBudgetsAreFeasible`. Variety hygiene
    /// (`weeklyVariationViolations`) caps how many *kinds* of a movement a priority may use, but
    /// nothing tied breadth to the priority's set budget — so a small-muscle priority (rear
    /// delts, biceps, calves) could accumulate more distinct movements than its weekly direct-set
    /// budget can fund to the two-set minimum-dose floor, and the allocator then stranded the
    /// surplus at one seed set each (the fragmented single-set day the owner flagged). Mirror the
    /// maintenance floor here: the number of distinct movements that give a priority direct credit
    /// may not exceed what its recoverable weekly budget — the menu-locked over-volume hard-fail
    /// line, matching how the maintenance gate uses the maintenance ceiling — can pay for at two
    /// sets apiece.
    func priorityDoseBudgetsAreFeasible(
        existingMenus: [[PreSelectedExercise]],
        selectedToday: [(name: String, target: String)],
        blueprint: ProgramBlueprint
    ) -> Bool {
        let recoveryTight = blueprint.calibration.recoveryConstrained
            || blueprint.calibration.poorNutritionAdherence
        // Matches the validator's moderate over-volume multiplier (ParsingValidation): direct
        // sets above `target * moderateMultiplier + buffer` hard-fail a locked menu, so that
        // product is the most volume the plan can actually spend on this priority.
        let moderateMultiplier = recoveryTight ? 1.15 : 1.3
        let identities = existingMenus.joined().map {
            (name: $0.exerciseName, target: $0.muscleTarget)
        } + selectedToday
        for allocation in blueprint.priorityAllocations {
            let spendableDirectSets = allocation.directSetTarget * moderateMultiplier
            // Whole two-set doses the recoverable budget can pay for. Never below one so a
            // priority can always seat at least one movement even on a tiny budget.
            let maxDosedMovements = max(1, Int((spendableDirectSets / 2.0).rounded(.down)))
            // Counts DISTINCT NAMES, not exposures.
            //
            // Counting exposures was tried and REVERTED. It is the more correct affordability
            // question — the allocator must find a floor for every slot, and the same movement on
            // two days is two slots each needing its own — and it did clear the one-set lateral
            // raise. But this gate runs per candidate while days are built in order, so a WEEKLY
            // budget enforced greedily is spent by the early days: day 6 was refused the Lateral
            // Deltoids work its own day plan called for and delivered ZERO quality direct sets to
            // its stated focus, then the short-menu rescue sweep filled it with triceps, two of
            // which shipped at one set. Trading one under-dosed movement for a focus day with no
            // focus work, plus two more under-dosed movements, is a clear loss.
            //
            // The FIRST of those two remedies — reserving each focus day's share of the budget
            // before selection — was tried here in a33fde4 and reverted in 82ae1f9. Do not retry
            // it in this shape. A per-day cap of `maxDosedMovements / targetFrequency` was added
            // immediately below this check; CI went green and the run's `generator-fixture-snapshot`
            // artifact came back BYTE-IDENTICAL to the run before it, one-set lateral raise and
            // all. The cap never bound on a single candidate, because the divisor is the PLANNED
            // exposure count and the week schedules an area on more days than it plans — an area
            // is counted against `targetFrequency` when it is a day's FOCUS and not when it rides
            // along as support. A weekly budget divided by a day count the week does not honour
            // cannot be tighter than the days actually built.
            //
            // So the untried remedy is the OTHER one: distributing exposures across days at
            // menu-construction time rather than checking a running total. That is a real change
            // to how menus are built. Until then the narrower defect stands, documented, with its
            // cause and all three reverted attempts recorded in `ResidueMuscleDoseTests`.
            //
            // Note for anyone attempting it: a green CI run is NOT evidence about this defect.
            // `testNoMovementInTheWeekShipsAtOneSet` allows the known exposure, so it passes
            // either way. Diff the snapshot artifact against the previous run instead.
            let distinctDirect = identities.reduce(into: Set<String>()) { result, exercise in
                let probe = WorkoutExerciseResponse(
                    exerciseName: exercise.name,
                    sets: 1,
                    reps: "",
                    tempo: "",
                    restSeconds: 0,
                    notes: "",
                    muscleTarget: exercise.target
                )
                guard directSetCredit(for: probe, area: allocation.area) > 0 else { return }
                result.insert(normalizeExerciseName(exercise.name))
            }
            guard distinctDirect.count <= maxDosedMovements else { return false }
        }
        return true
    }

    func menuPlanningBudgetAllows(
        candidateName: String,
        candidateTarget: String,
        existingMenus: [[PreSelectedExercise]],
        selectedToday: [(name: String, target: String)],
        blueprint: ProgramBlueprint,
        enforcePriorityDose: Bool = true,
        enforceMaintenanceDose: Bool = true
    ) -> Bool {
        menuPlanningBudgetsAreFeasible(
            existingMenus: existingMenus,
            selectedToday: selectedToday + [(name: candidateName, target: candidateTarget)],
            blueprint: blueprint,
            enforcePriorityDose: enforcePriorityDose,
            enforceMaintenanceDose: enforceMaintenanceDose
        )
    }

    /// `enforcePriorityDose` and `enforceMaintenanceDose` are QUALITY guards, not safety ones:
    /// fragmenting a muscle across too many thin movements is a warning, never a menu-locked hard
    /// failure. The last-resort "avoid a <5-exercise menu" sweeps pass `false` for both, exactly as
    /// they already drop the within-day pattern cap — a short menu is a deterministic dead-end that
    /// outranks dose hygiene, and the allocation floor pass still doses whatever survives.
    ///
    /// The maintenance CEILING itself is the safety guard and is unaffected by either flag: it is
    /// enforced in `allocateWeeklySetPrescription`'s `canAddSet`, which never lets a non-priority
    /// group exceed its weekly total no matter how many movements reached the menu. What relaxes
    /// here is only how many movements that fixed budget may be spread across.
    func menuPlanningBudgetsAreFeasible(
        existingMenus: [[PreSelectedExercise]],
        selectedToday: [(name: String, target: String)],
        blueprint: ProgramBlueprint,
        enforcePriorityDose: Bool = true,
        enforceMaintenanceDose: Bool = true
    ) -> Bool {
        guard maintenanceSlotBudgetsAreFeasible(
            existingMenus: existingMenus,
            selectedToday: selectedToday,
            blueprint: blueprint,
            meaningfulDoseSets: enforceMaintenanceDose ? 3 : 2
        ) else {
            return false
        }

        if enforcePriorityDose {
            guard priorityDoseBudgetsAreFeasible(
                existingMenus: existingMenus,
                selectedToday: selectedToday,
                blueprint: blueprint
            ) else {
                return false
            }
        }

        let identities = existingMenus.joined().map {
            (name: $0.exerciseName, target: $0.muscleTarget)
        } + selectedToday
        return weeklyVariationViolations(for: identities, blueprint: blueprint).isEmpty
    }

    // Keep the allocated baseline and the context that produced it together. Consumers
    // must not reconstruct continuity locks or substitute an unrelated history snapshot.
    func preSelectedExercisePlan(
        for blueprint: ProgramBlueprint,
        trainingIntent: TrainingIntentPlan,
        weekNumber: Int,
        previousWeekDays: [WorkoutDayResponse]?,
        exerciseHistory: ExerciseHistoryContext?,
        appearancePlanningReport: ((String) -> Void)? = nil,
        setFundingReport: (([SetFundingObservation]) -> Void)? = nil,
        pressdownPlanningReport: ((SubstitutionPlanningBaseline, PressdownFinalization) -> Void)? = nil,
        menuPlanningTrace: ((String, [[PreSelectedExercise]]) -> Void)? = nil,
        corePlanningReport: ((SubstitutionPlanningBaseline, CoreRelocationFinalization) -> Void)? = nil,
        rowPlanningReport: ((SubstitutionPlanningBaseline, RowBalanceFinalization) -> Void)? = nil,
        capacityPlanningReport: ((SubstitutionPlanningBaseline, SessionCapacityFinalization) -> Void)? = nil,
        historicalCapacityDiagnosticCeiling: Int? = nil,
        rotationTrace: ((String) -> Void)? = nil
    ) -> SubstitutionPlanningBaseline {
        // Only the captured pre-ceiling test replay opts into eight. Every app caller
        // takes the six-exercise default before any menu is sent to AI or fallback.
        let maximumExercisesPerDay = historicalCapacityDiagnosticCeiling == 8 ? 8 : 6
        let savedReplacements = usableReplacements(exerciseHistory)
        let previousWeekDays = applyingSavedReplacements(savedReplacements, to: previousWeekDays)
        let previousExercisesByStyle = proceduralPreviousExercisesByStyle(from: previousWeekDays)
        var previousUsageByStyle: [String: Int] = [:]
        var usedAcrossDays = Set<String>()
        var allMenus: [[PreSelectedExercise]] = []

        let avoidedExercises = exerciseHistory?.painExercises ?? []
        // EQUIPMENT skips only. This does not ban the exercise — `applyHistoryFilters` pushes it
        // down the catalogue so an equivalent movement is preferred when one exists, and it is
        // still picked when nothing else covers the muscle. That is the right response to a
        // machine that is always occupied: another movement genuinely solves it.
        //
        // TIME skips used to be folded in here on the reasoning that both mean "this movement
        // keeps not happening". They are not the same signal, and the difference matters. What the
        // lifter runs out of time for is a POSITION in the session, not a movement: swapping which
        // exercise sits last does not help him reach the last exercise. So the swap bought nothing
        // and cost something real — churning the exercise selection fragments the weight history
        // that progression is keyed on. The owner's own read is that his skips are arrival time
        // and phone distraction rather than anything about the movement, which leaves no mechanism
        // by which changing the movement could help.
        let deprioritizedExercises = exerciseHistory?.equipmentSkipExercises ?? []

        // How many leading slots each day pins for week-to-week continuity. Recorded here because
        // the final re-order runs long after this loop and cannot re-derive it, and re-sorting a
        // day with a lock of zero silently discards the continuity the lock exists to hold.
        var lockedPrefixCounts: [Int] = []
        var retainedKeysByDay: [Set<String>] = []
        var selectionFocusIntents: [MusclePriorityIntent?] = []

        for plan in blueprint.dayPlans {
            guard !plan.isRestDay else {
                allMenus.append([])
                lockedPrefixCounts.append(0)
                retainedKeysByDay.append([])
                selectionFocusIntents.append(nil)
                continue
            }

            let style = plan.style
            let focusIntent = focusIntentForArea(plan.focusArea, within: trainingIntent)
            selectionFocusIntents.append(focusIntent)
            let supportIntents = plan.supportAreas.compactMap { focusIntentForArea($0, within: trainingIntent) }
            let styleKey = canonicalTrainingStyle(style)
            let styleUsage = previousUsageByStyle[styleKey, default: 0]

            let previousExercises: [WorkoutExerciseResponse] = previousExercisesByStyle[styleKey].flatMap { grouped in
                guard styleUsage < grouped.count else { return nil }
                return grouped[styleUsage]
            } ?? []
            previousUsageByStyle[styleKey] = styleUsage + 1

            let selectionContext = ExerciseSelectionContext(
                calibration: blueprint.calibration,
                injuryRiskFocus: blueprint.injuryRiskFocus,
                style: style
            )

            // Weeks 2 and 3 hold last week's lineup, size included.
            let targetCount = MesocyclePhase.isDeloadWeek(weekNumber) ? deloadDayExerciseTarget
                : previousExercises.isEmpty ? 6 : min(6, max(5, previousExercises.count))
            var selected: [(name: String, target: String)] = []
            var used = usedAcrossDays

            let retained = retainedAnchorExercises(from: previousExercises, style: style)
                .filter { exercise in
                    let canonKey = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
                    if avoidedExercises.contains(canonKey) || deprioritizedExercises.contains(canonKey) { return false }
                    if let preferred = exerciseHistory?.preferredReplacements[canonKey],
                       !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(preferred)),
                       !deprioritizedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(preferred)),
                       ExerciseReplacement.compatible(originalName: exercise.exerciseName, candidateName: preferred) {
                        return false // Reconsider the slot, rather than locking out the preference.
                    }
                    guard let focusIntent else { return true }
                    return focusStimulusKind(
                        exerciseName: exercise.exerciseName,
                        muscleTarget: exercise.muscleTarget,
                        focusArea: focusIntent.area
                    ) != .support
                }
                .prefix(2)
            for exercise in retained {
                let key = normalizeExerciseName(exercise.exerciseName)
                guard !used.contains(key) else { continue }
                guard menuPlanningBudgetAllows(
                    candidateName: exercise.exerciseName,
                    candidateTarget: exercise.muscleTarget,
                    existingMenus: allMenus,
                    selectedToday: selected,
                    blueprint: blueprint
                ) else { continue }
                used.insert(key)
                selected.append((exercise.exerciseName, exercise.muscleTarget))
            }
            let retainedCount = selected.count
            retainedKeysByDay.append(Set(selected.map { ExerciseWeightEntry.canonicalLookupKey($0.name) }))
            let lockedPrefixCount = focusIntent == nil ? retainedCount : 0

            let rawCatalog = orderedExerciseCatalog(
                for: style,
                focusIntent: focusIntent,
                selectionContext: selectionContext
            )
            let rotation = blockRotationInput(history: exerciseHistory, blueprint: blueprint,
                                              dayIndex: allMenus.count, focusArea: focusIntent?.area,
                                              previousWeekDay: previousWeekDays == nil ? nil : previousExercises)
            // A rebuilt lineup already holds the lifter's saved choices in the right places. Ranking them
            // up again here put a choice on a second day, over an unrelated lift; only the replaced
            // originals still have to stay out of the open slots.
            let replaced = rotation.map { Set(savedReplacements.keys).subtracting($0.lastBlock) } ?? []
            let preferences = rotation == nil ? exerciseHistory?.preferredReplacements ?? [:] : [:]
            let catalog = applyHistoryFilters(
                rawCatalog,
                avoidedExercises: avoidedExercises.union(replaced),
                deprioritizedExercises: deprioritizedExercises,
                weekNumber: weekNumber,
                priorMesocycleExercises: exerciseHistory?.priorMesocycleExercises ?? [],
                preferredReplacements: preferences,
                blockRotation: rotation
            )
            let focusPrimeCap = focusPrimeSlotCap(targetPrioritySlots: plan.targetPrioritySlots)
            func consider(_ candidate: (name: String, target: String), isHeld: Bool = false) {
                let key = normalizeExerciseName(candidate.name)
                // A lift done on two days last week is held on both.
                guard !used.contains(key) || (isHeld && !selected.contains { normalizeExerciseName($0.name) == key }) else { return }
                guard dayPatternCapAllows(candidateName: candidate.name, candidateTarget: candidate.target, in: selected) else { return }
                // Skipping here does not shorten the day: the loop simply moves to the next
                // catalogue entry, and the generic-catalogue and cross-day rescue sweeps below
                // still run if the day comes up short. The focus area stops crowding out every
                // other muscle on the day, which is the whole point.
                guard focusPrimeSelectionAllows(
                    candidateName: candidate.name,
                    candidateTarget: candidate.target,
                    focusArea: focusIntent?.area,
                    selectedToday: selected,
                    cap: focusPrimeCap
                ) else { return }
                guard menuPlanningBudgetAllows(
                    candidateName: candidate.name,
                    candidateTarget: candidate.target,
                    existingMenus: allMenus,
                    selectedToday: selected,
                    blueprint: blueprint
                ) else { return }
                used.insert(key)
                selected.append((candidate.name, candidate.target))
            }
            // With an earlier block, last block's lineup sits at the head of the catalogue.
            // Rebuild it, make this block's swaps, and only then fill any open slots, so the
            // fills cannot take the alternatives a swap needs (measured in the swap trace of
            // run 40133774891: the fill had already used Seated Calf Raise and Machine Leg Curl).
            let referenceCount = rotation.map { reference in
                catalog.prefix(while: { reference.lastBlock.contains(ExerciseWeightEntry.canonicalLookupKey($0.name)) }).count
            } ?? 0
            for candidate in catalog.prefix(referenceCount) where selected.count < targetCount {
                consider(candidate, isHeld: rotation?.allowsSwaps == false)
            }
            if let rotation, rotation.allowsSwaps {
                let dayLabel = "d\(allMenus.count + 1) "
                let dayTrace: ((String) -> Void)? = rotationTrace.map { report in { line in report(dayLabel + line) } }
                let swapped = swapAccessoriesForNewBlock(
                    selected, used: used, catalog: catalog, rotation: rotation,
                    // A lift the lifter replaced for good is not offered back as a new block's change.
                    avoidedExercises: avoidedExercises.union(savedReplacements.keys),
                    deprioritizedExercises: deprioritizedExercises, focusPrimeCap: focusPrimeCap,
                    style: styleKey, injuryRiskFocus: blueprint.injuryRiskFocus,
                    existingMenus: allMenus, blueprint: blueprint,
                    trace: dayTrace)
                selected = swapped.selected
                used = swapped.used
            }
            for candidate in catalog.dropFirst(referenceCount) where selected.count < targetCount {
                consider(candidate)
            }

            if selected.count < 5 {
                let rawGeneric = orderedGenericExerciseCatalog(
                    focusIntent: focusIntent,
                    selectionContext: selectionContext
                )
                let generic = applyHistoryFilters(
                    rawGeneric,
                    avoidedExercises: avoidedExercises.union(replaced),
                    deprioritizedExercises: deprioritizedExercises,
                    weekNumber: weekNumber,
                    priorMesocycleExercises: exerciseHistory?.priorMesocycleExercises ?? [],
                    preferredReplacements: preferences,
                    blockRotation: rotation
                )
                for candidate in generic where selected.count < 5 {
                    let key = normalizeExerciseName(candidate.name)
                    guard !used.contains(key) else { continue }
                    // The generic catalog spans all styles; without this check a depleted
                    // Push day can be topped up with a hinge or squat, which the locked
                    // menu then forces into the session.
                    let probe = WorkoutExerciseResponse(
                        exerciseName: candidate.name,
                        sets: 3,
                        reps: "10-12",
                        tempo: "",
                        restSeconds: 60,
                        notes: "",
                        muscleTarget: candidate.target
                    )
                    guard exerciseMatchesDayStyle(probe, style: styleKey) else { continue }
                    guard dayPatternCapAllows(candidateName: candidate.name, candidateTarget: candidate.target, in: selected) else { continue }
                    guard menuPlanningBudgetAllows(
                        candidateName: candidate.name,
                        candidateTarget: candidate.target,
                        existingMenus: allMenus,
                        selectedToday: selected,
                        blueprint: blueprint
                    ) else { continue }
                    used.insert(key)
                    selected.append((candidate.name, candidate.target))
                }
            }

            // Last resort: relax cross-day uniqueness (a movement may repeat on a second
            // same-style day) rather than emit a menu with fewer than 5 exercises. A short
            // menu is a validator HARD failure, and because the procedural fallback consumes
            // this same menu, it becomes a deterministic, retry-proof generation dead-end.
            // Pain-avoided movements stay excluded (`catalog` is already history-filtered).
            if selected.count < 5 {
                // A split can label compatible lower-body sessions differently (for example,
                // "Lower" and "Legs"). Reuse established, style-compatible identities across
                // that catalog boundary before introducing another weekly variation.
                let compatibleEstablished = allMenus.flatMap { $0 }.compactMap { exercise -> (name: String, target: String)? in
                    let probe = WorkoutExerciseResponse(
                        exerciseName: exercise.exerciseName,
                        sets: 3,
                        reps: "10-12",
                        tempo: "",
                        restSeconds: 60,
                        notes: "",
                        muscleTarget: exercise.muscleTarget
                    )
                    guard exerciseMatchesDayStyle(probe, style: styleKey) else { return nil }
                    return (exercise.exerciseName, exercise.muscleTarget)
                }
                let repeatPool = compatibleEstablished + catalog
                // First sweep honors the within-day pattern cap; the uncapped second sweep
                // only runs if the menu is still short, because a <5 menu is a validator
                // hard failure and a deterministic dead-end that outranks pattern hygiene.
                for candidate in repeatPool where selected.count < 5 {
                    let key = normalizeExerciseName(candidate.name)
                    guard !selected.contains(where: { normalizeExerciseName($0.name) == key }) else { continue }
                    guard dayPatternCapAllows(candidateName: candidate.name, candidateTarget: candidate.target, in: selected) else { continue }
                    guard menuPlanningBudgetAllows(
                        candidateName: candidate.name,
                        candidateTarget: candidate.target,
                        existingMenus: allMenus,
                        selectedToday: selected,
                        blueprint: blueprint,
                        enforcePriorityDose: false,
                        enforceMaintenanceDose: false
                    ) else { continue }
                    selected.append((candidate.name, candidate.target))
                }
                for candidate in repeatPool where selected.count < 5 {
                    let key = normalizeExerciseName(candidate.name)
                    guard !selected.contains(where: { normalizeExerciseName($0.name) == key }) else { continue }
                    guard menuPlanningBudgetAllows(
                        candidateName: candidate.name,
                        candidateTarget: candidate.target,
                        existingMenus: allMenus,
                        selectedToday: selected,
                        blueprint: blueprint,
                        enforcePriorityDose: false,
                        enforceMaintenanceDose: false
                    ) else { continue }
                    selected.append((candidate.name, candidate.target))
                }
            }

            if let focusIntent {
                selected = enforceFocusExerciseCoverage(
                    selected,
                    targetCount: focusExerciseTargetCount(for: focusIntent),
                    focusIntent: focusIntent,
                    selectionLimit: targetCount,
                    protectedPrefixCount: retainedCount,
                    usedAcrossDays: usedAcrossDays,
                    avoidedExercises: avoidedExercises.union(replaced),
                    selectionAllowed: {
                        self.menuPlanningBudgetsAreFeasible(
                            existingMenus: allMenus,
                            selectedToday: $0,
                            blueprint: blueprint
                        )
                    }
                )
            }

            if !supportIntents.isEmpty {
                selected = enforceSupportExerciseCoverage(
                    selected,
                    focusIntent: focusIntent,
                    supportIntents: supportIntents,
                    selectionLimit: targetCount,
                    protectedPrefixCount: retainedCount,
                    usedAcrossDays: usedAcrossDays,
                    avoidedExercises: avoidedExercises.union(replaced),
                    selectionAllowed: {
                        self.menuPlanningBudgetsAreFeasible(
                            existingMenus: allMenus,
                            selectedToday: $0,
                            blueprint: blueprint
                        )
                    }
                )
            }

            let arranged = arrangeProceduralSelection(
                Array(selected.prefix(targetCount)),
                lockedPrefixCount: lockedPrefixCount,
                focusIntent: focusIntent
            )

            for item in arranged {
                usedAcrossDays.insert(normalizeExerciseName(item.name))
            }

            allMenus.append(arranged.map { item in
                let metadata = exerciseMetadata(forExerciseName: item.name, muscleTarget: item.target)
                let role = proceduralExerciseRole(for: item.name, muscleTarget: item.target)
                return PreSelectedExercise(
                    exerciseName: item.name,
                    muscleTarget: item.target,
                    movementPattern: metadata.movementPattern,
                    role: role,
                    prescribedSets: 1
                )
            })
            lockedPrefixCounts.append(min(lockedPrefixCount, allMenus[allMenus.count - 1].count))
        }

        // Optional value snapshots locate the first planning pass that changes a menu.
        // Observers do not participate in any selection or allocation decision.
        menuPlanningTrace?("initialSelection", allMenus)
        // Every pass below may add a lift it has not seen this week, and a lift the lifter replaced for
        // good is exactly that. It stays out while its replacement is planned.
        let plannedKeys = Set(allMenus.joined().map { ExerciseWeightEntry.canonicalLookupKey($0.exerciseName) })
        let notForRepairs = avoidedExercises.union(savedReplacements.filter { original, choice in
            !plannedKeys.contains(original) && plannedKeys.contains(ExerciseWeightEntry.canonicalLookupKey(choice))
        }.keys)
        let coverageCompleteMenus = enforceBaselineMuscleCoverage(
            allMenus,
            blueprint: blueprint,
            trainingIntent: trainingIntent,
            avoidedExercises: notForRepairs,
            maximumExercisesPerDay: maximumExercisesPerDay
        )
        menuPlanningTrace?("baselineCoverage", coverageCompleteMenus)
        let feasibilityCompleteMenus = enforcePriorityDirectSetFeasibility(
            coverageCompleteMenus,
            blueprint: blueprint,
            trainingIntent: trainingIntent,
            weekNumber: weekNumber,
            avoidedExercises: notForRepairs,
            maximumExercisesPerDay: maximumExercisesPerDay
        )
        menuPlanningTrace?("priorityFeasibility", feasibilityCompleteMenus)
        var finalCoverageMenus = feasibilityCompleteMenus
        for _ in 0..<majorMuscleGroups.count {
            let gapsBefore = Set(
                baselineCoverageGaps(in: finalCoverageMenus, blueprint: blueprint).map { $0.seed }
            )
            guard !gapsBefore.isEmpty else { break }

            let repairedMenus = enforceBaselineMuscleCoverage(
                finalCoverageMenus,
                blueprint: blueprint,
                trainingIntent: trainingIntent,
                avoidedExercises: notForRepairs,
                allowReplacements: false,
                maximumExercisesPerDay: maximumExercisesPerDay
            )
            let gapsAfter = Set(
                baselineCoverageGaps(in: repairedMenus, blueprint: blueprint).map { $0.seed }
            )
            finalCoverageMenus = repairedMenus
            guard gapsAfter != gapsBefore else { break }
        }
        menuPlanningTrace?("baselineCoverageRecheck", finalCoverageMenus)
        // Both balance passes run BEFORE the knee anchor on purpose. They are purely additive, so
        // they cannot create the shape the knee anchor repairs, but the knee anchor DOES evict
        // slots on lower-body days — letting it have the last word means a repair it considers
        // necessary is never blocked by a movement added for breadth.
        //
        // The row survives this ordering for a structural reason rather than by luck: "row" is a
        // FORBIDDEN keyword on Lower and Legs styles, so `exerciseMatchesDayStyle` can never place
        // a rowing movement on a lower-body day, and the knee anchor only ever touches those days.
        // A maintenance slot for quads, hamstrings, glutes or calves genuinely can be evicted
        // here, and that is the intended precedence: session balance outranks breadth.
        let rowCompleteMenus = enforceHorizontalPullCoverage(
            finalCoverageMenus,
            blueprint: blueprint,
            trainingIntent: trainingIntent,
            weekNumber: weekNumber,
            avoidedExercises: notForRepairs,
            lockedPrefixCounts: lockedPrefixCounts,
            maximumExercisesPerDay: maximumExercisesPerDay
        )
        menuPlanningTrace?("horizontalPullCoverage", rowCompleteMenus)
        let breadthCompleteMenus = enforceMaintenanceExposureBreadth(
            rowCompleteMenus,
            blueprint: blueprint,
            weekNumber: weekNumber,
            avoidedExercises: notForRepairs,
            maximumExercisesPerDay: maximumExercisesPerDay
        )
        menuPlanningTrace?("maintenanceBreadth", breadthCompleteMenus)
        let balancedMenus = enforceLowerSessionKneeAnchor(
            breadthCompleteMenus,
            blueprint: blueprint,
            trainingIntent: trainingIntent,
            avoidedExercises: notForRepairs
        )
        menuPlanningTrace?("lowerKneeAnchor", balancedMenus)
        let unwanted = avoidedExercises.union(deprioritizedExercises)
        let heldMenus = MesocyclePhase.isDeloadWeek(weekNumber)
            ? restingFocusMuscles(
                holdingLastWeeksLifts(balancedMenus, blueprint: blueprint, previousWeekDays: previousWeekDays ?? [], excluding: unwanted),
                blueprint: blueprint, previousWeekDays: previousWeekDays ?? [], excluding: unwanted)
            : completingWeekShape(
                balancedMenus, blueprint: blueprint, weekNumber: weekNumber, previousWeekDays: previousWeekDays ?? [],
                lockedPrefixCounts: lockedPrefixCounts, excluding: unwanted, savedReplacements: savedReplacements)
        menuPlanningTrace?(MesocyclePhase.isDeloadWeek(weekNumber) ? "deloadContinuity" : "weekShape", heldMenus)
        // Last, so every movement any pass above appended is placed in the session by its role
        // rather than simply landing at the end of the day.
        let orderedMenus = reorderedMenusForSessionFlow(
            heldMenus,
            blueprint: blueprint,
            trainingIntent: trainingIntent,
            lockedPrefixCounts: lockedPrefixCounts
        )
        menuPlanningTrace?("sessionOrder", orderedMenus)
        var roleFloorAdmission: RoleFloorAdmission = .unassessed
        var allocationMessages: [String] = []
        var allocationReceipts: [SetFundingObservation] = []
        let allocationObserver: (([SetFundingObservation]) -> Void)? = setFundingReport == nil
            ? nil : { allocationReceipts = $0 }
        let allocatedMenus = allocateWeeklySetPrescription(
            orderedMenus,
            blueprint: blueprint,
            weekNumber: weekNumber,
            lockedPrefixCounts: lockedPrefixCounts,
            appearancePlanningReport: { allocationMessages.append($0) },
            setFundingReport: allocationObserver,
            roleFloorAdmissionReport: { roleFloorAdmission = $0 },
            publishConflictLogs: false
        )
        menuPlanningTrace?("allocated", allocatedMenus)
        let declaredBlueprint = declaringHeldCoreWork(blueprint, menus: allocatedMenus, previousWeekDays: previousWeekDays ?? [])
        let deliveredBlueprint = MesocyclePhase.isDeloadWeek(weekNumber)
            ? deloadBlueprint(declaredBlueprint, deliveredBy: allocatedMenus) : declaredBlueprint
        let baseline = SubstitutionPlanningBaseline(menus: allocatedMenus, blueprint: deliveredBlueprint,
            weekNumber: weekNumber, lockedPrefixCounts: lockedPrefixCounts,
            retainedKeysByDay: allocatedMenus.indices.map { day in
                retainedKeysByDay[day].intersection(Set(allocatedMenus[day].map {
                    ExerciseWeightEntry.canonicalLookupKey($0.exerciseName)
                }))
            }, exerciseHistory: exerciseHistory, selectionFocusIntents: selectionFocusIntents,
            roleFloorAdmission: roleFloorAdmission)
        let capacityFinalized = finalizeSessionCapacity(baseline, trainingIntent: trainingIntent,
            baselineMessages: allocationMessages, baselineReceipts: allocationReceipts,
            collectFunding: setFundingReport != nil, previousWeekDays: previousWeekDays)
        menuPlanningTrace?("sessionCapacity", capacityFinalized.plan.menus)
        let rowFinalized = finalizeRowBalance(capacityFinalized.plan, trainingIntent: trainingIntent,
            baselineMessages: capacityFinalized.messages, baselineReceipts: capacityFinalized.receipts,
            collectFunding: setFundingReport != nil)
        let finalized = finalizePressdownReduction(rowFinalized.plan, trainingIntent: trainingIntent,
            baselineMessages: rowFinalized.messages, baselineReceipts: rowFinalized.receipts,
            collectFunding: setFundingReport != nil)
        let coreFinalized = finalizeFirstCoreRelocation(finalized.plan, trainingIntent: trainingIntent,
            previousWeekDays: previousWeekDays, baselineMessages: finalized.messages,
            baselineReceipts: finalized.receipts, collectFunding: setFundingReport != nil)
        for message in coreFinalized.messages {
            if message.hasPrefix("APPEARANCE PLANNING CONFLICT") { print(message) }
            appearancePlanningReport?(message)
        }
        appearancePlanningReport?("optional pressdown quality: \(finalized.decision)")
        appearancePlanningReport?("session capacity planning: \(capacityFinalized.decision)")
        appearancePlanningReport?("optional rowing balance: \(rowFinalized.decision)")
        appearancePlanningReport?("optional core placement: \(coreFinalized.decision)")
        let pressLimited = limitingChestPresses(
            coreFinalized.plan, previousWeekDays: previousWeekDays ?? [],
            excluding: avoidedExercises.union(deprioritizedExercises))
        setFundingReport?(coreFinalized.receipts.map { receipt in
            let slot = pressLimited.menus[receipt.dayIndex][receipt.exerciseIndex]
            guard slot.exerciseName != receipt.exerciseName else { return receipt }
            return SetFundingObservation(
                dayIndex: receipt.dayIndex, exerciseIndex: receipt.exerciseIndex, exerciseName: slot.exerciseName,
                muscleTarget: slot.muscleTarget, prescribedSets: slot.prescribedSets, rejection: receipt.rejection)
        })
        capacityPlanningReport?(baseline, capacityFinalized)
        rowPlanningReport?(capacityFinalized.plan, rowFinalized)
        pressdownPlanningReport?(rowFinalized.plan, finalized)
        corePlanningReport?(finalized.plan, coreFinalized)
        menuPlanningTrace?("finalized", pressLimited.menus)
        return pressLimited
    }

    // MARK: - Chest Press Limit (menu-level)

    static let chestPressPatterns: Set<String> = ["Incline Press", "Horizontal Press"]

    /// EvidenceProfile.md SEQ-003 [confidence: low-moderate]. At most three chest presses a day.
    ///
    /// Two of each movement pattern are allowed, and incline and flat presses are different
    /// patterns, so a push day could carry four (owner's week, 2026-12-29). One press
    /// becomes a fly for the same primary muscle at the same sets, so no muscle's direct sets
    /// change. Done to the finished week on purpose: refusing the fourth press while exercises were
    /// still being chosen reshuffled a day that was already fine and cost it its lateral raise.
    /// A day with no suitable fly is left alone. Pinned by ChestPressCapTests.
    func limitingChestPresses(_ plan: SubstitutionPlanningBaseline, previousWeekDays: [WorkoutDayResponse],
                              excluding excludedKeys: Set<String>) -> SubstitutionPlanningBaseline {
        func key(_ name: String) -> String { ExerciseWeightEntry.canonicalLookupKey(name) }
        func areas(_ name: String, _ target: String) -> Set<String> {
            Set(exerciseMetadata(forExerciseName: name, muscleTarget: target).primaryAreas.map(normalizedPriorityText))
        }
        let lastWeek = Set(previousWeekDays.flatMap(\.exercises).map { key($0.exerciseName) })
        let flies = exerciseMetadataEntries.filter { $0.movementPattern == "Fly" && !excludedKeys.contains(key($0.canonicalName)) }
        var menus = plan.menus
        for day in menus.indices where plan.blueprint.dayPlans.indices.contains(day) {
            let style = canonicalTrainingStyle(plan.blueprint.dayPlans[day].style)
            let presses = menus[day].indices.filter { Self.chestPressPatterns.contains(menus[day][$0].movementPattern) }
            guard presses.count > 3 else { continue }
            // One he did not train last week first, then fewest sets, then the one trained last.
            func rank(_ slot: Int) -> (Int, Int, Int) {
                (lastWeek.contains(key(menus[day][slot].exerciseName)) ? 1 : 0, menus[day][slot].prescribedSets, -slot)
            }
            let smallest = presses.sorted { rank($0) < rank($1) }
            for slot in smallest.prefix(presses.count - 3) {
                let press = menus[day][slot]
                var others = menus[day].map { (name: $0.exerciseName, target: $0.muscleTarget) }
                others.remove(at: slot)
                let planned = Set(menus.joined().map { key($0.exerciseName) })
                let options = flies.filter { fly in
                    areas(fly.canonicalName, press.muscleTarget) == areas(press.exerciseName, press.muscleTarget)
                        && !others.contains { key($0.name) == key(fly.canonicalName) }
                        && dayPatternCapAllows(candidateName: fly.canonicalName, candidateTarget: press.muscleTarget, in: others)
                        && exerciseMatchesDayStyle(WorkoutExerciseResponse(
                            exerciseName: fly.canonicalName, sets: press.prescribedSets, reps: "", tempo: "", restSeconds: 0,
                            notes: "", muscleTarget: press.muscleTarget), style: style)
                        && !reportedShoulderPainImplicates(exerciseName: fly.canonicalName, muscleTarget: press.muscleTarget,
                                                           injuryRiskFocus: plan.blueprint.injuryRiskFocus)
                }
                // Last week's fly first, so a block keeps the same one; then one not used this week.
                guard let fly = options.first(where: { lastWeek.contains(key($0.canonicalName)) && !planned.contains(key($0.canonicalName)) })
                        ?? options.first(where: { !planned.contains(key($0.canonicalName)) })
                        ?? options.first else { continue }
                menus[day][slot] = PreSelectedExercise(
                    exerciseName: fly.canonicalName, muscleTarget: press.muscleTarget, movementPattern: fly.movementPattern,
                    role: proceduralExerciseRole(for: fly.canonicalName, muscleTarget: press.muscleTarget),
                    prescribedSets: press.prescribedSets)
            }
        }
        return SubstitutionPlanningBaseline(
            menus: menus, blueprint: plan.blueprint, weekNumber: plan.weekNumber, lockedPrefixCounts: plan.lockedPrefixCounts,
            retainedKeysByDay: plan.retainedKeysByDay, exerciseHistory: plan.exerciseHistory,
            selectionFocusIntents: plan.selectionFocusIntents, roleFloorAdmission: plan.roleFloorAdmission)
    }

    // MARK: - Deload Continuity (menu-level)

    /// Swaps any lift the deload introduced for one trained the week before with the same primary
    /// muscles.
    ///
    /// The day's lineup already starts from last week's (`blockRotationInput`), but the coverage and
    /// priority passes after it choose from the full catalogue, and put a new pressdown and a new
    /// lateral raise into two of six simulated deloads. Same primary muscles means the swap cannot
    /// change any muscle's or priority's direct sets. A slot with no such lift is left alone:
    /// covering the muscle outranks familiarity.
    /// Pinned by DeloadDoseTests.
    func holdingLastWeeksLifts(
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
        guard !lastWeekKeys.isEmpty else { return menus }

        var updated = menus
        for day in updated.indices where blueprint.dayPlans.indices.contains(day) {
            let style = canonicalTrainingStyle(blueprint.dayPlans[day].style)
            for slot in updated[day].indices where !lastWeekKeys.contains(key(updated[day][slot].exerciseName)) {
                let added = updated[day][slot]
                let areas = primaryAreas(added.exerciseName, added.muscleTarget)
                var others = updated[day].map { (name: $0.exerciseName, target: $0.muscleTarget) }
                others.remove(at: slot)
                let candidates = lastWeek.filter { candidate in
                    let candidateKey = key(candidate.exerciseName)
                    return !excludedKeys.contains(candidateKey)
                        && !others.contains { key($0.name) == candidateKey }
                        && primaryAreas(candidate.exerciseName, candidate.muscleTarget) == areas
                        && exerciseMatchesDayStyle(candidate, style: style)
                        && dayPatternCapAllows(candidateName: candidate.exerciseName,
                                               candidateTarget: candidate.muscleTarget, in: others)
                        && !reportedShoulderPainImplicates(exerciseName: candidate.exerciseName,
                                                           muscleTarget: candidate.muscleTarget,
                                                           injuryRiskFocus: blueprint.injuryRiskFocus)
                }
                // One not already used this week first, so the deload keeps last week's variety.
                let planned = Set(updated.joined().map { key($0.exerciseName) })
                guard let familiar = candidates.first(where: { !planned.contains(key($0.exerciseName)) })
                        ?? candidates.first else { continue }
                updated[day][slot] = PreSelectedExercise(
                    exerciseName: familiar.exerciseName,
                    muscleTarget: familiar.muscleTarget,
                    movementPattern: exerciseMetadata(forExerciseName: familiar.exerciseName,
                                                      muscleTarget: familiar.muscleTarget).movementPattern,
                    role: proceduralExerciseRole(for: familiar.exerciseName, muscleTarget: familiar.muscleTarget),
                    prescribedSets: added.prescribedSets
                )
            }
        }
        return updated
    }

    // MARK: - Lower-Session Knee-Dominant Anchor (menu-level)

    /// Repairs a broad lower-body day that the builder filled with glute/posterior-chain work
    /// and no knee-dominant quad anchor, BEFORE the menu is locked and handed to the AI.
    ///
    /// `validateLowerSessionBalance` rejects exactly that shape, and the rejection is a pure
    /// EXERCISE-SELECTION verdict. In a locked-menu flow nothing downstream can act on it: the
    /// AI is explicitly forbidden from adding, removing or substituting movements, and the
    /// procedural fallback consumes the same menu. So the finding survived every retry AND the
    /// correction pass, then failed the whole candidate set. Seen live on a 5-day block whose
    /// Legs day was Trap Bar Deadlift / Bulgarian Split Squat / Nordic Curl / Barbell Hip
    /// Thrust / Single-Leg Hip Thrust: two paid candidates plus a paid correction pass, all
    /// scored 5 on the identical unfixable issue, all discarded, and the week shipped from the
    /// procedural fallback with generic cues.
    ///
    /// The validator was also RIGHT about the programming — that day carried two hip-thrust
    /// variants and no bilateral quad stimulus at all. So the repair belongs here, in the one
    /// layer that is allowed to choose exercises, not in a looser validator.
    ///
    /// Driven by `validateLowerSessionBalance` itself rather than a re-statement of its rule,
    /// so the repair and the check cannot drift apart. Every swap must strictly reduce that
    /// day's findings while preserving BASE-001 coverage and each priority's exposure-day
    /// count, so this can never trade one validator failure for another.
    func enforceLowerSessionKneeAnchor(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        trainingIntent: TrainingIntentPlan,
        avoidedExercises: Set<String>
    ) -> [[PreSelectedExercise]] {
        var updated = menus

        for (dayOffset, plan) in blueprint.dayPlans.enumerated()
        where !plan.isRestDay && dayOffset < updated.count && !updated[dayOffset].isEmpty {
            let style = canonicalTrainingStyle(plan.style)
            guard style == "Lower" || style == "Legs" else { continue }

            let focusIntent = focusIntentForArea(plan.focusArea, within: trainingIntent)
            let supportIntents = plan.supportAreas.compactMap { focusIntentForArea($0, within: trainingIntent) }

            // One swap clears the anchor finding; the bound lets a day carrying more than one
            // balance finding keep repairing, and guarantees termination if a swap is a no-op.
            for _ in 0..<2 {
                let currentIssues = Set(
                    lowerSessionBalanceIssues(in: updated[dayOffset], dayOffset: dayOffset, plan: plan)
                )
                guard !currentIssues.isEmpty else { break }
                guard let repaired = kneeAnchorRepairedMenus(
                    updated,
                    dayOffset: dayOffset,
                    plan: plan,
                    currentIssues: currentIssues,
                    blueprint: blueprint,
                    trainingIntent: trainingIntent,
                    focusIntent: focusIntent,
                    supportIntents: supportIntents,
                    avoidedExercises: avoidedExercises
                ) else { break }
                updated = repaired
            }
        }

        return updated
    }

    /// One accepted swap, or nil when no candidate/slot pairing improves the day safely.
    private func kneeAnchorRepairedMenus(
        _ menus: [[PreSelectedExercise]],
        dayOffset: Int,
        plan: BlueprintDayPlan,
        currentIssues: Set<String>,
        blueprint: ProgramBlueprint,
        trainingIntent: TrainingIntentPlan,
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent],
        avoidedExercises: Set<String>
    ) -> [[PreSelectedExercise]]? {
        let style = canonicalTrainingStyle(plan.style)
        // Tuple members have no key paths in Swift, so these stay closures throughout.
        let usedElsewhere = Set(
            menus.indices
                .filter { $0 != dayOffset }
                .flatMap { menus[$0] }
                .map { normalizeExerciseName($0.exerciseName) }
        )
        let gapsBefore = Set(baselineCoverageGaps(in: menus, blueprint: blueprint).map { $0.seed })
        let exposureBefore = priorityExposureDayCounts(in: menus, trainingIntent: trainingIntent)

        // Lowest fatigue cost first: on a session that is already posterior-heavy, the cheapest
        // honest quad stimulus (a leg extension or a machine squat pattern) buys the missing
        // anchor without pushing the day past its fatigue cap.
        for candidate in metadataFocusExerciseCatalog(for: "quads") {
            let key = normalizeExerciseName(candidate.name)
            guard !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(candidate.name)) else { continue }
            guard !usedElsewhere.contains(key) else { continue }
            guard !menus[dayOffset].contains(where: { normalizeExerciseName($0.exerciseName) == key }) else { continue }

            let metadata = exerciseMetadata(forExerciseName: candidate.name, muscleTarget: candidate.target)
            guard kneeDominantAnchorPatterns.contains(metadata.movementPattern) else { continue }

            let probe = WorkoutExerciseResponse(
                exerciseName: candidate.name,
                sets: 3,
                reps: "10-12",
                tempo: "",
                restSeconds: 60,
                notes: "",
                muscleTarget: candidate.target
            )
            guard exerciseMatchesDayStyle(probe, style: style) else { continue }

            let candidateMenu = PreSelectedExercise(
                exerciseName: candidate.name,
                muscleTarget: candidate.target,
                movementPattern: metadata.movementPattern,
                role: proceduralExerciseRole(for: candidate.name, muscleTarget: candidate.target),
                prescribedSets: 1
            )

            // Same expendability order BASE-001 uses: duplicated-pattern non-anchor slots that
            // serve neither the day's focus nor its support areas go first, so the priority
            // work and the day's anchors are never the thing that gets traded away.
            for replaceIndex in baselineCoverageReplacementIndices(
                in: menus[dayOffset],
                focusIntent: focusIntent,
                supportIntents: supportIntents
            ) {
                var proposed = menus
                proposed[dayOffset].remove(at: replaceIndex)
                proposed[dayOffset].insert(candidateMenu, at: replaceIndex)

                let proposedIssues = Set(
                    lowerSessionBalanceIssues(in: proposed[dayOffset], dayOffset: dayOffset, plan: plan)
                )
                guard proposedIssues.isStrictSubset(of: currentIssues) else { continue }

                let gapsAfter = Set(baselineCoverageGaps(in: proposed, blueprint: blueprint).map { $0.seed })
                guard gapsAfter.isSubset(of: gapsBefore) else { continue }

                let exposureAfter = priorityExposureDayCounts(in: proposed, trainingIntent: trainingIntent)
                guard exposureBefore.allSatisfy({ exposureAfter[$0.key, default: 0] >= $0.value }) else { continue }

                return proposed
            }
        }

        return nil
    }

    /// Runs the real validator over a menu by projecting it into the day shape the validator
    /// reads. Reps/tempo/rest are placeholders: `validateLowerSessionBalance` inspects only
    /// exercise identity and movement pattern.
    func lowerSessionBalanceIssues(
        in menu: [PreSelectedExercise],
        dayOffset: Int,
        plan: BlueprintDayPlan
    ) -> [String] {
        let probeDay = WorkoutDayResponse(
            dayNumber: dayOffset + 1,
            dayName: plan.style,
            muscleGroups: "",
            isRestDay: false,
            notes: "",
            exercises: menu.map { item in
                WorkoutExerciseResponse(
                    exerciseName: item.exerciseName,
                    sets: max(1, item.prescribedSets),
                    reps: "10-12",
                    tempo: "",
                    restSeconds: 60,
                    notes: "",
                    muscleTarget: item.muscleTarget
                )
            }
        )
        return validateLowerSessionBalance(
            on: probeDay,
            expectedStyle: canonicalTrainingStyle(plan.style),
            focusArea: plan.focusArea
        )
    }

    /// Distinct training days on which each priority has a directly-crediting exercise. The
    /// knee-anchor swap must never lower one of these — that is the ceiling
    /// `enforcePriorityDirectSetFeasibility` just finished raising, and dropping it here would
    /// hand the user the "missed its direct-set target" finding instead.
    func priorityExposureDayCounts(
        in menus: [[PreSelectedExercise]],
        trainingIntent: TrainingIntentPlan
    ) -> [String: Int] {
        var counts: [String: Int] = [:]
        for priority in trainingIntent.priorities {
            counts[priority.area] = menus.filter { menu in
                menu.contains { exercise in
                    focusStimulusKind(
                        exerciseName: exercise.exerciseName,
                        muscleTarget: exercise.muscleTarget,
                        focusArea: priority.area
                    ) == .prime
                }
            }.count
        }
        return counts
    }

    // MARK: - BASE-001 Baseline Muscle Coverage (menu-level floor)

    /// EvidenceProfile.md BASE-001 [confidence: high]. The per-day selection above only
    /// enforces focus/support coverage, so a whole week could ship with zero direct work
    /// for an unlisted muscle (seen live: no hamstring exposure all week while calves got
    /// 6 sets). For every non-priority major muscle group with zero direct coverage, swap
    /// one expendable slot for the lowest-fatigue direct movement on a style-compatible day.
    /// This pass owns a hard identity floor; the later set allocator cannot repair a missing
    /// exercise, and the AI is explicitly forbidden from changing this menu.
    func enforceBaselineMuscleCoverage(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        trainingIntent: TrainingIntentPlan,
        avoidedExercises: Set<String>,
        allowReplacements: Bool = true,
        maximumExercisesPerDay: Int = 6
    ) -> [[PreSelectedExercise]] {
        var updated = menus
        for group in majorMuscleGroups {
            let aliases = normalizedGroupAliases(forSeed: group.seed)
            guard !isMajorMuscleGroupPrioritized(seed: group.seed, blueprint: blueprint) else { continue }

            let covered = updated.joined().contains { exercise in
                exerciseDirectlyTargets(
                    groupAliases: aliases,
                    exerciseName: exercise.exerciseName,
                    muscleTarget: exercise.muscleTarget
                )
            }
            guard !covered else { continue }

            candidateSearch: for candidate in metadataFocusExerciseCatalog(for: group.seed) {
                guard !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(candidate.name)) else { continue }
                guard exerciseDirectlyTargets(
                    groupAliases: aliases,
                    exerciseName: candidate.name,
                    muscleTarget: candidate.target
                ) else { continue }

                let probe = WorkoutExerciseResponse(
                    exerciseName: candidate.name,
                    sets: 3,
                    reps: "10-12",
                    tempo: "",
                    restSeconds: 60,
                    notes: "",
                    muscleTarget: candidate.target
                )

                for (dayOffset, plan) in blueprint.dayPlans.enumerated()
                where !plan.isRestDay && dayOffset < updated.count && !updated[dayOffset].isEmpty {
                    guard exerciseMatchesDayStyle(probe, style: canonicalTrainingStyle(plan.style)) else { continue }

                    let focusIntent = focusIntentForArea(plan.focusArea, within: trainingIntent)
                    let supportIntents = plan.supportAreas.compactMap { focusIntentForArea($0, within: trainingIntent) }
                    let candidateMenu = PreSelectedExercise(
                        exerciseName: candidate.name,
                        muscleTarget: candidate.target,
                        movementPattern: exerciseMetadata(
                            forExerciseName: candidate.name,
                            muscleTarget: candidate.target
                        ).movementPattern,
                        role: proceduralExerciseRole(for: candidate.name, muscleTarget: candidate.target),
                        prescribedSets: 1
                    )

                    var replaced = false
                    if allowReplacements {
                        let replacementIndices = baselineCoverageReplacementIndices(
                            in: updated[dayOffset],
                            focusIntent: focusIntent,
                            supportIntents: supportIntents
                        )
                        for replaceIndex in replacementIndices {
                            var menusWithoutReplacedSlot = updated
                            menusWithoutReplacedSlot[dayOffset].remove(at: replaceIndex)
                            menusWithoutReplacedSlot[dayOffset].insert(candidateMenu, at: replaceIndex)

                            // The general menu-budget gate also checks unrelated variation ledgers.
                            // Do not let one of those soft identity heuristics defeat BASE-001: this
                            // proposed swap is allowed when it preserves every baseline floor. It still
                            // goes through the normal gate whenever that gate can evaluate it cleanly.
                            let gapsBefore = Set(
                                baselineCoverageGaps(in: updated, blueprint: blueprint).map { $0.seed }
                            )
                            let gapsAfter = Set(
                                baselineCoverageGaps(in: menusWithoutReplacedSlot, blueprint: blueprint).map { $0.seed }
                            )
                            let baselineFloorPreserved = !gapsAfter.contains(group.seed)
                                && gapsAfter.isSubset(of: gapsBefore)
                            guard menuPlanningBudgetAllows(
                                candidateName: candidate.name,
                                candidateTarget: candidate.target,
                                existingMenus: {
                                    var menus = menusWithoutReplacedSlot
                                    menus[dayOffset].remove(at: replaceIndex)
                                    return menus
                                }(),
                                selectedToday: [],
                                blueprint: blueprint
                            ) || baselineFloorPreserved else { continue }

                            updated = menusWithoutReplacedSlot
                            replaced = true
                            break
                        }
                    }
                    if replaced {
                        break candidateSearch
                    }

                    // Keep the owner-directed session ceiling even when no safe replacement
                    // exists. The gap remains visible to validation instead of being hidden
                    // behind a seventh movement.
                    if updated[dayOffset].count < maximumExercisesPerDay {
                        var expandedMenus = updated
                        expandedMenus[dayOffset].append(candidateMenu)
                        let gapsBefore = Set(
                            baselineCoverageGaps(in: updated, blueprint: blueprint).map { $0.seed }
                        )
                        let gapsAfter = Set(
                            baselineCoverageGaps(in: expandedMenus, blueprint: blueprint).map { $0.seed }
                        )
                        let baselineFloorPreserved = !gapsAfter.contains(group.seed)
                            && gapsAfter.isSubset(of: gapsBefore)
                        guard menuPlanningBudgetAllows(
                            candidateName: candidate.name,
                            candidateTarget: candidate.target,
                            existingMenus: updated,
                            selectedToday: [],
                            blueprint: blueprint
                        ) || baselineFloorPreserved else { continue }
                        updated = expandedMenus
                        break candidateSearch
                    }
                }
            }
        }

        return updated
    }

    func baselineCoverageGaps(
        in menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint
    ) -> [(label: String, seed: String)] {
        majorMuscleGroups.compactMap { group in
            guard !isMajorMuscleGroupPrioritized(seed: group.seed, blueprint: blueprint) else { return nil }
            let aliases = normalizedGroupAliases(forSeed: group.seed)
            let covered = menus.joined().contains { exercise in
                exerciseDirectlyTargets(
                    groupAliases: aliases,
                    exerciseName: exercise.exerciseName,
                    muscleTarget: exercise.muscleTarget
                )
            }
            return covered ? nil : group
        }
    }

    // MARK: - Menu-Level Balance Passes (shared additive placement)

    /// How many movements a day may hold before adding another one makes the session worse.
    ///
    /// The owner's hard limit is six, including Upper, Push and Arms sessions.
    /// Older balance passes could append a second maintenance movement to an
    /// already full day; their optional breadth cannot outrank this limit.
    ///
    /// A DELOAD week is capped at the size the planner deliberately built it, and this is the more
    /// important half of the rule. `preSelectedExerciseMenu` drops `targetCount` from 6 to 5 on
    /// the deload week precisely to reduce the work; a pass that then appends movements back would
    /// undo the deload — and would do it MORE eagerly than in a normal week, because a
    /// five-movement day leaves more muscle groups holding a single slot for the breadth pass to
    /// notice. Reduction weeks do not grow. If that leaves a deload week without a row or with a
    /// thin muscle group, the validator reports it and the three loading weeks around it carry the
    /// coverage.
    func comfortableDayExerciseCeiling(forStyle style: String, weekNumber: Int,
        maximumExercisesPerDay: Int = 6) -> Int {
        if MesocyclePhase.isDeloadWeek(weekNumber) {
            return deloadDayExerciseTarget
        }
        return min(maximumExercisesPerDay, canonicalTrainingStyle(style) == "Lower" ? 6 : 8)
    }

    /// Movements per training day on the deload week. Shared with `preSelectedExerciseMenu`'s
    /// `targetCount` so the size the planner builds and the size the balance passes respect cannot
    /// drift apart.
    var deloadDayExerciseTarget: Int { 5 }

    /// Whether a day can absorb one more movement without breaking the budget its plan set.
    ///
    /// The budget is day FATIGUE, and it is now the only one. The session clock used to be checked
    /// here too and no longer is: a session the lifter does not finish is his own scheduling, not
    /// a program that is too long, so nothing may refuse him a movement for projected minutes.
    ///
    /// This is NOT the same question as "can the allocator afford another set", and the difference
    /// is the point. Under FAT-001's linear model an appended movement spends `fatigueCost` x
    /// its floor sets of day fatigue that no later pass can walk back.
    /// `allocateWeeklySetPrescription` guarantees the finished day stays inside its cap only while
    /// the projected day already fits: past that line it can decline to fund further sets, but it
    /// cannot remove the movement that broke the budget.
    ///
    /// Projected at each movement's `minimumSetFloor` rather than at one set, because the floor is
    /// what the day is OBLIGED to deliver and a projection should describe that. Under the step
    /// model this distinction provably changed nothing, and the comment here said so. Under
    /// FAT-001's linear model it is load bearing and it is the binding constraint on every cap in
    /// `sessionFatigueCapsByStyle`: a full day projects 29-30 in the linear unit (an anchor alone
    /// projects 3 x 3 = 9), so any cap below that makes a full-size day unbuildable before a single
    /// extra set is funded. That is why the caps were re-derived rather than scaled, and why
    /// `tools/check_evidence_profile.py` now fails the build if a cap drops under the projection.
    ///
    /// Only `sets`, `exerciseName` and `muscleTarget` are populated. `estimatedDayFatigue` reads
    /// nothing else, and this runs inside the candidate loops of `enforceHorizontalPullCoverage`
    /// and `enforceMaintenanceExposureBreadth` — building rep, tempo and rest strings per
    /// candidate only to discard them was pure waste.
    func seededDayFitsItsBudgets(
        adding candidate: (name: String, target: String),
        to menu: [PreSelectedExercise],
        plan: BlueprintDayPlan
    ) -> Bool {
        let projected = (menu.map { (name: $0.exerciseName, target: $0.muscleTarget) } + [candidate])
            .map { item -> WorkoutExerciseResponse in
                WorkoutExerciseResponse(
                    exerciseName: item.name,
                    sets: minimumSetFloor(
                        forExerciseName: item.name,
                        muscleTarget: item.target
                    ),
                    reps: "",
                    tempo: "",
                    restSeconds: 0,
                    notes: "",
                    muscleTarget: item.target
                )
            }

        return estimatedDayFatigue(for: projected) <= plan.targetFatigueCap
    }

    /// Appends one catalogue exercise to a training day that has room for it, or returns nil when
    /// nothing fits anywhere.
    ///
    /// Deliberately ADDITIVE ONLY — it never evicts an existing movement.
    /// `enforceBaselineMuscleCoverage` owns the eviction path because a muscle with ZERO weekly
    /// exposure is worth trading a slot for. The callers here are correcting a LOPSIDED week, not
    /// an absent muscle, and buying breadth by deleting someone else's only exposure would just
    /// move the problem to a different muscle. When there is no room the week ships as it is and
    /// the validator says so out loud.
    ///
    /// - Parameter deprioritizedDays: days to consider only after every other day has been tried.
    ///   Callers spreading a muscle across the week pass the days that already train it, so a
    ///   second slot lands on a second day rather than stacking onto the first.
    func menusByAppendingBalanceExercise(
        to menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        weekNumber: Int,
        avoidedExercises: Set<String>,
        candidates: [(name: String, target: String)],
        deprioritizedDays: Set<Int> = [],
        maximumExercisesPerDay: Int = 6
    ) -> [[PreSelectedExercise]]? {
        // Lightest day first. Every caller here is evening out a lopsided week, and the day
        // carrying the fewest movements is both the likeliest to have slot, fatigue and time
        // budget left and the one that most needs the work.
        let dayOrder = blueprint.dayPlans.indices
            .filter { dayIndex in
                guard dayIndex < menus.count else { return false }
                return !blueprint.dayPlans[dayIndex].isRestDay && !menus[dayIndex].isEmpty
            }
            .sorted { lhs, rhs in
                let lhsDeferred = deprioritizedDays.contains(lhs)
                let rhsDeferred = deprioritizedDays.contains(rhs)
                if lhsDeferred != rhsDeferred { return !lhsDeferred }
                if menus[lhs].count != menus[rhs].count { return menus[lhs].count < menus[rhs].count }
                return lhs < rhs
            }

        for candidate in candidates {
            guard !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(candidate.name)) else { continue }
            let key = normalizeExerciseName(candidate.name)
            guard !key.isEmpty else { continue }

            let probe = WorkoutExerciseResponse(
                exerciseName: candidate.name,
                sets: 3,
                reps: "10-12",
                tempo: "",
                restSeconds: 60,
                notes: "",
                muscleTarget: candidate.target
            )

            for dayIndex in dayOrder {
                guard menus[dayIndex].count < comfortableDayExerciseCeiling(
                    forStyle: blueprint.dayPlans[dayIndex].style,
                    weekNumber: weekNumber,
                    maximumExercisesPerDay: maximumExercisesPerDay
                ) else { continue }
                guard exerciseMatchesDayStyle(
                    probe,
                    style: canonicalTrainingStyle(blueprint.dayPlans[dayIndex].style)
                ) else { continue }
                guard !menus[dayIndex].contains(where: {
                    normalizeExerciseName($0.exerciseName) == key
                }) else { continue }
                guard dayPatternCapAllows(
                    candidateName: candidate.name,
                    candidateTarget: candidate.target,
                    in: menus[dayIndex].map { ($0.exerciseName, $0.muscleTarget) }
                ) else { continue }
                guard menuPlanningBudgetAllows(
                    candidateName: candidate.name,
                    candidateTarget: candidate.target,
                    existingMenus: menus,
                    selectedToday: [],
                    blueprint: blueprint
                ) else { continue }
                guard seededDayFitsItsBudgets(
                    adding: candidate,
                    to: menus[dayIndex],
                    plan: blueprint.dayPlans[dayIndex]
                ) else { continue }

                let metadata = exerciseMetadata(
                    forExerciseName: candidate.name,
                    muscleTarget: candidate.target
                )
                var updated = menus
                updated[dayIndex].append(
                    PreSelectedExercise(
                        exerciseName: candidate.name,
                        muscleTarget: candidate.target,
                        movementPattern: metadata.movementPattern,
                        role: proceduralExerciseRole(
                            for: candidate.name,
                            muscleTarget: candidate.target
                        ),
                        prescribedSets: 1
                    )
                )
                return updated
            }
        }

        return nil
    }

    // MARK: - Horizontal Pull Coverage (menu-level)

    /// Movement patterns that pull a load toward the torso under real load — the job vertical
    /// pulling does not do.
    ///
    /// "Face Pull" is deliberately NOT here, and the first draft of this fix got it wrong. A face
    /// pull is light rear-delt and external-rotation work at head height; it does not load the
    /// rhomboids and mid-traps through a rowing range. The very week that prompted this rule
    /// contained a Cable Face Pull and still had no rowing anywhere, so counting it would have
    /// left the gap unrepaired while reporting the week clean — worse than not having the rule.
    /// "Upright Row" is out for the same reason: the name says row, the movement is a delt raise.
    var horizontalPullPatterns: Set<String> { ["Row"] }

    /// Overhead pulling — the work that does NOT do rowing's job, used by
    /// `validateBackPatternBalance` to weigh a week's back volume.
    ///
    /// "Pullover" is deliberately excluded even though it is also non-rowing back work. The
    /// balance rule's message says "overhead-pulling sets", and a pullover is shoulder-extension
    /// work rather than a pulldown; counting it would inflate the vertical side and fire the rule
    /// on weeks whose pulldown-to-row ratio is actually fine. Narrow and accurate beats broad and
    /// noisy for a rule whose whole failure mode was being too easy to satisfy.
    var verticalPullPatterns: Set<String> { ["Vertical Pull"] }

    /// Whether the week contains a movement that both uses one of `patterns` AND directly trains
    /// `groupSeed`.
    ///
    /// The muscle condition is not decoration. For an exercise missing from the catalogue,
    /// `inferredExerciseMetadata` assigns the "Row" pattern from the NAME — any name containing
    /// "row" — so a movement carried forward from an earlier program could satisfy a rowing
    /// requirement while training the shoulders. Requiring the movement to actually train the back
    /// makes the rule mean what it says, and costs one condition.
    func menusContainMovementPattern(
        _ patterns: Set<String>,
        trainingGroupSeed groupSeed: String,
        in menus: [[PreSelectedExercise]]
    ) -> Bool {
        let aliases = normalizedGroupAliases(forSeed: groupSeed)
        return menus.joined().contains { exercise in
            guard let pattern = menuMovementPattern(
                forExerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget
            ), patterns.contains(pattern) else { return false }
            return exerciseDirectlyTargets(
                groupAliases: aliases,
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget
            )
        }
    }

    /// Guarantees the week contains at least one ROWING movement whenever it trains the back.
    ///
    /// BASE-001 accounting treats "back" as ONE bucket whose aliases cover Lats, Upper Back and
    /// Mid Back together, so a single pulldown marks the entire bucket covered and no rule ever
    /// asked for a horizontal pull. Seen live: a five-day week whose only back work was
    /// `Lat Pulldown`, `Neutral-Grip Lat Pulldown` and `Pull-Up` — eight sets, all of them
    /// overhead, zero rows — for a lifter whose own analysis said to keep chest-supported rows and
    /// flagged thoracic rounding, which rowing addresses and pulldowns do not.
    ///
    /// The rule is deliberately DIRECTIONAL. A week of rows and no pulldown is not repaired here:
    /// rows still load the lats through a full range, whereas nothing in a vertical pull trains
    /// the rhomboids and mid-traps at their shortened position. Symmetry would look tidier and
    /// would be a claim the evidence does not support.
    ///
    /// Purely additive: a week with no room simply ships without the row, and
    /// `validateBackPatternBalance` reports it rather than the gap passing silently.
    func enforceHorizontalPullCoverage(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        trainingIntent: TrainingIntentPlan,
        weekNumber: Int,
        avoidedExercises: Set<String>,
        lockedPrefixCounts: [Int] = [],
        maximumExercisesPerDay: Int = 6
    ) -> [[PreSelectedExercise]] {
        let backAliases = normalizedGroupAliases(forSeed: "back")
        let trainsBack = menus.joined().contains { exercise in
            exerciseDirectlyTargets(
                groupAliases: backAliases,
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget
            )
        }
        guard trainsBack else { return menus }
        let rowCandidates = metadataFocusExerciseCatalog(for: "back").filter { candidate in
            guard let pattern = menuMovementPattern(
                forExerciseName: candidate.name,
                muscleTarget: candidate.target
            ) else { return false }
            return horizontalPullPatterns.contains(pattern)
        }

        // Selection slots still carry seed sets here; funded balance is checked after allocation.
        if menusContainMovementPattern(horizontalPullPatterns, trainingGroupSeed: "back", in: menus) {
            return menus
        }

        if let appended = menusByAppendingBalanceExercise(
            to: menus,
            blueprint: blueprint,
            weekNumber: weekNumber,
            avoidedExercises: avoidedExercises,
            candidates: rowCandidates,
            maximumExercisesPerDay: maximumExercisesPerDay
        ) {
            return appended
        }

        // Appending failed, so TRADE instead of giving up.
        //
        // This is the half that was missing, and a real week shipped because of it: the lifter's
        // back budget allows 3 distinct movements when recovery is tight
        // (`maintenanceSlotBudgetsAreFeasible`, ceiling 8 at a 3-set dose), the week already held
        // three VERTICAL pulls, and that guard is day-independent — so it rejected every row on
        // every day at once and the week trained the back with no rowing at all. The budget was
        // not really full of back work; it was full of the SAME back work three times over.
        //
        // Trading rather than adding costs no extra fatigue, no extra session minutes and no
        // budget breach, which is why it can succeed exactly where appending cannot. The
        // eviction rules are not invented here: `baselineCoverageReplacementIndices` already
        // picks duplicated-pattern, non-anchor, non-day-intent slots, and the BASE-001 subset
        // check is the same guard `enforceBaselineMuscleCoverage` and the priority pass use, so
        // a trade can never open a zero-coverage hole to close a pattern one.
        //
        // The trade must ALSO leave every maintenance ledger inside its distinct-movement budget,
        // and the first version of this pass never checked that. `menusByAppendingBalanceExercise`
        // enforces `maintenanceSlotBudgetsAreFeasible` on every APPEND; the trade path below
        // bypassed it completely, so a swap that evicted a non-back movement pushed the back group
        // from three distinct movements to FOUR — one past what an 8-set recovery-tight ceiling can
        // dose at three sets apiece.
        //
        // That overrun is not cosmetic, because `maintenanceSlotBudgetsAreFeasible` is a
        // WHOLE-WEEK, ALL-GROUPS predicate. Once any single group is over its cap,
        // `menuPlanningBudgetAllows` returns false for every candidate on every day, and every
        // later additive pass is dead on arrival. `enforceMaintenanceExposureBreadth` runs
        // immediately after this one, so the breach silently disabled it for the entire week: the
        // owner's Week 1 shipped Triceps stuck at ONE slot and 2 weekly sets (the only validator
        // finding of the run), while the back this pass was trying to help came out as four
        // movements at two sets apiece — precisely the fragmentation the three-set dose divisor
        // exists to prevent. The row was bought with the breadth of every other muscle.
        //
        // So prefer a trade that keeps every ledger feasible. In practice that means evicting a
        // VERTICAL PULL to seat the row, which is exactly the intended training outcome: the
        // budget was never full of back work, it was full of the SAME back work three times over.
        // Only when no feasible trade exists anywhere do we fall back to the unconstrained one — a
        // week with a row and one over-budget ledger still beats a week with no rowing at all,
        // which is the failure this whole pass exists to prevent.
        func firstValidTrade(requiringDoseFeasibility: Bool) -> [[PreSelectedExercise]]? {
            for candidate in rowCandidates {
                guard !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(candidate.name)) else { continue }

                let probe = WorkoutExerciseResponse(
                    exerciseName: candidate.name,
                    sets: 3,
                    reps: "10-12",
                    tempo: "",
                    restSeconds: 60,
                    notes: "",
                    muscleTarget: candidate.target
                )

                for (dayIndex, plan) in blueprint.dayPlans.enumerated()
                where !plan.isRestDay && dayIndex < menus.count && !menus[dayIndex].isEmpty {
                    guard exerciseMatchesDayStyle(probe, style: canonicalTrainingStyle(plan.style)) else { continue }

                    let focusIntent = focusIntentForArea(plan.focusArea, within: trainingIntent)
                    let supportIntents = plan.supportAreas.compactMap { focusIntentForArea($0, within: trainingIntent) }
                    let candidateMenu = PreSelectedExercise(
                        exerciseName: candidate.name,
                        muscleTarget: candidate.target,
                        movementPattern: exerciseMetadata(
                            forExerciseName: candidate.name,
                            muscleTarget: candidate.target
                        ).movementPattern,
                        role: proceduralExerciseRole(for: candidate.name, muscleTarget: candidate.target),
                        prescribedSets: 1
                    )

                    for replaceIndex in baselineCoverageReplacementIndices(
                        in: menus[dayIndex],
                        focusIntent: focusIntent,
                        supportIntents: supportIntents
                    ) {
                        let lockedPrefixCount = lockedPrefixCounts.indices.contains(dayIndex) ? lockedPrefixCounts[dayIndex] : 0
                        guard replaceIndex >= lockedPrefixCount else { continue }
                        var swapped = menus
                        swapped[dayIndex].remove(at: replaceIndex)
                        swapped[dayIndex].insert(candidateMenu, at: replaceIndex)

                        // Closure, not a key path: `baselineCoverageGaps` returns tuples and Swift
                        // has no key paths into tuple elements. This mirrors the existing BASE-001
                        // replacement guard exactly.
                        let gapsBefore = Set(baselineCoverageGaps(in: menus, blueprint: blueprint).map { $0.seed })
                        let gapsAfter = Set(baselineCoverageGaps(in: swapped, blueprint: blueprint).map { $0.seed })
                        guard gapsAfter.isSubset(of: gapsBefore) else { continue }

                        if requiringDoseFeasibility {
                            guard maintenanceSlotBudgetsAreFeasible(
                                existingMenus: swapped,
                                selectedToday: [],
                                blueprint: blueprint
                            ) else { continue }
                        }

                        return swapped
                    }
                }
            }

            return nil
        }

        return firstValidTrade(requiringDoseFeasibility: true)
            ?? firstValidTrade(requiringDoseFeasibility: false)
            ?? menus
    }

    // MARK: - Maintenance Breadth (BASE-001 two-exposure floor)

    /// The number of weekly slots a major muscle group needs before its maintenance dose is
    /// reachable at all.
    ///
    /// EvidenceProfile.md BASE-001 asks for two weekly exposures per major group and MAINT-001
    /// puts the maintenance band at roughly 6-10 sets. The allocator can only fill an exercise up
    /// to its ROLE DEFAULT (about 3 sets), so a group holding one slot is structurally capped near
    /// 3 sets no matter how much weekly budget is left — no set-level rule can repair it, because
    /// the shortage is slots, not sets.
    ///
    /// That is exactly what shipped: Triceps held one slot (a single Dip) and received 2 sets for
    /// the week, while Calves held two slots and received 6. Calves are not mentioned anywhere in
    /// that lifter's analysis; triceps at 2 sets/week is below any maintenance definition.
    var maintenanceExposureFloor: Int { 2 }

    /// Every menu slot that directly trains `seed`, as (day index, exercise index) pairs.
    func maintenanceSlots(
        in menus: [[PreSelectedExercise]],
        forSeed seed: String
    ) -> [(day: Int, exercise: Int)] {
        let aliases = normalizedGroupAliases(forSeed: seed)
        return menus.indices.flatMap { dayIndex in
            menus[dayIndex].indices
                .filter { exerciseIndex in
                    exerciseDirectlyTargets(
                        groupAliases: aliases,
                        exerciseName: menus[dayIndex][exerciseIndex].exerciseName,
                        muscleTarget: menus[dayIndex][exerciseIndex].muscleTarget
                    )
                }
                .map { (day: dayIndex, exercise: $0) }
        }
    }

    /// Raises every already-covered non-priority major group to `maintenanceExposureFloor` weekly
    /// slots, spread across distinct days where the week has room.
    ///
    /// Only groups that are ALREADY covered are touched — a group at zero belongs to
    /// `enforceBaselineMuscleCoverage`, which is allowed to evict a slot for it and runs first.
    /// Prioritized groups are skipped because their own allocation owns their volume.
    ///
    /// Best-effort by construction. Every placement still passes the day's slot ceiling, the
    /// movement-pattern cap and the full menu budget, so a week with no room ships unchanged
    /// rather than being forced over its recovery budget to satisfy a breadth rule.
    func enforceMaintenanceExposureBreadth(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        weekNumber: Int,
        avoidedExercises: Set<String>,
        maximumExercisesPerDay: Int = 6
    ) -> [[PreSelectedExercise]] {
        var updated = menus

        for group in majorMuscleGroups {
            guard !isMajorMuscleGroupPrioritized(seed: group.seed, blueprint: blueprint) else { continue }

            // The loop counts SLOTS, not days, and that is the termination argument: a
            // successful placement always adds exactly one slot, so the guard below is strictly
            // closer to failing on every pass. Counting distinct DAYS instead would not
            // terminate — a placement that landed on a day already training the group leaves the
            // day count unchanged, and the loop would keep appending movements until it ran out
            // of candidates. `deprioritizedDays` still steers the new slot onto a fresh day
            // whenever one will take it, which is what BASE-001's two-exposure wording asks for;
            // it is a preference here rather than a requirement precisely so that a week with
            // only one style-compatible day still gets the dose instead of nothing.
            while true {
                let slots = maintenanceSlots(in: updated, forSeed: group.seed)
                guard !slots.isEmpty, slots.count < maintenanceExposureFloor else { break }
                let coveredDays = Set(slots.map { $0.day })

                let alreadyInWeek = Set(updated.joined().map { normalizeExerciseName($0.exerciseName) })
                let aliases = normalizedGroupAliases(forSeed: group.seed)
                let candidates = metadataFocusExerciseCatalog(for: group.seed).filter { candidate in
                    // A second slot has to be a DIFFERENT movement. Repeating the same exercise on
                    // another day would add the exposure but not the variation, and the catalogue
                    // lists the group's own movements first anyway.
                    guard !alreadyInWeek.contains(normalizeExerciseName(candidate.name)) else { return false }
                    return exerciseDirectlyTargets(
                        groupAliases: aliases,
                        exerciseName: candidate.name,
                        muscleTarget: candidate.target
                    )
                }
                guard let expanded = menusByAppendingBalanceExercise(
                    to: updated,
                    blueprint: blueprint,
                    weekNumber: weekNumber,
                    avoidedExercises: avoidedExercises,
                    candidates: candidates,
                    deprioritizedDays: coveredDays,
                    maximumExercisesPerDay: maximumExercisesPerDay
                ) else { break }

                updated = expanded
            }
        }

        return updated
    }

    // MARK: - Session Flow Re-Order

    /// Re-applies ORD-001 running order to every day after the coverage and repair passes.
    ///
    /// Each day is ordered once, during selection. Every pass after that — baseline coverage,
    /// priority feasibility, the knee anchor, and the two balance passes above — APPENDS to the
    /// end of a day, so whatever they added landed last regardless of what it was: a heavy
    /// compound injected to close a coverage gap sat after the isolation work. The menu is locked
    /// before the AI ever sees it and the prompt requires the given order, so last is where it
    /// stayed.
    ///
    /// `lockedPrefixCounts` carries each day's week-to-week continuity lock, and passing it is what
    /// makes this pass safe to run over an already-ordered day.
    ///
    /// An earlier version re-sorted with a lock of zero and claimed a day nothing was appended to
    /// "comes back unchanged". That was false. On a non-focus day in week 2 or later, selection
    /// pins retained anchors to the leading slots AHEAD of role order, so a lifter keeps the same
    /// session shape week to week. Re-sorting without the lock let a movement newly picked THIS
    /// week — an anchor, and therefore band 0 — jump in front of last week's retained openers, and
    /// the day the user recognised quietly changed order for no reason any later pass had caused.
    func reorderedMenusForSessionFlow(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        trainingIntent: TrainingIntentPlan,
        lockedPrefixCounts: [Int]
    ) -> [[PreSelectedExercise]] {
        menus.indices.map { dayIndex -> [PreSelectedExercise] in
            let day = menus[dayIndex]
            guard dayIndex < blueprint.dayPlans.count,
                  !blueprint.dayPlans[dayIndex].isRestDay,
                  day.count > 1
            else { return day }

            // A lock only ever pins LEADING slots, and every later pass appends or swaps in place,
            // so the recorded count still describes this day. Clamped anyway: a pass that shrank a
            // day must not turn the lock into an out-of-range prefix.
            let lockedPrefixCount = dayIndex < lockedPrefixCounts.count
                ? min(max(0, lockedPrefixCounts[dayIndex]), day.count)
                : 0

            // Re-keying below matches on name+target, so two slots sharing both would be
            // interchangeable and could swap each other's `prescribedSets`. Nothing should
            // produce that, and the day is left exactly as it is if anything ever does —
            // a silent set-count swap is a far worse outcome than an unsorted day.
            let identities = Set(day.map { "\($0.exerciseName)#\($0.muscleTarget)" })
            guard identities.count == day.count else { return day }

            let arranged = arrangeProceduralSelection(
                day.map { ($0.exerciseName, $0.muscleTarget) },
                lockedPrefixCount: lockedPrefixCount,
                focusIntent: focusIntentForArea(
                    blueprint.dayPlans[dayIndex].focusArea,
                    within: trainingIntent
                )
            )

            // Re-key by identity rather than rebuilding the entries: `prescribedSets` and the
            // recorded role travel with the exercise, and re-deriving them here would silently
            // discard anything an earlier pass had already decided about this slot.
            var remaining = day
            let reordered = arranged.compactMap { item -> PreSelectedExercise? in
                guard let index = remaining.firstIndex(where: {
                    $0.exerciseName == item.name && $0.muscleTarget == item.target
                }) else { return nil }
                return remaining.remove(at: index)
            }

            // Ordering must never be able to LOSE a movement. If identity re-keying did not
            // account for every slot, keep the day exactly as it was.
            return reordered.count == day.count ? reordered : day
        }
    }

    // MARK: - Priority Direct-Set Feasibility (the "fight")

    /// How many exercise slots for one priority a single session can actually FUND to a real
    /// dose — never more than the flat two-per-session ceiling.
    ///
    /// A session may carry `maxPerSessionDirectSets` direct sets for a priority it does not
    /// focus on, and `maxFocusSessionDirectSets` when it does. Every movement needs at least
    /// `minimumSetFloor` sets to be worth programming. Slots beyond `cap / floor` are therefore
    /// slots the allocator is forbidden to fill: its floor pass reaches the per-session cap check
    /// in `canAddSet`, returns false, and the movement ships at the seed value of ONE SET.
    ///
    /// This is why the below-floor defect resisted three fixes. Each of them looked for more sets
    /// to spend and was blocked by a ceiling that was already spent. The set was never available.
    /// The SLOT should not have existed, and that is a decision made here, before the menu locks.
    ///
    /// Two is the smallest `minimumSetFloor` any role carries — accessory, secondary and core all
    /// use it, an anchor needs three — so this is a NECESSARY condition, not a sufficient one. It
    /// cannot over-restrict a session, and an anchor-heavy priority can still need a
    /// post-allocation backstop.
    ///
    /// One interaction is worth stating rather than leaving to be rediscovered.
    /// `buildBlueprintDayPlans` sets each day's `targetPrioritySlots` from
    /// `prioritySlotsPerSession`, which divides slots by frequency and knows nothing about the
    /// per-session direct cap, so the two can disagree. The exposure is small and it is worth
    /// being exact about why: that field is filled from the day's FOCUS allocation only, and a
    /// focus day is measured here against `maxFocusSessionDirectSets` rather than the tighter
    /// non-focus cap. Where they do disagree the cost is the "was planned for N priority slots"
    /// finding, which is correction-worthy rather than a hard failure — the same bounded cost
    /// `styleFeasibleAllocations` already accepts when it trims a frequency the day plans were
    /// built from. It is the right side to err on: an honest single slot beats a second slot
    /// that ships at one set.
    /// How many movements on a day may be PRIME for that day's focus area, and the reason
    /// selection needs the question at all.
    ///
    /// `dayPatternCapAllows` limits repeats of the same movement PATTERN, and nothing limited
    /// repeats of the same focus AREA. So a Chest focus day filled from a chest-led catalogue
    /// took Incline Dumbbell Press, Machine Chest Press and Machine Incline Press as three
    /// different patterns, all prime for Chest, and kept going. The simulation measured five
    /// prime Chest movements on a day planned for two priority slots.
    ///
    /// That one shape produced three separate validator findings at once, which is why it is
    /// worth stopping here rather than reporting three times:
    ///  * "uses N prime X exercises for Y planned priority slots" — this, directly.
    ///  * "below its role-based minimum of N set(s)" — the day's fatigue budget spread across
    ///    five movements funds none of them to a real dose, and the floor pass cannot recover
    ///    budget that is already spent.
    ///  * "falls below the maintenance weekly volume floor" — every slot the focus area takes
    ///    is a slot some other muscle does not get.
    ///
    /// The limit is `validateSessionFocusDiscipline`'s OWN formula, deliberately. Selection was
    /// producing exactly the shape the validator then complained about, so the fix is to honour
    /// the existing rule rather than invent a second policy that could drift from it.
    ///
    /// Per-session direct-set volume is unchanged by this: `maxFocusSessionDirectSets` already
    /// caps what one session may take, so three movements funded properly reach the same
    /// ceiling five starved ones did. Fewer movements, same volume, real doses.
    func focusPrimeSlotCap(targetPrioritySlots: Int) -> Int {
        max(3, targetPrioritySlots + 1)
    }

    func focusPrimeSelectionAllows(
        candidateName: String,
        candidateTarget: String,
        focusArea: String?,
        selectedToday: [(name: String, target: String)],
        cap: Int
    ) -> Bool {
        guard let focusArea else { return true }
        guard focusStimulusKind(
            exerciseName: candidateName,
            muscleTarget: candidateTarget,
            focusArea: focusArea
        ) == .prime else { return true }

        let primeCount = selectedToday.filter { entry in
            focusStimulusKind(
                exerciseName: entry.name,
                muscleTarget: entry.target,
                focusArea: focusArea
            ) == .prime
        }.count
        return primeCount < cap
    }

    func fundablePrioritySlotsPerSession(
        for allocation: BlueprintPriorityAllocation,
        isFocusDay: Bool
    ) -> Int {
        let sessionDirectCap = isFocusDay
            ? allocation.maxFocusSessionDirectSets
            : allocation.maxPerSessionDirectSets
        let smallestRoleFloor = 2.0
        let fundableSlots = Int((sessionDirectCap / smallestRoleFloor).rounded(.down))
        return max(1, min(2, fundableSlots))
    }

    /// Guarantees each priority actually has directly-crediting exercises spread across enough
    /// distinct training days that its weekly `directSetTarget` is reachable under the blueprint's
    /// per-session caps — BEFORE the allocator funds set counts.
    ///
    /// Without this, a small priority (e.g. Upper Chest, Lateral Deltoids) that the per-day
    /// selection only trained on its single focus day collapses the weekly ceiling to one
    /// session's cap (~8 sets). The allocator then physically cannot reach a ~10-set target, and
    /// the validator reports an unfixable "missed its direct-set target" — the exact failure this
    /// pass removes at the root. It mirrors `enforceBaselineMuscleCoverage`, but keyed on priority
    /// frequency/slot targets instead of zero-coverage, and it only ever swaps a redundant
    /// (duplicated-pattern, non-focus, non-anchor) slot, so no muscle loses its last exposure and
    /// no session grows in length. Menu-locked-safe: the deterministic builder owns the menu here,
    /// exactly where exercise selection is allowed to add work.
    func enforcePriorityDirectSetFeasibility(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        trainingIntent: TrainingIntentPlan,
        weekNumber: Int,
        avoidedExercises: Set<String>,
        maximumExercisesPerDay: Int = 6
    ) -> [[PreSelectedExercise]] {
        var updated = menus

        func credits(_ name: String, _ target: String, area: String) -> Bool {
            focusStimulusKind(
                exerciseName: name,
                muscleTarget: target,
                focusArea: area
            ) == .prime
        }

        for allocation in blueprint.priorityAllocations {
            func feasibilityCandidates() -> [(name: String, target: String)] {
                var seen = Set<String>()
                var candidates: [(name: String, target: String)] = []

                // Reuse established prime movements first. A repeated lift on a second day
                // creates another programmable slot without spending another variation.
                for exercise in updated.joined() {
                    let key = normalizeExerciseName(exercise.exerciseName)
                    guard !seen.contains(key) else { continue }
                    guard focusStimulusKind(
                        exerciseName: exercise.exerciseName,
                        muscleTarget: exercise.muscleTarget,
                        focusArea: allocation.area
                    ) == .prime else { continue }
                    seen.insert(key)
                    candidates.append((exercise.exerciseName, exercise.muscleTarget))
                }

                for candidate in metadataFocusExerciseCatalog(for: allocation.area) {
                    let key = normalizeExerciseName(candidate.name)
                    guard !seen.contains(key) else { continue }
                    seen.insert(key)
                    candidates.append(candidate)
                }
                return candidates
            }

            func creditingCount() -> Int {
                updated.joined().filter { credits($0.exerciseName, $0.muscleTarget, area: allocation.area) }.count
            }
            func creditingDays() -> Set<Int> {
                Set(updated.indices.filter { dayIndex in
                    updated[dayIndex].contains { credits($0.exerciseName, $0.muscleTarget, area: allocation.area) }
                })
            }

            let trainingDays = blueprint.dayPlans.indices.filter { dayIndex in
                guard dayIndex < updated.count else { return false }
                let plan = blueprint.dayPlans[dayIndex]
                return !plan.isRestDay && !updated[dayIndex].isEmpty
            }
            // The allocation names the session styles this priority belongs on, and this pass
            // used to ignore them entirely — any non-rest day would do. That is how a Lateral
            // Deltoids allocation declaring "Push, Upper, Arms" had its third exposure appended
            // to a PULL day the blueprint had assigned no lateral-delt pattern at all. The
            // `exerciseMatchesDayStyle` probe further down did not catch it, and could not: a
            // lateral raise is not illegal on a pull day. What was violated is the plan's own
            // statement about where this priority trains.
            //
            // Off-style days stay available as a last resort rather than being forbidden. A split
            // with no compatible day must still receive its priority work somewhere, and silently
            // dropping to zero coverage would be a worse answer than an imperfect placement.
            // `styleFeasibleAllocations` now trims the frequency target to the compatible days, so
            // in practice this fallback should only fire for a split with no compatible day at all.
            let styleCompatibleDays = trainingDays.filter { dayIndex in
                allocationPrefersStyle(allocation, blueprint.dayPlans[dayIndex].style)
            }
            let candidateDays = styleCompatibleDays.isEmpty ? trainingDays : styleCompatibleDays
            guard !candidateDays.isEmpty else { continue }

            let neededDays = min(allocation.targetFrequency, candidateDays.count)
            // Enough weekly exercise slots that each occurrence can stay near the ~4-set ceiling.
            // A repeated movement on another day is a valid slot and is preferred over needless
            // within-week variation.
            //
            // The capacity term is the sum of what each candidate day can actually FUND, not a
            // flat two per day. Those have to be the same rule: the placement guard below refuses
            // a day its second slot when the day's direct-set cap cannot pay two role floors, so
            // a target that still counted two would send this loop hunting for a slot no day will
            // accept. It terminates either way — `guardRail` and `if !placed` both bound it — but
            // it would be aiming at a number the week is not allowed to reach, and that is the
            // shape of promise this whole change exists to stop making.
            let fundableSlotCapacity = candidateDays.reduce(0) { total, dayIndex in
                let dayIsFocus = blueprint.dayPlans[dayIndex].focusArea.map {
                    normalizedPriorityText($0) == normalizedPriorityText(allocation.area)
                } ?? false
                return total + fundablePrioritySlotsPerSession(
                    for: allocation,
                    isFocusDay: dayIsFocus
                )
            }
            let neededSlots = min(allocation.targetExerciseSlots, fundableSlotCapacity)

            var guardRail = neededSlots + candidateDays.count + 2
            while guardRail > 0 {
                guardRail -= 1
                let days = creditingDays()
                guard days.count < neededDays || creditingCount() < neededSlots else { break }

                // Prefer style-compatible days without priority coverage (raises both day count
                // and slot count); fall back to already-covered days (raises slot count only).
                let orderedDays = candidateDays.sorted { lhs, rhs in
                    let lhsUncovered = !days.contains(lhs)
                    let rhsUncovered = !days.contains(rhs)
                    if lhsUncovered != rhsUncovered { return lhsUncovered }
                    return lhs < rhs
                }

                var placed = false
                dayLoop: for dayIndex in orderedDays {
                    let plan = blueprint.dayPlans[dayIndex]
                    // Never over-stack one session with a single priority, and never hand a
                    // session more slots for this priority than that session is allowed to FUND.
                    //
                    // The flat ceiling of two was the second half of the 2026-09-08 Week 1
                    // failure. A session may carry `maxPerSessionDirectSets` direct sets for a
                    // non-focus priority — 3 for a 6-set, 2-exposure allocation like Core/Abs —
                    // while every `.core` or accessory movement needs `minimumSetFloor` = 2 sets
                    // to be worth programming at all. Two slots against a cap of three is
                    // arithmetically unfundable: the allocator's floor pass reaches the
                    // per-session cap check in `canAddSet`, returns false, and the movement ships
                    // at the seed value of ONE SET. Three previous attempts tried to fix that by
                    // finding more sets to spend, and all three were blocked by a ceiling that
                    // was already spent. The set was never available; the SLOT should never have
                    // been created.
                    //
                    // Two sets is the smallest `minimumSetFloor` any role carries (accessory,
                    // secondary and core; an anchor needs three), so this is a NECESSARY
                    // condition rather than a sufficient one — it cannot over-restrict, and an
                    // anchor-heavy priority can still need the post-allocation backstop.
                    let dayCredits = updated[dayIndex].filter {
                        credits($0.exerciseName, $0.muscleTarget, area: allocation.area)
                    }.count
                    let dayIsFocus = plan.focusArea.map {
                        normalizedPriorityText($0) == normalizedPriorityText(allocation.area)
                    } ?? false
                    guard dayCredits < fundablePrioritySlotsPerSession(
                        for: allocation,
                        isFocusDay: dayIsFocus
                    ) else { continue }

                    let focusIntent = focusIntentForArea(plan.focusArea, within: trainingIntent)
                    let supportIntents = plan.supportAreas.compactMap { focusIntentForArea($0, within: trainingIntent) }

                    for candidate in feasibilityCandidates() {
                        let key = normalizeExerciseName(candidate.name)
                        guard !updated[dayIndex].contains(where: {
                            normalizeExerciseName($0.exerciseName) == key
                        }) else { continue }
                        guard !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(candidate.name)) else { continue }
                        guard credits(candidate.name, candidate.target, area: allocation.area) else { continue }

                        let probe = WorkoutExerciseResponse(
                            exerciseName: candidate.name,
                            sets: 1,
                            reps: "",
                            tempo: "",
                            restSeconds: 0,
                            notes: "",
                            muscleTarget: candidate.target
                        )
                        guard exerciseMatchesDayStyle(probe, style: canonicalTrainingStyle(plan.style)) else { continue }
                        let replacementIndices = baselineCoverageReplacementIndices(
                            in: updated[dayIndex],
                            focusIntent: focusIntent,
                            supportIntents: supportIntents
                        )

                        // Priority coverage has the same capacity rule as BASE-001. Use an
                        // available validator-approved slot before asking a later fallback to
                        // trade away a baseline movement for another priority touch.
                        // Deload-aware. This pass exists to reach a priority's VOLUME target, and
                        // the deload week reduces volume on purpose — growing a deload day to hit
                        // a target the week is deliberately not chasing defeats the week. The
                        // zero-coverage pass keeps the flat ceiling, because a muscle receiving no
                        // work at all is worth one movement even on a deload.
                        if updated[dayIndex].count < comfortableDayExerciseCeiling(
                               forStyle: plan.style,
                               weekNumber: weekNumber,
                               maximumExercisesPerDay: maximumExercisesPerDay
                           ),
                           !blueprint.calibration.recoveryConstrained,
                           !blueprint.calibration.poorNutritionAdherence,
                           !updated[dayIndex].contains(where: {
                               normalizeExerciseName($0.exerciseName) == key
                           }),
                           dayPatternCapAllows(
                               candidateName: candidate.name,
                               candidateTarget: candidate.target,
                               in: updated[dayIndex].map { ($0.exerciseName, $0.muscleTarget) }
                           ),
                           menuPlanningBudgetAllows(
                               candidateName: candidate.name,
                               candidateTarget: candidate.target,
                               existingMenus: updated,
                               selectedToday: [],
                               blueprint: blueprint
                           ) {
                            let metadata = exerciseMetadata(forExerciseName: candidate.name, muscleTarget: candidate.target)
                            updated[dayIndex].append(PreSelectedExercise(
                                exerciseName: candidate.name,
                                muscleTarget: candidate.target,
                                movementPattern: metadata.movementPattern,
                                role: proceduralExerciseRole(for: candidate.name, muscleTarget: candidate.target),
                                prescribedSets: 1
                            ))
                            placed = true
                            break dayLoop
                        }

                        for replaceIndex in replacementIndices {
                            // Do not evict a slot that already credits this same priority (net-zero swap).
                            let evicted = updated[dayIndex][replaceIndex]
                            guard !credits(evicted.exerciseName, evicted.muscleTarget, area: allocation.area) else { continue }
                            // A six-slot day now reaches replacement more often. BASE-001 below
                            // excludes priorities, so preserve every other priority's prime
                            // appearance before trading this slot for the current one.
                            let losesOtherPriority = blueprint.priorityAllocations.contains { other in
                                guard normalizedPriorityText(other.area) != normalizedPriorityText(allocation.area) else {
                                    return false
                                }
                                return credits(evicted.exerciseName, evicted.muscleTarget, area: other.area)
                                    && !credits(candidate.name, candidate.target, area: other.area)
                            }
                            guard !losesOtherPriority else { continue }

                            // Priority feasibility is downstream of BASE-001. Never evict the
                            // only direct movement for another non-priority major group while
                            // trying to add a priority slot.
                            let baselineGapsBefore = Set(
                                baselineCoverageGaps(in: updated, blueprint: blueprint).map { $0.seed }
                            )
                            var menusWithoutReplacedSlot = updated
                            menusWithoutReplacedSlot[dayIndex].remove(at: replaceIndex)
                            let baselineGapsAfter = Set(
                                baselineCoverageGaps(in: menusWithoutReplacedSlot, blueprint: blueprint).map { $0.seed }
                            )
                            guard baselineGapsAfter.isSubset(of: baselineGapsBefore) else { continue }
                            guard menuPlanningBudgetAllows(
                                candidateName: candidate.name,
                                candidateTarget: candidate.target,
                                existingMenus: menusWithoutReplacedSlot,
                                selectedToday: [],
                                blueprint: blueprint
                            ) else { continue }

                            let metadata = exerciseMetadata(forExerciseName: candidate.name, muscleTarget: candidate.target)
                            updated[dayIndex][replaceIndex] = PreSelectedExercise(
                                exerciseName: candidate.name,
                                muscleTarget: candidate.target,
                                movementPattern: metadata.movementPattern,
                                role: proceduralExerciseRole(for: candidate.name, muscleTarget: candidate.target),
                                prescribedSets: 1
                            )
                            placed = true
                            break dayLoop
                        }
                    }
                }
                if !placed { break }
            }
        }

        return updated
    }

    // MARK: - Weekly Set Allocation

    struct SetAllocationCandidate {
        let menus: [[PreSelectedExercise]]
        let floorReserved: Bool
        let roleFloorAdmission: RoleFloorAdmission
    }

    // Internal plan construction. The public boundary compares candidates before publishing.
    func allocateSetPrescriptionCandidate(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        weekNumber: Int,
        reserveMaintenanceMinimum: Bool,
        minimumReservationGroups: Set<String>? = nil,
        lockedPrefixCounts: [Int] = [],
        appearancePlanningReport: ((String) -> Void)? = nil,
        setFundingReport: (([SetFundingObservation]) -> Void)? = nil,
        maximumAppearanceStates: Int = 512,
        publishConflictLogs: Bool = true
    ) -> SetAllocationCandidate {
        // Deload policy stays on its existing path. Loading weeks reserve all appearance
        // floors before any optional set funding. An unresolved candidate-pool conflict is
        // not a feasible solution: retain the legacy result and expose the search outcome.
        let reservation = MesocyclePhase.isDeloadWeek(weekNumber) ? nil : reserveWeeklyAppearanceFloors(
            menus, blueprint: blueprint, weekNumber: weekNumber, lockedPrefixCounts: lockedPrefixCounts,
            maximumStates: maximumAppearanceStates
        )
        let floorReserved: Bool
        if let reservation, case .admitted = reservation.outcome {
            floorReserved = true
            appearancePlanningReport?("reserved role floors; candidates=\(menus.joined().count); admitted=\(reservation.menus.joined().count)")
        } else {
            floorReserved = false
            if let reservation {
                let message = "APPEARANCE PLANNING CONFLICT (legacy allocation retained): \(reservation.outcome)"
                if publishConflictLogs { print(message) }
                appearancePlanningReport?(message)
            } else {
                appearancePlanningReport?("deload: legacy policy unchanged")
            }
        }
        var allocated = (reservation?.menus ?? menus).map { menu in
            menu.map { exercise in
                var seeded = exercise
                if !floorReserved { seeded.prescribedSets = 1 }
                return seeded
            }
        }
        let limits = setBudgetLimits(for: blueprint)
        let allocations = blueprint.priorityAllocations
        let budgetAccounting = weeklyExerciseAccounting(for: allocated, blueprint: blueprint)
        let maintenanceGroups = budgetAccounting.groups
        let accounting = budgetAccounting.exercises
        let focusMatch = limits.focusMatch

        func response(dayIndex: Int, exerciseIndex: Int, addingSet: Bool = false) -> WorkoutExerciseResponse {
            let exercise = allocated[dayIndex][exerciseIndex]
            let sets = exercise.prescribedSets + (addingSet ? 1 : 0)
            let reps = proceduralRepRange(
                for: weekNumber,
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget
            )
            return WorkoutExerciseResponse(
                exerciseName: exercise.exerciseName,
                sets: sets,
                reps: reps,
                tempo: proceduralTempo(
                    for: weekNumber,
                    exerciseName: exercise.exerciseName,
                    muscleTarget: exercise.muscleTarget,
                    reps: reps
                ),
                restSeconds: proceduralRestSeconds(
                    for: exercise.exerciseName,
                    muscleTarget: exercise.muscleTarget
                ),
                notes: "",
                muscleTarget: exercise.muscleTarget
            )
        }

        func maintenanceSets(groupIndex: Int, addingAt location: (Int, Int)? = nil) -> Double {
            var total = 0.0
            for dayIndex in allocated.indices {
                for exerciseIndex in allocated[dayIndex].indices
                    where accounting[dayIndex][exerciseIndex].groupTargets[groupIndex] {
                    let extra = location?.0 == dayIndex && location?.1 == exerciseIndex ? 1 : 0
                    total += Double(allocated[dayIndex][exerciseIndex].prescribedSets + extra)
                }
            }
            return total
        }

        func priorityCoverage(
            allocIndex: Int,
            addingAt location: (Int, Int)? = nil
        ) -> (direct: Double, weighted: Double) {
            var direct = 0.0
            var weighted = 0.0
            for dayIndex in allocated.indices {
                for exerciseIndex in allocated[dayIndex].indices {
                    let extra = location?.0 == dayIndex && location?.1 == exerciseIndex ? 1 : 0
                    let sets = Double(allocated[dayIndex][exerciseIndex].prescribedSets + extra)
                    let acct = accounting[dayIndex][exerciseIndex]
                    direct += sets * acct.unitDirect[allocIndex]
                    weighted += sets * acct.unitWeighted[allocIndex]
                }
            }
            return (direct, weighted)
        }

        func nextSetRejection(dayIndex: Int, exerciseIndex: Int, allowFloorOvershoot: Bool = false) -> SetFundingRejection? {
            let exercise = allocated[dayIndex][exerciseIndex]
            let roleDefault = proceduralSets(for: weekNumber, exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget, goalPolicy: blueprint.calibration.goalPolicy,
                    holdsStartingSets: blueprint.calibration.recoveryConstrained)
            let isPrimePriorityExercise = allocations.indices.contains { allocIndex in
                accounting[dayIndex][exerciseIndex].unitDirect[allocIndex] > 0
                    && accounting[dayIndex][exerciseIndex].qualityScore[allocIndex] == 30
            }
            // Preserve the existing any-priority allowance; reservation's capacity bound
            // remains allocation-specific. They must not be conflated in this extraction.
            // Not in the deload: the four-set allowance is what kept priorities at full volume there.
            let setCeiling = isPrimePriorityExercise && !MesocyclePhase.isDeloadWeek(weekNumber)
                ? max(roleDefault, 4) : roleDefault
            guard exercise.prescribedSets < setCeiling else {
                return .init(kind: .role, subject: exercise.exerciseName,
                    projected: Double(exercise.prescribedSets) + 1, limit: Double(setCeiling))
            }

            for groupIndex in maintenanceGroups.indices
                where accounting[dayIndex][exerciseIndex].groupTargets[groupIndex] {
                let projected = maintenanceSets(groupIndex: groupIndex, addingAt: (dayIndex, exerciseIndex))
                let ceiling = limits.maintenanceFundingCeiling(for: maintenanceGroups[groupIndex].label)
                guard projected <= ceiling else {
                    return .init(kind: .maintenance, subject: maintenanceGroups[groupIndex].label,
                        projected: projected, limit: ceiling)
                }
            }

            // Check every credited priority, not only the one currently being funded.
            // Existing overage in an unrelated priority still does not refuse this set.
            for allocIndex in allocations.indices {
                let current = priorityCoverage(allocIndex: allocIndex)
                let projected = priorityCoverage(allocIndex: allocIndex, addingAt: (dayIndex, exerciseIndex))
                let addsDirectCredit = projected.direct > current.direct + 0.01
                let ceiling = allowFloorOvershoot
                    ? limits.floorWeeklyPriority[allocIndex] : limits.normalWeeklyPriority[allocIndex]
                guard !addsDirectCredit || projected.direct <= ceiling else {
                    return .init(kind: .weeklyPriority, subject: allocations[allocIndex].area,
                        projected: projected.direct, limit: ceiling)
                }
            }

            guard dayIndex < blueprint.dayPlans.count else {
                return .init(kind: .missingDayPlan, subject: "Day \(dayIndex + 1)", projected: nil, limit: nil)
            }
            let dayExercises = allocated[dayIndex].indices.map { index in
                response(dayIndex: dayIndex, exerciseIndex: index, addingSet: index == exerciseIndex)
            }
            // Fatigue, not projected session minutes, governs this gate.
            let projectedFatigue = estimatedDayFatigue(for: dayExercises)
            guard projectedFatigue <= limits.fatigue[dayIndex] else {
                return .init(kind: .fatigue, subject: "Day \(dayIndex + 1)",
                    projected: Double(projectedFatigue), limit: Double(limits.fatigue[dayIndex]))
            }

            for allocIndex in allocations.indices {
                guard accounting[dayIndex][exerciseIndex].unitDirect[allocIndex] > 0 else { continue }
                var dayDirectSets = 0.0
                for index in allocated[dayIndex].indices {
                    let extra = index == exerciseIndex ? 1 : 0
                    dayDirectSets += Double(allocated[dayIndex][index].prescribedSets + extra)
                        * accounting[dayIndex][index].unitDirect[allocIndex]
                }
                let cap = limits.sessionFundingCeiling(day: dayIndex, allocation: allocIndex)
                guard dayDirectSets <= cap else {
                    return .init(kind: .sessionPriority, subject: allocations[allocIndex].area,
                        projected: dayDirectSets, limit: cap)
                }
            }
            return nil
        }

        func canAddSet(dayIndex: Int, exerciseIndex: Int, allowFloorOvershoot: Bool = false) -> Bool {
            nextSetRejection(dayIndex: dayIndex, exerciseIndex: exerciseIndex,
                allowFloorOvershoot: allowFloorOvershoot) == nil
        }

        // Reserve MAINT-001's minimum dose before optional funding can spend its budget.
        // Applies only to admitted loading menus, not prioritized residue or deloads.
        // This is bounded greedy funding, NOT proof that all objectives are jointly feasible.
        // UserJourneySimulationTests exercises the original shared quad/glute conflict.
        if floorReserved && reserveMaintenanceMinimum {
            let tight = blueprint.calibration.recoveryConstrained || blueprint.calibration.poorNutritionAdherence
            let minimum = WorkoutSetBudgetPolicy.maintenanceFloor(recoveryTight: tight)
            for groupIndex in maintenanceGroups.indices where !maintenanceGroups[groupIndex].residueOnly {
                guard minimumReservationGroups?.contains(maintenanceGroups[groupIndex].label) ?? true else { continue }
                while maintenanceSets(groupIndex: groupIndex) + 0.01 < minimum {
                    let candidates = allocated.indices.flatMap { day in
                        allocated[day].indices.compactMap { index -> (Int, Int)? in
                            guard accounting[day][index].groupTargets[groupIndex],
                                  canAddSet(dayIndex: day, exerciseIndex: index) else { return nil }
                            return (day, index)
                        }
                    }
                    guard let target = candidates.first else { break }
                    allocated[target.0][target.1].prescribedSets += 1
                }
            }
        }

        // Fund blueprint priorities before distributing optional maintenance volume.
        for allocIndex in allocations.indices {
            let allocation = allocations[allocIndex]
            let meaningfulThreshold = minimumMeaningfulPriorityExposureSets(for: allocation.area)
            let candidateDays = allocated.indices
                .filter { dayIndex in
                    allocated[dayIndex].indices.contains { exerciseIndex in
                        accounting[dayIndex][exerciseIndex].unitDirect[allocIndex] > 0
                    }
                }
                .sorted { lhs, rhs in
                    let lhsFocus = focusMatch[lhs][allocIndex]
                    let rhsFocus = focusMatch[rhs][allocIndex]
                    if lhsFocus != rhsFocus { return lhsFocus }
                    return lhs < rhs
                }

            // Establish distinct meaningful exposures first so the weekly total cannot be
            // concentrated into one impressive-looking day while frequency quietly misses.
            for dayIndex in candidateDays.prefix(allocation.targetFrequency) {
                var exposureGuardRail = 12
                while exposureGuardRail > 0 {
                    exposureGuardRail -= 1
                    var dayDirectSets = 0.0
                    for exerciseIndex in allocated[dayIndex].indices {
                        dayDirectSets += Double(allocated[dayIndex][exerciseIndex].prescribedSets)
                            * accounting[dayIndex][exerciseIndex].unitDirect[allocIndex]
                    }
                    guard dayDirectSets + 0.01 < meaningfulThreshold else { break }

                    let candidates = allocated[dayIndex].indices.compactMap { exerciseIndex -> (Int, Int)? in
                        guard canAddSet(dayIndex: dayIndex, exerciseIndex: exerciseIndex) else { return nil }
                        guard accounting[dayIndex][exerciseIndex].unitDirect[allocIndex] > 0 else { return nil }
                        let qualityScore = accounting[dayIndex][exerciseIndex].qualityScore[allocIndex]
                        return (exerciseIndex, qualityScore - allocated[dayIndex][exerciseIndex].prescribedSets)
                    }
                    guard let target = candidates.max(by: { $0.1 < $1.1 }) else { break }
                    allocated[dayIndex][target.0].prescribedSets += 1
                }
            }

            var guardRail = 80
            while guardRail > 0 {
                guardRail -= 1
                let current = priorityCoverage(allocIndex: allocIndex)
                guard current.direct + 0.01 < allocation.directSetTarget
                        || current.weighted + 0.01 < allocation.weightedStimulusTarget else { break }

                let candidates = allocated.indices.flatMap { dayIndex in
                    allocated[dayIndex].indices.compactMap { exerciseIndex -> (Int, Int, Int)? in
                        guard canAddSet(dayIndex: dayIndex, exerciseIndex: exerciseIndex) else { return nil }
                        let acct = accounting[dayIndex][exerciseIndex]
                        guard acct.unitDirect[allocIndex] > 0 || acct.unitWeighted[allocIndex] > 0 else { return nil }
                        let focusBonus = focusMatch[dayIndex][allocIndex] ? 5 : 0
                        // Floor first, quality second. This loop optimizes WEEKLY AGGREGATE volume
                        // and is otherwise indifferent to how that volume lands per movement, so
                        // quality score decides everything: a prime movement already at three sets
                        // scores 30-3=27 and beats an accessory still sitting at its seed of one,
                        // which scores 10-1=9. The prime keeps winning until the weekly target is
                        // met, the budget is gone, and the accessory is stranded at ONE SET — below
                        // `minimumSetFloor`, and unfixable by the floor pass afterwards because
                        // lifting it would cross the over-volume hard-fail line the earlier sets
                        // already spent. The recovery-tight regression fixture shipped exactly that:
                        // "Behind-the-Back Cable Lateral Raise#1" on day 1, four distinct lateral
                        // raises sharing an ~11.5-set budget.
                        //
                        // A bonus larger than any quality score guarantees every movement reaches a
                        // dose worth performing before any movement is pushed beyond it. Nothing is
                        // spent that would not have been spent anyway — only the order changes —
                        // and `canAddSet` still owns every ceiling.
                        let belowFloorBonus = allocated[dayIndex][exerciseIndex].prescribedSets < acct.setFloor ? 100 : 0
                        return (dayIndex, exerciseIndex, acct.qualityScore[allocIndex] + focusBonus + belowFloorBonus - allocated[dayIndex][exerciseIndex].prescribedSets)
                    }
                }
                guard let target = candidates.max(by: { $0.2 < $1.2 }) else { break }
                allocated[target.0][target.1].prescribedSets += 1
            }
        }

        // Fill useful maintenance work toward role defaults without ever exceeding a
        // shared weekly budget. Multi-primary exercises debit every affected group.
        //
        // FLOOR FIRST, exactly as the priority loop above does it, and for the same reason. This
        // used to sweep day/exercise in index order, adding one set to every eligible movement
        // per pass. That reads as fair round-robin and is not: `canAddSet` starts refusing part
        // way through a sweep once the day's fatigue cap is reached, so whichever movements sit
        // later in the day's order are the ones left short — and the loop is indifferent to
        // whether a movement has reached `minimumSetFloor`, so it will happily take an exercise
        // from three sets to four while another sits at ONE, below the dose this app itself
        // treats as the minimum worth programming. The floor pass afterwards cannot rescue it,
        // because by then the budget it would need is spent.
        //
        // The simulation measured 25 below-floor prescriptions across five personas before this
        // — Trap Bar Deadlift at 1 set against a floor of 3, lateral raises and pressdowns at 1
        // against 2. As in the priority loop, a bonus larger than any set count guarantees every
        // movement reaches a dose worth performing before any movement is pushed beyond it.
        // Nothing is spent that would not have been spent anyway; only the order changes, and
        // `canAddSet` still owns every ceiling.
        //
        // The guard rail counts SETS now, not sweeps, because this adds one set per iteration
        // rather than one per exercise per iteration. Sized to the most the ceilings could ever
        // permit so the bound can never truncate a legitimate fill.
        var maintenanceGuardRail = allocated.reduce(0) { $0 + $1.count } * 8 + 16
        while maintenanceGuardRail > 0 {
            maintenanceGuardRail -= 1
            let candidates = allocated.indices.flatMap { dayIndex in
                allocated[dayIndex].indices.compactMap { exerciseIndex -> (Int, Int, Int)? in
                    let acct = accounting[dayIndex][exerciseIndex]
                    guard acct.groupTargets.contains(true) else { return nil }
                    guard canAddSet(dayIndex: dayIndex, exerciseIndex: exerciseIndex) else { return nil }
                    let prescribed = allocated[dayIndex][exerciseIndex].prescribedSets
                    let belowFloorBonus = prescribed < acct.setFloor ? 100 : 0
                    return (dayIndex, exerciseIndex, belowFloorBonus - prescribed)
                }
            }
            guard let target = candidates.max(by: { $0.2 < $1.2 }) else { break }
            allocated[target.0][target.1].prescribedSets += 1
        }

        // Per-exercise minimum-dose floor. The funding loops above optimize weekly aggregate
        // priority/maintenance volume and are indifferent to how it lands per movement, so an
        // exercise can still sit at the seed value of one set — below the two-set (accessory/
        // secondary) / three-set (anchor) floor `minimumSetFloor` treats as the minimum worth
        // programming and that the reduction path already refuses to cross. Lift every under-floor
        // exercise to its role floor wherever recoverability allows, reusing canAddSet's hard-fail
        // guards (day fatigue, session time, per-session and maintenance ceilings) with a bounded
        // overshoot of the soft weekly target so a real dose never tips into an over-volume hard
        // failure. The priority/maintenance breadth gates keep this from having much to do; this
        // is the belt-and-suspenders guarantee that nothing ships below its floor.
        for dayIndex in allocated.indices {
            for exerciseIndex in allocated[dayIndex].indices {
                let floor = minimumSetFloor(
                    for: response(dayIndex: dayIndex, exerciseIndex: exerciseIndex)
                )
                while allocated[dayIndex][exerciseIndex].prescribedSets < floor
                    && canAddSet(
                        dayIndex: dayIndex,
                        exerciseIndex: exerciseIndex,
                        allowFloorOvershoot: true
                    ) {
                    allocated[dayIndex][exerciseIndex].prescribedSets += 1
                }
            }
        }

        // Redistribution backstop. The floor pass above can only ADD sets, so it is helpless
        // exactly where the week has no room left to add. Under the step model day fatigue
        // provably could not have been the refusal — a movement was charged its full cost at one
        // set and the multiplier did not move until four, so a second set was free. Under
        // FAT-001's linear model that is no longer true: a second set costs `fatigueCost`, so the
        // day cap CAN now be what refuses. Volume is still the usual refusal — the priority's
        // weekly ceiling or the per-session direct cap — but it is no longer the only one. The
        // transfer below is safe either way, because it is set-neutral within the day and every
        // guard still decides. The week already holds those sets. They are
        // simply on the wrong movements — one lift at four sets beside another at one.
        //
        // So move a set instead of buying one. A same-day transfer leaves the weekly and
        // per-session ledgers untouched, which is why it can succeed where adding cannot, and
        // it lowers day fatigue if anything, because the donor may drop back below the
        // four-set multiplier. Trading 4+1 for 3+2 turns one movement that was not worth
        // performing into two that are.
        //
        // Every guard is the existing one: the donor is decremented first and the recipient is
        // then offered to `canAddSet`, so no ceiling is re-implemented here and none can be
        // bypassed. A donor never falls below its own floor, so this cannot rob one movement to
        // pay another. Total sets for the day are unchanged.
        //
        // Terminating: each successful trade strictly reduces the day's total below-floor
        // deficit and never creates a new one, and the guard rail bounds the pathological case.
        for dayIndex in allocated.indices {
            var tradeGuardRail = allocated[dayIndex].count * 4 + 8
            while tradeGuardRail > 0 {
                tradeGuardRail -= 1
                guard let needy = allocated[dayIndex].indices.first(where: { index in
                    allocated[dayIndex][index].prescribedSets < accounting[dayIndex][index].setFloor
                }) else { break }

                // Deepest donor first, index as the tie-break so the choice is reproducible.
                let donors = allocated[dayIndex].indices
                    .filter { index in
                        index != needy
                            && allocated[dayIndex][index].prescribedSets > accounting[dayIndex][index].setFloor
                    }
                    .sorted { lhs, rhs in
                        let lhsSets = allocated[dayIndex][lhs].prescribedSets
                        let rhsSets = allocated[dayIndex][rhs].prescribedSets
                        return lhsSets == rhsSets ? lhs < rhs : lhsSets > rhsSets
                    }

                var traded = false
                for donor in donors {
                    allocated[dayIndex][donor].prescribedSets -= 1
                    if canAddSet(
                        dayIndex: dayIndex,
                        exerciseIndex: needy,
                        allowFloorOvershoot: true
                    ) {
                        allocated[dayIndex][needy].prescribedSets += 1
                        traded = true
                        break
                    }
                    allocated[dayIndex][donor].prescribedSets += 1
                }
                guard traded else { break }
            }
        }

        let consistencyIssues = allocationLedgerConsistencyIssues(
            allocated,
            blueprint: blueprint
        )
        assert(
            consistencyIssues.isEmpty,
            "Weekly allocation and validator stimulus ledgers diverged: \(consistencyIssues.joined(separator: " | "))"
        )
        // Evaluate the SAME normal-funding gate against the final state, only on request.
        // A first blocker is evidence about one next set, not proof no alternative plan fits.
        if let setFundingReport {
            setFundingReport(allocated.indices.flatMap { day in
                allocated[day].indices.map { index in
                    let exercise = allocated[day][index]
                    return SetFundingObservation(dayIndex: day, exerciseIndex: index,
                        exerciseName: exercise.exerciseName, muscleTarget: exercise.muscleTarget,
                        prescribedSets: exercise.prescribedSets,
                        rejection: nextSetRejection(dayIndex: day, exerciseIndex: index))
                }
            })
        }
        let admission: RoleFloorAdmission
        switch reservation?.outcome {
        case .none: admission = .deloadPolicy
        case .admitted?: admission = .admitted
        case .infeasible(let reasons)?: admission = .infeasible(reasons)
        case .searchLimit(let reasons)?: admission = .searchLimit(reasons)
        }
        return SetAllocationCandidate(menus: allocated, floorReserved: floorReserved, roleFloorAdmission: admission)
    }

    /// The allocator and validator must derive identical priority totals from the locked menu.
    /// Keeping this check at the planning boundary prevents a future accounting change from
    /// producing a menu that looks funded to allocation but deterministically fails validation.
    func allocationLedgerConsistencyIssues(
        _ menus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint
    ) -> [String] {
        let days = menus.indices.map { dayIndex in
            let exercises = menus[dayIndex].map { exercise in
                WorkoutExerciseResponse(
                    exerciseName: exercise.exerciseName,
                    sets: exercise.prescribedSets,
                    reps: "",
                    tempo: "",
                    restSeconds: 0,
                    notes: "",
                    muscleTarget: exercise.muscleTarget
                )
            }
            return WorkoutDayResponse(
                dayNumber: dayIndex + 1,
                dayName: "Planning Day \(dayIndex + 1)",
                muscleGroups: "Planning",
                isRestDay: exercises.isEmpty,
                notes: "",
                exercises: exercises
            )
        }
        let report = buildWeekStimulusReport(from: days)

        return blueprint.priorityAllocations.compactMap { allocation in
            let allocated = days.reduce(into: StimulusCredit.none) { total, day in
                for exercise in day.exercises {
                    let credit = stimulusCredit(for: exercise, area: allocation.area)
                    total = StimulusCredit(
                        directSets: total.directSets + credit.directSets,
                        weightedStimulus: total.weightedStimulus + credit.weightedStimulus
                    )
                }
            }
            let validated = priorityCoverage(for: allocation, stimulusReport: report)
            guard abs(allocated.directSets - validated.directSets) > 0.01
                    || abs(allocated.weightedStimulus - validated.weightedStimulus) > 0.01 else {
                return nil
            }
            return "\(allocation.area): allocator \(formatStimulusValue(allocated.directSets))/\(formatStimulusValue(allocated.weightedStimulus)), validator \(formatStimulusValue(validated.directSets))/\(formatStimulusValue(validated.weightedStimulus))"
        }
    }

    /// Slots the coverage pass may sacrifice, in preference order: first duplicated-pattern
    /// movements, then other non-focus/support non-anchor movements. Returning all legal slots
    /// matters because the first candidate can be the only exposure for another baseline group.
    func baselineCoverageReplacementIndices(
        in menu: [PreSelectedExercise],
        focusIntent: MusclePriorityIntent?,
        supportIntents: [MusclePriorityIntent]
    ) -> [Int] {
        let patternCounts = Dictionary(grouping: menu.indices, by: { menu[$0].movementPattern })
            .mapValues(\.count)

        func matchesDayIntent(_ exercise: PreSelectedExercise) -> Bool {
            if let focusIntent,
               exerciseMatchesTrainingIntent(
                   name: exercise.exerciseName,
                   target: exercise.muscleTarget,
                   intent: focusIntent
               ) {
                return true
            }
            return supportIntents.contains { intent in
                exerciseMatchesTrainingIntent(
                    name: exercise.exerciseName,
                    target: exercise.muscleTarget,
                    intent: intent
                )
            }
        }

        let redundantIndices = menu.indices.reversed().filter { index in
            patternCounts[menu[index].movementPattern, default: 0] > 1
                && !matchesDayIntent(menu[index])
                && menu[index].role != .anchor
        }
        let otherEligibleIndices = menu.indices.reversed().filter { index in
            !matchesDayIntent(menu[index])
                && menu[index].role != .anchor
                && !redundantIndices.contains(index)
        }
        return redundantIndices + otherEligibleIndices
    }

    // MARK: - Phase 2: Exercise History Filtering

    func applyHistoryFilters(
        _ catalog: [(name: String, target: String)],
        avoidedExercises: Set<String>,
        deprioritizedExercises: Set<String>,
        weekNumber: Int,
        priorMesocycleExercises: Set<String>,
        preferredReplacements: [String: String] = [:],
        blockRotation: BlockRotationInput? = nil
    ) -> [(name: String, target: String)] {
        // The replacement picker uses the full metadata catalog, while a day's seed
        // catalog is deliberately small (e.g. Push lacks Machine Lateral Raise).
        // Admit a preferred alternative only beside an already represented compatible
        // slot. These are candidates, not extra exercise appearances or set allocations.
        var preferenceCatalog = catalog
        for sourceKey in preferredReplacements.keys.sorted() {
            guard let targetName = preferredReplacements[sourceKey],
                  let source = exerciseMetadataCatalog.values.first(where: { ExerciseWeightEntry.canonicalLookupKey($0.canonicalName) == sourceKey }),
                  let target = exerciseMetadataCatalog.values.first(where: { $0.canonicalName == targetName }),
                  ExerciseReplacement.compatible(originalName: source.canonicalName, candidateName: target.canonicalName),
                  !preferenceCatalog.contains(where: { ExerciseWeightEntry.canonicalLookupKey($0.name) == ExerciseWeightEntry.canonicalLookupKey(target.canonicalName) }),
                  let slot = preferenceCatalog.firstIndex(where: {
                      ExerciseWeightEntry.canonicalLookupKey($0.name) == sourceKey
                          || ExerciseReplacement.compatible(originalName: source.canonicalName, candidateName: $0.name)
                  }) else { continue }
            preferenceCatalog.insert((target.canonicalName, target.primaryAreas.joined(separator: ", ")), at: slot)
        }
        // Rotation runs before equipment preference below, so a movement the lifter keeps
        // finding occupied still sinks even when it is this block's fresh pick.
        let filtered = blockRotatedCatalog(preferenceCatalog.filter { item in
            !avoidedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(item.name))
        }, rotation: blockRotation, avoidedExercises: avoidedExercises)

        guard filtered.count > 1 else { return filtered }

        let accessoryStartIndex = filtered.firstIndex { item in
            let role = proceduralExerciseRole(for: item.name, muscleTarget: item.target)
            return role == .accessory || role == .core
        } ?? filtered.count

        let anchors = Array(filtered.prefix(accessoryStartIndex))
        let accessories = Array(filtered.dropFirst(accessoryStartIndex))

        // Equipment availability applies to main lifts too. Keep the compound-first
        // boundary and stable ordering; this is preference, never an equipment ban.
        func preferAvailable(_ items: [(name: String, target: String)]) -> [(name: String, target: String)] {
            func deprioritized(_ item: (name: String, target: String)) -> Bool {
                deprioritizedExercises.contains(ExerciseWeightEntry.canonicalLookupKey(item.name))
            }
            var ranked = items.filter { !deprioritized($0) }
            // Only reorder a compatible pair. Never inject extra work, bypass
            // pain filtering, or let a preference override recurring equipment trouble.
            for sourceKey in preferredReplacements.keys.sorted() {
                guard let target = preferredReplacements[sourceKey],
                      let original = catalog.first(where: { ExerciseWeightEntry.canonicalLookupKey($0.name) == sourceKey })
                        ?? exerciseMetadataCatalog.values.first(where: { ExerciseWeightEntry.canonicalLookupKey($0.canonicalName) == sourceKey }).map({ (name: $0.canonicalName, target: $0.primaryAreas.first ?? "") }),
                      let source = ranked.firstIndex(where: { ExerciseReplacement.compatible(originalName: original.name, candidateName: $0.name) || ExerciseWeightEntry.canonicalLookupKey($0.name) == sourceKey }),
                      let destination = ranked.firstIndex(where: { ExerciseWeightEntry.canonicalLookupKey($0.name) == ExerciseWeightEntry.canonicalLookupKey(target) }),
                      destination > source,
                      ExerciseReplacement.compatible(originalName: original.name, candidateName: ranked[destination].name) else { continue }
                ranked.insert(ranked.remove(at: destination), at: source)
            }
            return ranked + items.filter { deprioritized($0) }
        }
        return preferAvailable(anchors) + preferAvailable(accessories)
    }

    /// Puts the reference lineup first: last block's day in week 1 of a block, this block's
    /// previous week in weeks 2-4. Everything else keeps catalogue order behind it, accessories
    /// before compounds. So the
    /// selection loop rebuilds the same main lifts and accessories as before (when budgets still
    /// allow them), and change happens only through `swapAccessoriesForNewBlock`.
    func blockRotatedCatalog(
        _ catalog: [(name: String, target: String)],
        rotation: BlockRotationInput?,
        avoidedExercises: Set<String> = []
    ) -> [(name: String, target: String)] {
        guard let rotation, !rotation.lastBlock.isEmpty else { return catalog }
        let isReference: ((name: String, target: String)) -> Bool = {
            rotation.lastBlock.contains(ExerciseWeightEntry.canonicalLookupKey($0.name))
        }
        // The lineup itself, in its own order, so an exercise a swap brought in from outside the
        // style catalogue is rebuilt next week instead of reverting (measured: week 2 reverted
        // every week-1 swap in run 40135233105). Pain-avoided exercises never come back this way.
        let lineup = rotation.lineup
            .filter { !avoidedExercises.contains($0.key) }
            .map { (name: $0.name, target: $0.target) }
        let isAccessory: ((name: String, target: String)) -> Bool = {
            let role = self.proceduralExerciseRole(for: $0.name, muscleTarget: $0.target)
            return role == .accessory || role == .core
        }
        // A slot the reference lineup leaves open goes to an accessory before a compound the
        // lifter has not been doing, so filling it never reads as a main lift changing.
        let others = catalog.filter { !isReference($0) }
        return lineup + others.filter(isAccessory) + others.filter { !isAccessory($0) }
    }

    /// Between-block variety for week 1 of a block (owner request, 2026-10-24).
    ///
    /// Policy from the council (evidence: Kassiano 2022 systematic review, some planned
    /// variation helps regional growth while frequent random change may hurt; IUSCA 2021
    /// consensus, keep complex lifts regular and rotate simpler ones; Baz-Valle 2019, variety
    /// raised motivation with similar growth). The counts are heuristics:
    ///   * only accessory and core exercises kept from last block are swapped; main lifts are
    ///     never touched;
    ///   * never the day's focus-muscle prime or secondary exercise, never a saved replacement;
    ///   * 1 swap per day (2 when at least 4 are eligible). The cap counts changes present when
    ///     the swap runs; slots refilled afterwards (a lineup exercise now pain-flagged, sunk for
    ///     equipment, or refused by a budget) can add more, which the replay test, having none of
    ///     those, does not exercise;
    ///   * the replacement trains a shared primary muscle, was not trained anywhere last block,
    ///     prefers something also absent from the block before, and must pass the same pattern,
    ///     focus and budget checks as normal selection. No valid replacement means no swap, so
    ///     a day is never shortened by rotation.
    /// Retires the stalest first (also in the block before), then the latest-picked.
    /// BlockRotationEvidenceTests pins the outcome over six blocks; the saved-replacement
    /// protection and the 2-of-4 branch are not covered by a test.
    func swapAccessoriesForNewBlock(
        _ selected: [(name: String, target: String)],
        used: Set<String>,
        catalog: [(name: String, target: String)],
        rotation: BlockRotationInput,
        avoidedExercises: Set<String>,
        deprioritizedExercises: Set<String>,
        focusPrimeCap: Int,
        style: String,
        injuryRiskFocus: String,
        existingMenus: [[PreSelectedExercise]],
        blueprint: ProgramBlueprint,
        trace: ((String) -> Void)? = nil
    ) -> (selected: [(name: String, target: String)], used: Set<String>) {
        func key(_ name: String) -> String { ExerciseWeightEntry.canonicalLookupKey(name) }
        func isAccessory(_ item: (name: String, target: String)) -> Bool {
            let role = proceduralExerciseRole(for: item.name, muscleTarget: item.target)
            return role == .accessory || role == .core
        }
        func isProtected(_ item: (name: String, target: String)) -> Bool {
            if rotation.protectedKeys.contains(key(item.name)) { return true }
            guard let focusArea = rotation.focusArea else { return false }
            let kind = focusStimulusKind(exerciseName: item.name, muscleTarget: item.target, focusArea: focusArea)
            return kind == .prime || kind == .secondary
        }
        func primaryAreas(_ item: (name: String, target: String)) -> Set<String> {
            Set(exerciseMetadata(forExerciseName: item.name, muscleTarget: item.target)
                .primaryAreas.map(normalizedPriorityText))
        }

        var result = selected
        var used = used
        // Last block's exercises that this catalogue does not hold arrive later, from the
        // coverage passes, and displace whatever selection put in those slots for now. Those
        // placeholder picks are not changes the lifter will see, so they do not use up the
        // day's change allowance. Measured: counting them blocked every swap on days whose
        // core or hinge work comes from coverage (block-rotation-trials.txt, run 40130688841).
        let catalogKeys = Set(catalog.map { key($0.name) })
        let arrivingLater = rotation.lastBlock.subtracting(catalogKeys).count
        let selectedNew = result.filter { !rotation.lastBlock.contains(key($0.name)) }.count
        let alreadyNew = max(0, selectedNew - arrivingLater)
        let eligible = result.enumerated()
            .filter { rotation.lastBlock.contains(key($0.element.name)) && isAccessory($0.element) && !isProtected($0.element) }
            .sorted { lhs, rhs in
                let lhsStale = rotation.blockBefore.contains(key(lhs.element.name))
                let rhsStale = rotation.blockBefore.contains(key(rhs.element.name))
                if lhsStale != rhsStale { return lhsStale }
                return lhs.offset > rhs.offset
            }
            .map(\.element)
        let wanted = eligible.count >= 4 ? 2 : min(1, eligible.count)
        var remaining = min(wanted, max(0, 2 - alreadyNew))
        trace?("selected=\(result.map(\.name)) eligible=\(eligible.map(\.name)) selectedNew=\(selectedNew) arrivingLater=\(arrivingLater) remaining=\(remaining)")

        for retiree in eligible where remaining > 0 {
            guard let index = result.firstIndex(where: { $0.name == retiree.name }) else { continue }
            var trial = result
            trial.remove(at: index)
            let areas = primaryAreas(retiree)
            // The day's own catalogue is small (11-14 entries per style), so also look at every
            // catalogued exercise for the retiree's primary muscle, kept to the day's style, out
            // of pain avoidance, and to low shoulder risk when the lifter reports a shoulder issue.
            let shoulderCaution = hasShoulderRisk(injuryRiskFocus: injuryRiskFocus)
            let wider = exerciseMetadata(forExerciseName: retiree.name, muscleTarget: retiree.target).primaryAreas
                .flatMap { metadataFocusExerciseCatalog(for: $0) }
                .filter { candidate in
                    let probe = WorkoutExerciseResponse(exerciseName: candidate.name, sets: 3, reps: "10-12",
                        tempo: "", restSeconds: 60, notes: "", muscleTarget: candidate.target)
                    return exerciseMatchesDayStyle(probe, style: style)
                        && !avoidedExercises.contains(key(candidate.name))
                        && (!shoulderCaution
                            || exerciseMetadata(forExerciseName: candidate.name, muscleTarget: candidate.target).shoulderRisk <= 1)
                }
            var seen = Set<String>()
            let pool = (catalog + wider).filter { seen.insert(key($0.name)).inserted }
            let candidates = pool.filter { candidate in
                let candidateKey = key(candidate.name)
                return isAccessory(candidate)
                    && !rotation.lastBlockAnyDay.contains(candidateKey)
                    && !deprioritizedExercises.contains(candidateKey)
                    && !used.contains(normalizeExerciseName(candidate.name))
                    && !result.contains(where: { key($0.name) == key(candidate.name) })
                    && !primaryAreas(candidate).isDisjoint(with: areas)
            }
            let ordered = candidates.filter { !rotation.blockBeforeAnyDay.contains(key($0.name)) }
                + candidates.filter { rotation.blockBeforeAnyDay.contains(key($0.name)) }
            let replacement = ordered.first(where: { candidate in
                let pattern = dayPatternCapAllows(candidateName: candidate.name, candidateTarget: candidate.target, in: trial)
                let focus = focusPrimeSelectionAllows(candidateName: candidate.name, candidateTarget: candidate.target,
                                                      focusArea: rotation.focusArea, selectedToday: trial, cap: focusPrimeCap)
                let budget = menuPlanningBudgetAllows(candidateName: candidate.name, candidateTarget: candidate.target,
                                                      existingMenus: existingMenus, selectedToday: trial, blueprint: blueprint)
                trace?("  \(retiree.name) -> \(candidate.name): pattern=\(pattern) focus=\(focus) budget=\(budget)")
                return pattern && focus && budget
            })
            if ordered.isEmpty { trace?("  \(retiree.name): no candidate shares a primary muscle and is unused") }
            guard let replacement else { continue }
            used.remove(normalizeExerciseName(retiree.name))
            used.insert(normalizeExerciseName(replacement.name))
            result[index] = replacement
            remaining -= 1
        }
        return (result, used)
    }

    /// The rotation input for one day of the blueprint, or nil when there is no earlier block
    /// for this day. Days are matched by training style and by which occurrence of that style
    /// they are in the week, the same way `proceduralPreviousExercisesByStyle` matches weeks.
    ///
    /// Swaps need an earlier block. In weeks 2-4 (`previousWeekDay` given) the reference is this
    /// block's previous week and nothing is swapped, which holds the lineup after week 1. That
    /// includes a first block: planned afresh, its week 2 traded a row for a pulldown after one
    /// session, and its deload brought in lifts nobody had done.
    func blockRotationInput(
        history: ExerciseHistoryContext?,
        blueprint: ProgramBlueprint,
        dayIndex: Int,
        focusArea: String?,
        previousWeekDay: [WorkoutExerciseResponse]? = nil
    ) -> BlockRotationInput? {
        guard blueprint.dayPlans.indices.contains(dayIndex) else { return nil }
        let lastBlockDays = history?.recentBlockDaysByStyle.first
        if let previousWeekDay {
            // Weeks 2-4 never swap; with no matching day last week there is nothing to hold.
            guard !previousWeekDay.isEmpty else { return nil }
            return BlockRotationInput(
                lineup: previousWeekDay.map { BlockExercise(name: $0.exerciseName, target: $0.muscleTarget) }
                    .filter { !reportedShoulderPainImplicates(exerciseName: $0.name, muscleTarget: $0.target,
                                                              injuryRiskFocus: blueprint.injuryRiskFocus) },
                blockBefore: [], lastBlockAnyDay: [], blockBeforeAnyDay: [],
                focusArea: focusArea, protectedKeys: [], allowsSwaps: false)
        }
        guard let history, let lastBlock = lastBlockDays else { return nil }
        let style = canonicalTrainingStyle(blueprint.dayPlans[dayIndex].style)
        let occurrence = blueprint.dayPlans[..<dayIndex]
            .filter { !$0.isRestDay && canonicalTrainingStyle($0.style) == style }
            .count
        func day(in block: [String: [[BlockExercise]]]) -> [BlockExercise] {
            let days = block[style] ?? []
            return days.indices.contains(occurrence) ? days[occurrence] : []
        }
        // The current injury note re-ranks the catalogue, but a rebuilt lineup would skip that
        // ranking, so a movement the newest report implicates is dropped from the lineup here
        // and has to earn its place in normal selection again.
        func clearOfReportedPain(_ exercise: BlockExercise) -> Bool {
            !reportedShoulderPainImplicates(exerciseName: exercise.name, muscleTarget: exercise.target,
                                            injuryRiskFocus: blueprint.injuryRiskFocus)
        }
        let replacements = usableReplacements(history)
        let lineup = day(in: lastBlock)
        var keys = Set(lineup.map(\.key))
        let last = lineup.map { lift -> BlockExercise in
            guard let choice = replacements[lift.key],
                  ExerciseReplacement.compatible(originalName: lift.name, candidateName: choice),
                  keys.insert(ExerciseWeightEntry.canonicalLookupKey(choice)).inserted else { return lift }
            return BlockExercise(name: choice, target: lift.target)
        }.filter(clearOfReportedPain)
        guard !last.isEmpty else { return nil }
        // A new priority muscle for this day: last block's lineup was built for something else,
        // so plan the day fresh rather than hand the new focus only the leftover slots.
        if let focusArea, !last.contains(where: {
            focusStimulusKind(exerciseName: $0.name, muscleTarget: $0.target, focusArea: focusArea) == .prime
        }) {
            return nil
        }
        let previousBlock = history.recentBlockDaysByStyle.dropFirst().first
        func everyDay(in block: [String: [[BlockExercise]]]?) -> Set<String> {
            (block ?? [:]).values.reduce(into: Set<String>()) { result, days in
                days.forEach { result.formUnion($0.map(\.key)) }
            }
        }
        return BlockRotationInput(
            lineup: last,
            blockBefore: Set((previousBlock.map { day(in: $0) } ?? []).map(\.key)),
            // The choices too, so an earlier day's swap does not take one as "new" before its own day.
            lastBlockAnyDay: everyDay(in: lastBlock).union(
                everyDay(in: lastBlock).compactMap { replacements[$0].map(ExerciseWeightEntry.canonicalLookupKey) }),
            blockBeforeAnyDay: everyDay(in: previousBlock),
            focusArea: focusArea,
            protectedKeys: Set(history.preferredReplacements.values.map(ExerciseWeightEntry.canonicalLookupKey)),
            allowsSwaps: true
        )
    }

}
