import Foundation

extension ClaudeService {
    func canonicalPriorityAreaName(_ focusArea: String) -> String {
        let trimmed = focusArea.trimmedOr(default: "")
        guard !trimmed.isEmpty else { return focusArea }
        return priorityProfile(for: trimmed).label
    }

    func canonicalExerciseName(_ exerciseName: String, muscleTarget: String) -> String {
        let trimmed = exerciseName.trimmedOr(default: "Exercise")
        let normalized = normalizeExerciseName(trimmed)

        if let alias = Self.exerciseNameAliasCache[normalized] {
            return alias
        }

        if let metadata = exerciseMetadataCatalog[normalized] {
            return metadata.canonicalName
        }

        if normalized.contains("face pull") {
            return normalized.contains("external rotation")
                ? "Face Pull with External Rotation"
                : "Cable Face Pull"
        }

        if normalized.contains("rope pushdown") {
            return "Rope Triceps Pressdown"
        }

        if normalized.contains("tricep pushdown") || normalized.contains("triceps pushdown") {
            return normalized.contains("rope")
                ? "Rope Triceps Pressdown"
                : "Cable Triceps Pressdown"
        }

        if normalized.contains("hammer curl") {
            return normalized.contains("cable")
                ? "Cable Hammer Curl"
                : "Dumbbell Hammer Curl"
        }

        if normalized == "barbell curls" || normalized == "barbell curl" {
            return "Barbell Curl"
        }

        if normalized == "barbell shrugs" || normalized == "barbell shrug" {
            return "Barbell Shrug"
        }

        if normalized == "band pull aparts" || normalized == "band pull apart" {
            return "Band Pull-Apart"
        }

        if normalized == "lying leg curls" || normalized == "lying leg curl" {
            return "Lying Leg Curl"
        }

        return trimmed
    }

    func stimulusAreaAliases(for focusArea: String) -> [String] {
        let normalized = normalizedPriorityText(focusArea)

        if normalized.contains("lateral delt") || normalized.contains("side delt") {
            return ["Lateral Deltoids"]
        }
        if normalized.contains("rear delt") || normalized.contains("posterior delt") {
            return ["Rear Deltoids", "Posterior Deltoids"]
        }
        if normalized.contains("front delt") || normalized.contains("anterior delt") {
            return ["Anterior Deltoids", "Front Deltoids"]
        }
        if normalized.contains("bicep") {
            // Brachialis belongs here. Hammer curls carry `primaryAreas: ["Brachialis"]`, and
            // "Brachialis" matched no major muscle group's alias set — only the broad "arms" area
            // listed it. A hammer curl therefore counted as zero direct work everywhere that
            // matters: it drew no maintenance funding in `allocateWeeklySetPrescription`, debited
            // no weekly ceiling, and did not satisfy BASE-001, so a week could program four sets
            // of hammer curls and still be told the Biceps group received no direct sets at all.
            // It is elbow-flexor work under load and is accounted as such.
            return ["Biceps", "Brachialis"]
        }
        if normalized.contains("tricep") {
            return ["Triceps"]
        }
        if normalized.contains("brachialis") {
            return ["Brachialis"]
        }
        if normalized.contains("forearm") {
            return ["Forearms"]
        }
        if normalized.contains("upper chest") || normalized.contains("clavicular") {
            return ["Upper Chest"]
        }
        if normalized == "chest" || normalized.contains("pec") {
            return ["Chest", "Upper Chest"]
        }
        if normalized == "lat" || normalized == "lats" || normalized.contains("lat width") {
            return ["Lats"]
        }
        if normalized.contains("upper back") {
            return ["Upper Back"]
        }
        if normalized.contains("mid back") {
            return ["Mid Back"]
        }
        if normalized.contains("shoulder") || normalized.contains("delt") {
            return ["Shoulders", "Deltoids", "Lateral Deltoids", "Rear Deltoids", "Anterior Deltoids"]
        }
        if containsPriorityPhrase(in: normalized, keywords: ["back", "lat", "lats", "latissimus dorsi", "latissimus"]) {
            return ["Back", "Lats", "Upper Back", "Mid Back"]
        }
        if normalized.contains("arm") {
            return ["Arms", "Biceps", "Triceps", "Brachialis", "Forearms"]
        }
        if normalized.contains("oblique") {
            return ["Obliques"]
        }
        if normalized.contains("serratus") {
            return ["Serratus"]
        }
        if normalized.contains("lower abs") {
            return ["Lower Abs"]
        }
        if normalized.contains("anterior core") {
            return ["Anterior Core"]
        }
        if normalized == "abs" || normalized.contains("rectus") {
            return ["Abs", "Lower Abs"]
        }
        if normalized.contains("core") || normalized.contains("abs") || normalized.contains("oblique") || normalized.contains("serratus") {
            return ["Core/Abs", "Abs", "Lower Abs", "Anterior Core", "Obliques", "Serratus"]
        }
        if normalized.contains("glute") {
            return ["Glutes", "Quads/Glutes", "Posterior Chain"]
        }
        if normalized.contains("quad") {
            return ["Quads", "Quads/Glutes"]
        }
        if normalized.contains("hamstring") {
            return ["Hamstrings", "Posterior Chain"]
        }
        if normalized.contains("calf") {
            return ["Calves"]
        }

        return [focusArea]
    }

    func validateDayPlans(
        days: [WorkoutDayResponse],
        blueprint: ProgramBlueprint,
        dayStart: Int
    ) -> [String] {
        var issues: [String] = []
        let stimulusReport = buildWeekStimulusReport(from: days)

        for plan in blueprint.dayPlans {
            let actualDayNumber = blueprintDayNumber(plan.dayIndex, dayStart: dayStart)
            guard let actualDay = days.first(where: { $0.dayNumber == actualDayNumber }) else {
                issues.append("Blueprint day \(plan.dayIndex) is missing from the generated output.")
                continue
            }

            if plan.isRestDay {
                if !actualDay.isRestDay {
                    issues.append(
                        "Blueprint day \(plan.dayIndex) was planned as a rest/recovery day, but the generated output turned it into a training session."
                    )
                }
                continue
            }

            if actualDay.isRestDay {
                issues.append(
                    "Blueprint day \(plan.dayIndex) expected a \(plan.style) training session, but the generated output made it a rest day."
                )
                continue
            }

            let actualStyle = inferredDayStyle(dayName: actualDay.dayName, muscleGroups: actualDay.muscleGroups)
            if let actualStyle,
               shouldFlagStyleMismatch(
                   expectedStyle: plan.style,
                   actualStyle: actualStyle,
                   day: actualDay
               ) {
                issues.append(
                    "Blueprint day \(plan.dayIndex) expected a \(plan.style) session, but the generated day reads as \(actualStyle)."
                )
            } else if actualStyle == nil,
                      !dayClearlySupportsExpectedStyle(plan.style, day: actualDay) {
                issues.append(
                    "Blueprint day \(plan.dayIndex) expected a \(plan.style) session, but the generated day does not clearly support that style."
                )
            }

            if let focusArea = plan.focusArea,
               !normalizedPriorityText("\(actualDay.dayName) \(actualDay.muscleGroups) \(actualDay.notes)").contains(normalizedPriorityText(focusArea)),
               !actualDay.exercises.contains(where: { exercise in
                   let text = normalizedPriorityText("\(exercise.exerciseName) \(exercise.muscleTarget)")
                   return containsAny(text, keywords: priorityCoverageKeywords(for: focusArea))
               }) {
                issues.append(
                    "Blueprint day \(plan.dayIndex) was supposed to emphasize \(focusArea), but the generated session does not clearly reflect that."
                )
            }

            if let focusArea = plan.focusArea {
                let focusSummary = focusStimulusSummary(for: actualDay, focusArea: focusArea)
                let focusDayDirectSets = focusSummary.qualityDirectSets
                let minimumUsefulDirectSets = Double(max(3, plan.targetPrioritySlots * 2))

                if focusSummary.matchedExercises < plan.targetPrioritySlots
                    && focusDayDirectSets + 0.01 < minimumUsefulDirectSets {
                    // EvidenceProfile.md SLOT-001 [confidence: moderate]
                    issues.append(
                        "Blueprint day \(plan.dayIndex) was planned for \(plan.targetPrioritySlots) \(focusArea) priority slots, but only \(focusSummary.matchedExercises) exercises clearly support that focus and the session only delivered \(formatStimulusValue(focusDayDirectSets)) quality direct sets to that area."
                    )
                }

                if focusSummary.primeExercises == 0 {
                    issues.append(
                        "Blueprint day \(plan.dayIndex) targets \(focusArea), but never includes a prime hypertrophy movement for that focus."
                    )
                }

                if focusSummary.firstMatchedKind == .support,
                   focusSummary.firstPrimeIndex != nil {
                    issues.append(
                        "Blueprint day \(plan.dayIndex) opens its \(focusArea) focus with support/corrective work before the main hypertrophy movement. Put the prime growth slot first."
                    )
                }

                if focusSummary.supportExercises >= 2 && focusSummary.primeExercises <= 1 {
                    issues.append(
                        "Blueprint day \(plan.dayIndex) spends too many \(focusArea) slots on support/corrective work instead of prime hypertrophy work."
                    )
                }

                issues.append(contentsOf: validateRedundantFocusPrimePatterns(
                    on: actualDay,
                    focusArea: focusArea,
                    targetPrioritySlots: plan.targetPrioritySlots
                ))
            }

            issues.append(contentsOf: validateSessionFocusDiscipline(
                on: actualDay,
                expectedStyle: plan.style,
                focusArea: plan.focusArea,
                supportAreas: plan.supportAreas
            ))
            // Lifted out of `validateSessionFocusDiscipline` so it can be told what the lifter
            // actually reported. It used to fire on a hardcoded name list with no reference to the
            // report at all, which is how a Dip drew a shoulder finding for someone whose report
            // names only overhead pressing.
            issues.append(contentsOf: validateArmsDayShoulderStress(
                on: actualDay,
                expectedStyle: canonicalTrainingStyle(plan.style),
                focusArea: plan.focusArea,
                injuryRiskFocus: blueprint.injuryRiskFocus
            ))
            issues.append(contentsOf: validateSessionNoteAlignment(on: actualDay))
            issues.append(contentsOf: validateInjuryRiskAlignment(
                on: actualDay,
                injuryRiskFocus: blueprint.injuryRiskFocus
            ))
            issues.append(contentsOf: validateJointStressBudget(
                on: actualDay,
                injuryRiskFocus: blueprint.injuryRiskFocus
            ))
            issues.append(contentsOf: validateNoteContradictions(
                on: actualDay,
                blueprint: blueprint,
                dayStart: dayStart
            ))
            issues.append(contentsOf: validateRedundantPriorityVolume(
                on: actualDay,
                dayPlan: plan,
                blueprint: blueprint,
                stimulusReport: stimulusReport,
                dayStart: dayStart
            ))
        }

        return issues
    }

    /// How long a session is likely to take. An ESTIMATE, and deliberately nothing more.
    ///
    /// It used to be a budget: `validateSessionTimeBudget` turned it into a correction-worthy
    /// finding, and four separate gates used it to refuse sets, refuse movements, trim sets and
    /// even delete a movement outright to make a day fit. All of that is gone. The owner's report
    /// is that a session he does not finish is his own scheduling — arriving late, phone — and not
    /// a program that is too long, so a clock that cuts his training is the app punishing him for
    /// something the program did not cause. Day fatigue is the budget now; it is the one that
    /// describes his body.
    ///
    /// Be exact about its status: nothing gates on it and the Generator Lab does not print it.
    /// Its one production caller is the day screen's "About N min" line (display only, see
    /// below); the tests in `InjuryTimeAndSessionBudgetTests` pin its arithmetic. It is kept rather than deleted
    /// because the model it encodes — including the changeover charge, which took an incident to
    /// get right — is the thing anyone would have to rebuild to show the owner a length, and
    /// rebuilding it from scratch is how the optimistic version came back last time.
    ///
    /// Do not wire this back into a gate. If a future change genuinely needs a length limit, it
    /// needs the owner's agreement first, and it must be measured against what a day OWES —
    /// every movement at `minimumSetFloor` — not against the one-set fiction the old gates used.
    ///
    /// The day screen now DISPLAYS it (never gates on it) as the "About N min" line, with
    /// `countingRepTempo: true`. Display only: the default stays false so every pinned test and
    /// journey comparison above reads exactly the numbers it always did.
    func estimatedSessionMinutes(for day: WorkoutDayResponse, countingRepTempo: Bool = false) -> Int {
        guard !day.isRestDay else { return 0 }

        let warmupMinutes = 8.0
        let exerciseMinutes = day.exercises.reduce(0.0) { partialResult, exercise in
            partialResult + estimatedExerciseMinutes(for: exercise, countingRepTempo: countingRepTempo)
        }

        // Time spent BETWEEN exercises, which this estimate did not model at all.
        //
        // `estimatedExerciseMinutes` counts working time, rest between sets of the SAME movement,
        // and a per-exercise ramp allowance. Nothing counted walking to a different station,
        // unloading a bar, or waiting for an occupied machine — so a six-movement session across
        // six pieces of equipment was costed as though the lifter teleported between them.
        //
        // That blind spot WAS load-bearing, when this function both built the day and graded it.
        // It no longer does either: the gates and trim loops that consumed it are gone and so is
        // the finding that graded it, so the changeover charge now only makes the estimate more
        // honest. Kept, not reverted — an estimate worth showing has to be one worth believing,
        // and 1.5 minutes per changeover is a commercial-gym floor rather than an allowance for a
        // busy evening.
        //
        // The history is worth keeping because it is the argument against re-wiring this: an
        // optimistic clock packed the owner's Upper day and then certified the packed day as
        // comfortably inside budget — ~55 estimated minutes against a 70-minute target, with
        // three of its six movements on his own "ran out of time" list. A number that both
        // decides and marks its own work has no second opinion anywhere in the pipeline.
        let transitionMinutes = Double(max(0, day.exercises.count - 1)) * 1.5

        return Int(ceil(warmupMinutes + exerciseMinutes + transitionMinutes))
    }

    func estimatedExerciseMinutes(for exercise: WorkoutExerciseResponse, countingRepTempo: Bool = false) -> Double {
        let metadata = exerciseMetadata(for: exercise)
        let role = proceduralExerciseRole(for: exercise.exerciseName, muscleTarget: exercise.muscleTarget)

        var activeSecondsPerSet: Double
        switch role {
        case .anchor:
            activeSecondsPerSet = 45
        case .secondary:
            activeSecondsPerSet = 40
        case .accessory:
            activeSecondsPerSet = 35
        case .core:
            activeSecondsPerSet = 30
        }

        // The flat per-role figure assumes a quick set. 4x12-20 lateral raises at tempo 2-0-1-1
        // take about 64 seconds each, not 35, so the shown estimate takes whichever is longer.
        if countingRepTempo,
           let repTempoSeconds = Self.repTempoSecondsPerSet(reps: exercise.reps, tempo: exercise.tempo) {
            activeSecondsPerSet = max(activeSecondsPerSet, repTempoSeconds)
        }

        let rampAndSetupMinutes: Double
        switch role {
        case .anchor:
            rampAndSetupMinutes = metadata.fatigueCost >= 3 ? 6.0 : 5.0
        case .secondary:
            rampAndSetupMinutes = 4.0
        case .accessory:
            rampAndSetupMinutes = 2.0
        case .core:
            rampAndSetupMinutes = 1.5
        }

        let activeMinutes = (Double(exercise.sets) * activeSecondsPerSet) / 60.0
        let restMinutes = (Double(max(0, exercise.sets - 1)) * Double(exercise.restSeconds)) / 60.0
        return activeMinutes + restMinutes + rampAndSetupMinutes
    }

    /// The "About N min" line on the day screen, rounded UP to 5 minutes so a guess never reads
    /// as precise. Plans the whole day (every active exercise, warm-up, rests, changeovers) and
    /// is not yet calibrated to the lifter's own logged session lengths. nil on a rest day.
    func displayedSessionMinutes(for day: WorkoutDay) -> Int? {
        let exercises = day.activeExercises
        guard !day.isRestDay, !exercises.isEmpty else { return nil }
        let plan = WorkoutDayResponse(
            dayNumber: day.dayNumber,
            dayName: day.dayName,
            muscleGroups: day.muscleGroups,
            isRestDay: false,
            notes: "",
            exercises: exercises.map {
                WorkoutExerciseResponse(
                    exerciseName: $0.exerciseName,
                    sets: $0.sets,
                    reps: $0.reps,
                    tempo: $0.tempo,
                    restSeconds: $0.restSeconds,
                    notes: "",
                    muscleTarget: $0.muscleTarget,
                    targetRIR: $0.targetRIR
                )
            }
        )
        let minutes = estimatedSessionMinutes(for: plan, countingRepTempo: true)
        return Int((Double(minutes) / 5).rounded(.up)) * 5
    }

    /// Seconds under the bar for one set: mid-range reps times the tempo's seconds per rep.
    /// "3-1-1-0" is 5 seconds a rep; an explosive "X" phase counts as 1. nil when either field
    /// is not a plain rep range or a 3-4 part tempo (timed holds, AMRAP), so the caller keeps
    /// its role default instead of guessing.
    static func repTempoSecondsPerSet(reps: String, tempo: String) -> Double? {
        guard let range = RepRange.parse(reps) else { return nil }
        let phases = tempo
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "-")
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        guard (3...4).contains(phases.count) else { return nil }
        var secondsPerRep = 0.0
        for phase in phases {
            if phase == "X" {
                secondsPerRep += 1
            } else if let seconds = Int(phase), (0...10).contains(seconds) {
                secondsPerRep += Double(seconds)
            } else {
                return nil
            }
        }
        guard secondsPerRep > 0 else { return nil }
        return (Double(range.low) + Double(range.high)) / 2 * secondsPerRep
    }

    func shouldFlagStyleMismatch(
        expectedStyle: String,
        actualStyle: String,
        day: WorkoutDayResponse
    ) -> Bool {
        let expectedCanonical = canonicalTrainingStyle(expectedStyle)
        let actualCanonical = canonicalTrainingStyle(actualStyle)

        guard expectedCanonical.lowercased() != actualCanonical.lowercased() else {
            return false
        }

        return !dayClearlySupportsExpectedStyle(expectedCanonical, day: day)
    }

    func dayClearlySupportsExpectedStyle(_ expectedStyle: String, day: WorkoutDayResponse) -> Bool {
        let expectedCanonical = canonicalTrainingStyle(expectedStyle)
        // CoreAdjunctStyleTests pins core-neutral Upper/Pull/Arms labeling. This
        // filtered view does not remove slots, sets or fatigue from the actual day.
        // Keep the existing Push/Lower interpretation outside this correction.
        let themeExercises = day.exercises.filter { exercise in
            guard ["Upper", "Pull", "Arms"].contains(expectedCanonical) else { return true }
            let key = normalizeExerciseName(exercise.exerciseName)
            let catalogKey = Self.exerciseNameAliasCache[key].map(normalizeExerciseName) ?? key
            guard let metadata = exerciseMetadataCatalog[catalogKey] else { return true }
            // Never exempt an unknown movement using its self-reported target or
            // inferred metadata. Existing catalog aliases are read, never changed.
            return !isDirectCoreHypertrophyMovement(exerciseName: metadata.canonicalName,
                muscleTarget: metadata.primaryAreas.joined(separator: ", "), reps: exercise.reps)
        }
        let totalExercises = themeExercises.count
        guard totalExercises > 0 else { return false }

        let expectedMatches = themeExercises.filter { exerciseMatchesDayStyle($0, style: expectedCanonical) }.count
        let pushMatches = themeExercises.filter { exerciseMatchesDayStyle($0, style: "Push") }.count
        let pullMatches = themeExercises.filter { exerciseMatchesDayStyle($0, style: "Pull") }.count
        let lowerMatches = themeExercises.filter { exerciseMatchesDayStyle($0, style: "Lower") }.count

        switch expectedCanonical {
        case "Push":
            let requiredMatches = max(3, totalExercises - 2)
            return expectedMatches >= requiredMatches && pullMatches <= 1
        case "Pull":
            let requiredMatches = max(3, totalExercises - 2)
            return expectedMatches >= requiredMatches && pushMatches <= 1
        case "Upper":
            return pushMatches >= 2 && pullMatches >= 2 && lowerMatches == 0
        case "Arms":
            return expectedMatches >= max(3, totalExercises - 1) && lowerMatches == 0
        case "Lower":
            return expectedMatches >= max(3, totalExercises - 2)
        default:
            return false
        }
    }

    func directSets(on day: WorkoutDayResponse, forFocusArea focusArea: String) -> Double {
        return day.exercises.reduce(0) { partialResult, exercise in
            let kind = focusStimulusKind(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                focusArea: focusArea
            )
            return partialResult + (Double(exercise.sets) * focusDirectSetCredit(for: kind))
        }
    }

    func primeDirectSets(on day: WorkoutDayResponse, forFocusArea focusArea: String) -> Double {
        return day.exercises.reduce(0) { partialResult, exercise in
            let kind = focusStimulusKind(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                focusArea: focusArea
            )
            guard kind == .prime else { return partialResult }
            return partialResult + Double(exercise.sets)
        }
    }

    func validatePrescriptionUniformity(on day: WorkoutDayResponse) -> [String] {
        guard day.exercises.count >= 4 else { return [] }

        let roles = day.exercises.map {
            proceduralExerciseRole(for: $0.exerciseName, muscleTarget: $0.muscleTarget)
        }
        let roleSet = Set(roles.map(\.rawValue))
        let hasCompoundRole = roles.contains(.anchor) || roles.contains(.secondary)
        let hasAccessoryRole = roles.contains(.accessory)

        guard roleSet.count >= 2, hasCompoundRole, hasAccessoryRole else {
            return []
        }

        var issues: [String] = []
        let uniqueRests = Set(day.exercises.map(\.restSeconds))
        if uniqueRests.count == 1 {
            issues.append(
                "Day \(day.dayNumber) uses one identical rest prescription across compounds and accessories. Rest should reflect exercise role instead of being templated."
            )
        }

        let tempoApplicableExercises = day.exercises.filter {
            requiresExplicitTempo(
                exerciseName: $0.exerciseName,
                muscleTarget: $0.muscleTarget,
                reps: $0.reps
            )
        }
        let normalizedTempos = Set(tempoApplicableExercises.map { normalizedTempo($0.tempo) ?? $0.tempo })
        if tempoApplicableExercises.count >= 2 && normalizedTempos.count == 1 {
            issues.append(
                "Day \(day.dayNumber) uses one identical tempo prescription across mixed exercise roles. Tempo should be role-aware, not copy-pasted."
            )
        }

        return issues
    }

    func validateSessionFocusDiscipline(
        on day: WorkoutDayResponse,
        expectedStyle: String,
        focusArea: String?,
        supportAreas: [String]
    ) -> [String] {
        let expectedCanonical = canonicalTrainingStyle(expectedStyle)
        let driftExercises = day.exercises.filter { exercise in
            let normalizedName = normalizeExerciseName(exercise.exerciseName)
            if isSupportOrCorrectivePattern(normalizedName) {
                return false
            }

            let supportsStyle = exerciseMatchesDayStyle(exercise, style: expectedCanonical)
            let supportsFocus = focusArea.map {
                focusStimulusKind(
                    exerciseName: exercise.exerciseName,
                    muscleTarget: exercise.muscleTarget,
                    focusArea: $0
                ) != .none
            } ?? false
            let supportsCompanion = supportAreas.contains { area in
                focusStimulusKind(
                    exerciseName: exercise.exerciseName,
                    muscleTarget: exercise.muscleTarget,
                    focusArea: area
                ) != .none
            }

            return !supportsStyle && !supportsFocus && !supportsCompanion
        }

        var issues: [String] = []
        if !driftExercises.isEmpty, day.exercises.count >= 6 {
            let driftNames = driftExercises.prefix(2).map(\.exerciseName).joined(separator: ", ")
            issues.append(
                "Day \(day.dayNumber) includes low-value filler that does not clearly support the \(expectedCanonical) theme or the planned priorities (\(driftNames)). Trim the noise and keep the session more disciplined."
            )
        }

        if expectedCanonical == "Lower" && day.exercises.count >= 7 {
            issues.append(
                "Day \(day.dayNumber) is too crowded for a fatigue-managed Lower session. In a shift-work recomposition block, prefer fewer high-value lower-body movements over extra filler."
            )
        }

        issues.append(contentsOf: validateLowerSessionBalance(
            on: day,
            expectedStyle: expectedCanonical,
            focusArea: focusArea
        ))

        return issues
    }

    func validateRedundantPriorityVolume(
        on day: WorkoutDayResponse,
        dayPlan: BlueprintDayPlan,
        blueprint: ProgramBlueprint,
        stimulusReport: WeekStimulusReport,
        dayStart: Int
    ) -> [String] {
        guard !day.isRestDay else { return [] }
        var issues: [String] = []

        for allocation in blueprint.priorityAllocations {
            let coverage = priorityCoverage(for: allocation, stimulusReport: stimulusReport)
            // Match the normal funding gate: a whole set meeting a fractional target from
            // above is not surplus. Allocated-day exclusions and all other validators retain
            // their existing rules; the floor-repair allowance is not used here.
            guard coverage.directSets > normalWeeklyPrioritySetCeiling(for: allocation) else { continue }

            let allocatedDays = allocatedDayNumbers(for: allocation, blueprint: blueprint, dayStart: dayStart)
            guard !allocatedDays.contains(day.dayNumber) else { continue }

            let redundantExercises = day.exercises.filter {
                directSetCredit(for: $0, area: allocation.area) > 0
            }
            guard !redundantExercises.isEmpty else { continue }

            let names = redundantExercises.prefix(2).map(\.exerciseName).joined(separator: ", ")
            issues.append(
                "Day \(day.dayNumber): \(allocation.area) already reached its weekly target (\(formatStimulusValue(coverage.directSets))/\(formatStimulusValue(allocation.directSetTarget))), but this non-focus day still adds volume via \(names). Remove or replace with work that serves an unmet target."
            )
        }

        return issues
    }

    func validateRedundantFocusPrimePatterns(
        on day: WorkoutDayResponse,
        focusArea: String,
        targetPrioritySlots: Int
    ) -> [String] {
        guard !day.isRestDay else { return [] }

        let primeExercises = day.exercises.filter { exercise in
            focusStimulusKind(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                focusArea: focusArea
            ) == .prime
        }

        guard primeExercises.count >= 3 else { return [] }

        let patternGroups = Dictionary(grouping: primeExercises) { exercise in
            exerciseMetadata(for: exercise).movementPattern
        }

        // Sorted keys, not raw Dictionary iteration. This loop RETURNS on its first hit, so
        // when a day qualifies under two patterns at once the unordered version decided which
        // of the two findings the athlete was shown — and suppressed the other — by hash
        // order, differently between app launches. The finding reaches both the user-facing
        // notice and the correction prompt, which is the same reason the daily-fatigue and
        // substitute-quality loops in `validateContinuity` already sort their keys.
        for pattern in patternGroups.keys.sorted() {
            guard let exercises = patternGroups[pattern], exercises.count >= 3 else { continue }
            let normalizedPattern = normalizedPriorityText(pattern)
            let shouldFlagPattern = containsAny(
                normalizedPattern,
                keywords: ["lateral raise", "rear delt", "curl", "extension", "fly"]
            )

            guard shouldFlagPattern else { continue }

            let names = exercises.prefix(3).map(\.exerciseName).joined(separator: ", ")
            return [
                "Day \(day.dayNumber) stacks too many \(focusArea) prime variations with the same \(pattern) pattern (\(names)). Keep the best 1-2 repeatable choices and replace the extra slot with an unmet target or recovery-friendly support."
            ]
        }

        let usefulPrimeLimit = max(3, targetPrioritySlots + 1)
        if primeExercises.count > usefulPrimeLimit {
            let names = primeExercises.prefix(4).map(\.exerciseName).joined(separator: ", ")
            return [
                "Day \(day.dayNumber) uses \(primeExercises.count) prime \(focusArea) exercises for \(targetPrioritySlots) planned priority slots (\(names)). Trim redundant focus work so the session is easier to execute and progress."
            ]
        }

        return []
    }

    /// Shoulder-intensive pressing on a delt-biased Arms day, for movements the lifter has
    /// actually reported.
    ///
    /// This rule used to read a hardcoded name list — "close grip bench", "dip", "shoulder
    /// press", "overhead press", "arnold press" — and nothing else. It never looked at the
    /// analysis, so it fired identically whether or not the lifter had a shoulder problem, and
    /// whether or not the movement it named was one he had ever complained about. On the
    /// 2026-09-08 week it flagged a Dip for a lifter whose report names only neutral-grip overhead
    /// pressing, and who says dips do not bother him at all. A warning that invents its own
    /// premise teaches him to skim the list, which costs more than the rule catches.
    ///
    /// The name list stays as the definition of "shoulder-intensive", but a movement is only
    /// flagged when `reportedShoulderPainImplicates` agrees the lifter's own words reach it.
    func validateArmsDayShoulderStress(
        on day: WorkoutDayResponse,
        expectedStyle: String,
        focusArea: String?,
        injuryRiskFocus: String
    ) -> [String] {
        guard expectedStyle == "Arms" else { return [] }

        let normalizedFocus = normalizedPriorityText(focusArea ?? "")
        let isDeltBiasedArmDay = normalizedFocus.contains("lateral delt")
            || normalizedFocus.contains("side delt")
            || normalizedFocus.contains("shoulder")
        guard isDeltBiasedArmDay else { return [] }

        // The family is ASSERTED per keyword, not inferred, for the same reason its sibling
        // `validateInjuryRiskAlignment` asserts one: `exerciseMetadata` resolves a family from a
        // name the model invented, and it resolves the wrong one exactly where it matters. An
        // "Arnold Press" carrying `muscleTarget: "Triceps"` is not in the catalogue under that
        // name, so it is inferred — and the triceps branch claims it first, yielding
        // "Close-Grip Press". A report naming overhead pressing would then miss it and the finding
        // would vanish. This list spans two families rather than one, so each keyword names its
        // own rather than the whole rule sharing a single override.
        let shoulderIntensiveKeywords: [(keyword: String, family: String)] = [
            ("close grip bench", "close-grip press"),
            ("close-grip bench", "close-grip press"),
            ("dip", "dip"),
            ("shoulder press", "vertical press"),
            ("overhead press", "vertical press"),
            ("arnold press", "vertical press")
        ]
        let shoulderIntensivePresses = day.exercises.filter { exercise in
            let normalizedName = normalizeExerciseName(exercise.exerciseName)
            guard let matched = shoulderIntensiveKeywords.first(where: {
                containsAny(normalizedName, keywords: [$0.keyword])
            }) else { return false }
            return reportedShoulderPainImplicates(
                exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget,
                injuryRiskFocus: injuryRiskFocus,
                treatAsMovementPattern: matched.family
            )
        }

        guard !shoulderIntensivePresses.isEmpty else { return [] }

        let names = shoulderIntensivePresses.prefix(2).map(\.exerciseName).joined(separator: ", ")
        return [
            "Day \(day.dayNumber) uses shoulder-intensive pressing on an Arms/Lateral focus day (\(names)). Prefer cable or machine arm work so the lateral-delt exposure does not add avoidable anterior-shoulder stress."
        ]
    }

    /// The movement patterns that count as a knee-dominant quad anchor on a broad lower-body
    /// day. Shared with the menu-level repair (`enforceLowerSessionKneeAnchor`) so the pass
    /// that fixes the session and the check that judges it can never disagree about what an
    /// anchor is — the menu is locked by the time this validator runs, so a drift between the
    /// two would be an unfixable finding rather than a repairable one.
    var kneeDominantAnchorPatterns: Set<String> {
        ["Squat", "Press", "Extension"]
    }

    func validateLowerSessionBalance(
        on day: WorkoutDayResponse,
        expectedStyle: String,
        focusArea: String?
    ) -> [String] {
        guard expectedStyle == "Lower" || expectedStyle == "Legs" else { return [] }

        let normalizedFocus = normalizedPriorityText(focusArea ?? "")
        let explicitPosteriorBias = containsAny(
            normalizedFocus,
            keywords: ["glute", "hamstring", "posterior chain"]
        )
        let explicitQuadBias = containsAny(normalizedFocus, keywords: ["quad"])
        let metadataByExercise = day.exercises.map { exerciseMetadata(for: $0) }

        let kneeDominantAnchorCount = metadataByExercise.filter { metadata in
            kneeDominantAnchorPatterns.contains(metadata.movementPattern)
        }.count
        let unilateralLowerCount = metadataByExercise.filter { metadata in
            ["Split Squat", "Lunge"].contains(metadata.movementPattern)
        }.count
        let hipDominantCount = metadataByExercise.filter { metadata in
            ["Hinge", "Hip Thrust", "Glute"].contains(metadata.movementPattern)
        }.count
        let gluteSkewCount = metadataByExercise.filter { metadata in
            let primary = Set(metadata.primaryAreas.map(normalizedPriorityText))
            let secondary = Set(metadata.secondaryAreas.map(normalizedPriorityText))
            return primary.contains(normalizedPriorityText("Glutes"))
                || primary.contains(normalizedPriorityText("Posterior Chain"))
                || primary.contains(normalizedPriorityText("Quads/Glutes"))
                || secondary.contains(normalizedPriorityText("Glutes"))
                || ["Hinge", "Hip Thrust", "Glute", "Split Squat", "Lunge"].contains(metadata.movementPattern)
        }.count

        var issues: [String] = []

        if !explicitPosteriorBias && gluteSkewCount >= 4 && kneeDominantAnchorCount == 0 && day.exercises.count >= 6 {
            issues.append(
                "Day \(day.dayNumber) reads as a broad lower-body session, but it leans too heavily on glute/posterior-chain patterns without a clear knee-dominant quad anchor. Add or swap in a clearer squat/press/extension slot."
            )
        }

        if !explicitPosteriorBias && hipDominantCount >= 2 && unilateralLowerCount >= 2 {
            issues.append(
                "Day \(day.dayNumber) stacks too many glute- and hip-dominant lower-body patterns in one session. Trim one redundant posterior-chain accessory and reallocate that slot to a clearer quad or direct-core stimulus."
            )
        }

        if explicitQuadBias && kneeDominantAnchorCount == 0 {
            issues.append(
                "Day \(day.dayNumber) is supposed to emphasize quads, but it never includes a clear knee-dominant quad anchor."
            )
        }

        return issues
    }

    func validateSessionNoteAlignment(on day: WorkoutDayResponse) -> [String] {
        let note = normalizedPriorityText(day.notes)
        guard !note.isEmpty else { return [] }

        let hasPress = day.exercises.contains { exercise in
            let name = normalizedPriorityText(exercise.exerciseName)
            return containsAny(name, keywords: ["press", "bench", "dip"])
                && !containsAny(name, keywords: ["leg press", "pressdown", "pallof"])
        }
        let hasPull = day.exercises.contains { exercise in
            let name = normalizedPriorityText(exercise.exerciseName)
            return containsAny(name, keywords: ["row", "pulldown", "pull-up", "pull up", "chin-up", "chin up"])
        }
        let hasHinge = day.exercises.contains { exercise in
            let name = normalizedPriorityText(exercise.exerciseName)
            return containsAny(name, keywords: ["deadlift", "romanian deadlift", "rdl", "hinge", "good morning"])
        }

        var issues: [String] = []
        if containsAny(note, keywords: ["before pressing", "first pressing movement", "for pressing"]) && !hasPress {
            issues.append(
                "Day \(day.dayNumber) session notes talk about pressing, but the session does not contain a meaningful press. Align the coaching note with the actual day structure."
            )
        }
        if containsAny(note, keywords: ["before pulling", "first pulling movement", "for pulling"]) && !hasPull {
            issues.append(
                "Day \(day.dayNumber) session notes talk about pulling, but the session does not contain a meaningful pull. Align the coaching note with the actual day structure."
            )
        }
        if containsAny(note, keywords: ["before hinging", "before deadlifting", "for your hinge"]) && !hasHinge {
            issues.append(
                "Day \(day.dayNumber) session notes talk about hinge work, but the session does not contain a meaningful hinge pattern. Align the coaching note with the actual day structure."
            )
        }

        return issues
    }

    func validateInjuryRiskAlignment(
        on day: WorkoutDayResponse,
        injuryRiskFocus: String
    ) -> [String] {
        // Delegated to the shared gate rather than keeping a second, narrower copy of the keyword
        // list. The two lists had already drifted — this one omitted "shoulder health" and
        // "rotator cuff" that `hasShoulderRisk` carried — and neither recognised the descriptive
        // phrasing a real analysis actually uses ("Left anterior shoulder pain during neutral-grip
        // overhead pressing"), so this rule silently checked nothing for the lifter it was written
        // for. One gate means shoulder caution can never be on for selection and off for
        // validation again.
        guard hasShoulderRisk(injuryRiskFocus: injuryRiskFocus) else { return [] }

        let riskyVerticalPresses = day.exercises.filter { exercise in
            requiresExplicitShoulderGuidance(exerciseName: exercise.exerciseName,
                muscleTarget: exercise.muscleTarget, injuryRiskFocus: injuryRiskFocus)
                && !hasExplicitShoulderGuidance(exercise.notes)
        }

        guard !riskyVerticalPresses.isEmpty else { return [] }
        let names = riskyVerticalPresses.prefix(2).map(\.exerciseName).joined(separator: ", ")
        return [
            // Wording widened with the gate. The rule no longer fires only on impingement and
            // internal rotation, so naming those two would misdescribe the finding for a lifter
            // whose analysis says "anterior shoulder pain". The anchor substring
            // ("is not clearly adapted to the shoulder risk") is matched by
            // `correctionWorthyIssuePatterns` and by `WorkoutValidatorNotice`; both moved with it.
            //
            // `correctionWorthyIssuePatterns`, and NOT demoted under a locked menu — checked by
            // reading both arrays, not recalled. Two earlier versions of this sentence were
            // wrong in opposite directions: the first put the finding in the demotion list, and
            // the mistake propagated into a test that asserted the wrong tier; the second said
            // `menuLockedDemotionPatterns` "contains no shoulder entry at all", which an audit
            // disproved — it holds "uses shoulder-intensive pressing on an Arms/Lateral focus
            // day" and "excessive shoulder joint stress". Neither of those is this finding.
            //
            // It is repairable under a locked menu even though the exercise is not: the check below
            // requires an affirmative exercise-level symptom-limited instruction,
            // so a correction pass has something real to do.
            "Day \(day.dayNumber) includes shoulder pressing that is not clearly adapted to the shoulder risk in the analysis (\(names)). Give each implicated exercise explicit symptom-limited range or stopping guidance; grip labels and warm-up notes alone do not establish adaptation."
        ]
    }

    // MARK: - Exercise-level shoulder coaching contract

    /// This is a bounded coaching-text contract, not a medical suitability assessment.
    func requiresExplicitShoulderGuidance(exerciseName: String, muscleTarget: String, injuryRiskFocus: String) -> Bool {
        guard hasShoulderRisk(injuryRiskFocus: injuryRiskFocus) else { return false }
        let name = normalizeExerciseName(exerciseName)
        return containsAny(name, keywords: ["shoulder press", "overhead press", "arnold press", "military press", "push press", "behind the neck"])
            && !containsAny(name, keywords: ["landmine"])
            && reportedShoulderPainImplicates(exerciseName: exerciseName, muscleTarget: muscleTarget,
                injuryRiskFocus: injuryRiskFocus, treatAsMovementPattern: "vertical press")
    }

    var explicitShoulderGuidance: String {
        "Keep the movement pain free and stop if shoulder pain or pinching occurs."
    }

    func hasExplicitShoulderGuidance(_ notes: String) -> Bool {
        let expanded = notes.lowercased().replacingOccurrences(of: "don't", with: "do not")
            .replacingOccurrences(of: "don’t", with: "do not")
        let text = normalizeExerciseName(expanded)
        // Refuse ambiguous quoted/negated instructions rather than certifying arbitrary prose.
        guard !notes.contains("\""), !notes.contains("“"), !notes.contains("”"),
              notes.range(of: "(^|\\s)['‘]", options: .regularExpression) == nil else { return false }
        let contradictions = ["not pain free", "ignore pain", "ignore shoulder pain", "ignore the pain",
            "continue even if", "continue through pain", "push through the pinch", "work through pain",
            "do not stop", "dont stop", "don t stop", "do not keep", "never stop", "never keep",
            "do not use a pain free", "do not stay within", "avoid stopping", "no need to stop",
            "not necessary to stop", "ignore the instruction", "ignore this instruction"]
        guard !containsAny(text, keywords: contradictions) else { return false }
        let withoutProhibition = text.replacingOccurrences(of: "do not push through pain", with: "")
        guard withoutProhibition.range(of: "\\b(push|work|continue) through(?: [a-z]+){0,4} (pain|pinch|pinching|symptoms)\\b",
            options: .regularExpression) == nil else { return false }
        // Require an imperative at a sentence/clause boundary, not a reported or hypothetical
        // quotation such as 'the previous coach said to stop if pain occurs'.
        let clauses = expanded.components(separatedBy: CharacterSet(charactersIn: ".!?;\n"))
            .flatMap { $0.components(separatedBy: " and ") }.map { normalizeExerciseName($0) }
        let instructions: Set<String> = ["keep the movement pain free", "use a pain free range",
            "stay within a pain free range", "stop short of any pinch", "do not push through pain",
            "stop if pain occurs", "stop if pain develops", "stop if shoulder pain occurs",
            "stop if pinching occurs", "stop if shoulder pain or pinching occurs"]
        // Full clauses, not prefixes: 'stop if pain goes away' and '... is unnecessary'
        // must not gain credit from their opening words. Unrecognized prose stays reviewable.
        return clauses.contains { instructions.contains($0) }
    }

    func addingExplicitShoulderGuidance(to cue: String, exerciseName: String, muscleTarget: String,
                                       injuryRiskFocus: String) -> String {
        guard requiresExplicitShoulderGuidance(exerciseName: exerciseName, muscleTarget: muscleTarget,
            injuryRiskFocus: injuryRiskFocus) else { return cue }
        return "\(cue) \(explicitShoulderGuidance)"
    }

    // MARK: - Joint-Stress Budget

    struct JointStressBudget {
        var shoulder: Double = 0
        var elbow: Double = 0
        var lowerBack: Double = 0
        var knee: Double = 0
    }

    enum ReportedJointStressArea {
        case elbow
        case lowerBack
        case knee
    }

    enum JointStressMovementFamily: CaseIterable, Hashable {
        case curl
        case tricepsExtension
        case closeGripPress
        case dip
        case verticalPress
        case inclinePress
        case horizontalPress
        case hinge
        case squat
        case row
        case splitSquat
        case lunge
        case legPress
        case kneeExtension
    }

    func hasReportedRisk(
        for joint: ReportedJointStressArea,
        injuryRiskFocus: String
    ) -> Bool {
        let reported = normalizedPriorityText(injuryRiskFocus)
        let jointPhrases: [String]
        switch joint {
        case .elbow:
            jointPhrases = ["elbow", "epicondylitis", "epicondyle"]
        case .lowerBack:
            jointPhrases = ["lower back", "low back", "lumbar", "lumbosacral", "sciatica"]
        case .knee:
            jointPhrases = [
                "knee", "patella", "patellar", "meniscus", "meniscal",
                "acl", "mcl", "pcl", "lcl"
            ]
        }
        // Plural tolerant: "knees hurt on squats" and "both elbows" named no joint before.
        guard containsPluralTolerantPriorityPhrase(in: reported, keywords: jointPhrases) else { return false }

        return containsAny(
            reported,
            keywords: [
                "pain", "painful", "hurt", "ache", "discomfort", "injur", "irritat",
                "flare", "tender", "sore", "tight", "strain", "sprain", "instability",
                "surgery", "repair", "reconstruct", "tear", "rupture", "swelling",
                "aggravat", "bothers", "history", "tendin", "herniat", "fracture", "degenerat"
            ]
        )
    }

    func jointStressPhrases(for family: JointStressMovementFamily) -> [String] {
        switch family {
        case .curl:
            return ["curl", "curling"]
        case .tricepsExtension:
            return [
                "triceps extension", "tricep extension", "extension",
                "pressdown", "pushdown", "skull crusher"
            ]
        case .closeGripPress:
            return ["close grip", "close-grip", "jm press"]
        case .dip:
            return ["dip"]
        case .verticalPress:
            return [
                "overhead press", "overhead pressing", "press overhead", "pressing overhead",
                "shoulder press", "military press", "strict press", "vertical press"
            ]
        case .inclinePress:
            return ["incline press", "incline pressing", "incline bench"]
        case .horizontalPress:
            return ["bench press", "bench pressing", "horizontal press", "flat press"]
        case .hinge:
            return ["deadlift", "rdl", "romanian deadlift", "hinge", "good morning"]
        case .squat:
            return ["squat", "squatting"]
        case .row:
            return ["row", "rowing"]
        case .splitSquat:
            return ["split squat", "bulgarian"]
        case .lunge:
            return ["lunge", "lunging"]
        case .legPress:
            return ["leg press"]
        case .kneeExtension:
            return ["leg extension", "knee extension"]
        }
    }

    func jointStressMovementFamily(
        for joint: ReportedJointStressArea,
        metadata: ExerciseMetadata
    ) -> JointStressMovementFamily? {
        let name = normalizedPriorityText(metadata.canonicalName)
        let pattern = normalizedPriorityText(metadata.movementPattern)
        let primary = normalizedPriorityText(metadata.primaryAreas.joined(separator: " "))

        switch joint {
        case .elbow:
            if pattern.contains("curl") && containsAny(primary, keywords: ["bicep", "brachialis", "forearm"]) {
                return .curl
            }
            if pattern.contains("close-grip press") || name.contains("jm press") {
                return .closeGripPress
            }
            if containsAny(pattern, keywords: ["extension", "pressdown"]) && primary.contains("tricep") {
                return .tricepsExtension
            }
            if pattern.contains("dip") {
                return .dip
            }
            if pattern.contains("vertical press") {
                return .verticalPress
            }
            if pattern.contains("incline press") {
                return .inclinePress
            }
            if pattern.contains("horizontal press") {
                return .horizontalPress
            }
        case .lowerBack:
            if pattern.contains("hinge") {
                return .hinge
            }
            if pattern.contains("squat") {
                return .squat
            }
            if pattern.contains("row") {
                return .row
            }
        case .knee:
            if name.contains("split squat") || name.contains("bulgarian") {
                return .splitSquat
            }
            if pattern.contains("lunge") {
                return .lunge
            }
            if pattern.contains("squat") {
                return .squat
            }
            if name.contains("leg press") {
                return .legPress
            }
            if pattern.contains("extension") && containsAny(primary, keywords: ["quad", "glute"]) {
                return .kneeExtension
            }
        }
        return nil
    }

    func reportNamesAnyJointStressMovement(_ reported: String) -> Bool {
        // A bare JOINT ACTION is not a lift, and it must not be allowed to prove that a report
        // named one. This is the same trap `reportNamesAnyMovement` documents at length on the
        // shoulder side, one joint further out, and it was open here.
        //
        // "extension" sits in the Triceps Extension family, which is right for that family: a
        // report saying "pain with triceps extension" should reach those movements. But it is
        // also ordinary anatomical prose everywhere else — "lower back pain with lumbar
        // extension", "limited thoracic extension", "pain on hip extension" — and this union
        // is what decides whether a complaint is SPECIFIC. Counting it made a report that
        // names no lift at all read as specific, which switched off the vague-report fallback
        // in `reportedJointPainImplicates`:
        //
        //   injuryRiskFocus "Lower back pain with lumbar extension." + Barbell Romanian
        //   Deadlift -> the hinge family phrases do not match, this returned true on the bare
        //   token "extension", so the `!reportNamesAnyJointStressMovement` fallback never
        //   fired and the function returned false. `exerciseJointStress` then charged
        //   lowerBack 0 and `validateJointStressBudget`'s lower-back rule could not fire for
        //   that week. A lifter reporting lumbar pain got zero lower-back caution — failing
        //   OPEN, in the one direction an injury rule must never fail.
        //
        // Disqualified from proving specificity only. The word stays in its family, so a
        // report that does name the movement still narrows exactly as before.
        let jointActionWords: Set<String> = ["extension"]
        let movementPhrases = JointStressMovementFamily.allCases
            .flatMap { jointStressPhrases(for: $0) }
            .filter { !jointActionWords.contains($0) }
        return containsPluralTolerantPriorityPhrase(in: reported, keywords: movementPhrases)
    }

    func reportedJointPainImplicates(
        _ joint: ReportedJointStressArea,
        exerciseName: String,
        muscleTarget: String,
        injuryRiskFocus: String
    ) -> Bool {
        let separators = CharacterSet(charactersIn: ".;!?\n\r")
        let riskSegments = normalizedPriorityText(injuryRiskFocus)
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && hasReportedRisk(for: joint, injuryRiskFocus: $0) }
        guard !riskSegments.isEmpty else { return false }

        let metadata = exerciseMetadata(forExerciseName: exerciseName, muscleTarget: muscleTarget)
        let namedOutright = [metadata.canonicalName, exerciseName]
            .map { normalizedPriorityText($0) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let familyPhrases = jointStressMovementFamily(for: joint, metadata: metadata).map {
            jointStressPhrases(for: $0)
        } ?? []

        for segment in riskSegments {
            if containsPluralTolerantPriorityPhrase(in: segment, keywords: namedOutright) {
                return true
            }
            if !familyPhrases.isEmpty,
               containsPluralTolerantPriorityPhrase(in: segment, keywords: familyPhrases) {
                return true
            }
            // Specificity belongs to the sentence that reports this joint problem. An unrelated
            // movement word in another saved source must not narrow a vague complaint to nothing.
            if !reportNamesAnyJointStressMovement(segment) {
                return true
            }
        }
        return false
    }

    /// Per-joint load this movement contributes to a session.
    ///
    /// Every charge is evidence-bound: a movement contributes only when the user's saved pain
    /// history, current check-in, or analysis reports that joint and reaches this movement. A
    /// vague joint report stays broadly cautious; a specific report stays on its named family.
    ///
    /// The owner's instruction is what decides this, and it is worth recording exactly because the
    /// rule reads like a neutral load budget rather than an injury rule: "Stay off of movements
    /// that I haven't flagged." The shoulder charge is built from `metadata.shoulderRisk`, which
    /// is a hardcoded name list that gives a dip a 4 and therefore two points a set. So a week
    /// containing dips could still be told to "drop a redundant pressing slot" on shoulder
    /// grounds, for a lifter who has said dips are fine — his complaint, arriving through a rule
    /// that never read his complaint.
    ///
    /// The consequence is deliberate and should not be mistaken for a bug: for a lifter who has
    /// reported no shoulder problem, `shoulder` is now ZERO and the shoulder budget can never
    /// fire. That is what "stay off" means. Session composition is still policed by rules that
    /// measure work rather than joints — the crowding checks, the pattern-balance rules, and the
    /// day fatigue cap.
    ///
    func exerciseJointStress(
        for exercise: WorkoutExerciseResponse,
        injuryRiskFocus: String
    ) -> JointStressBudget {
        let metadata = exerciseMetadata(for: exercise)
        let name = normalizedPriorityText(exercise.exerciseName)
        let pattern = normalizedPriorityText(metadata.movementPattern)
        let sets = Double(exercise.sets)

        var stress = JointStressBudget()

        let shoulderBase = Double(metadata.shoulderRisk)
        let shoulderIsReported = reportedShoulderPainImplicates(
            exerciseName: exercise.exerciseName,
            muscleTarget: exercise.muscleTarget,
            injuryRiskFocus: injuryRiskFocus
        )
        if shoulderIsReported {
            if containsAny(pattern, keywords: ["horizontal press", "incline press", "vertical press", "close-grip press", "dip", "fly"]) {
                stress.shoulder += shoulderBase * sets * 0.5
            } else if containsAny(pattern, keywords: ["row", "vertical pull", "pullover", "face pull"]) {
                stress.shoulder += max(1, shoulderBase) * sets * 0.2
            } else if containsAny(pattern, keywords: ["lateral raise", "upright row", "rear delt fly"]) {
                stress.shoulder += shoulderBase * sets * 0.3
            }
        }

        let elbowIsReported = reportedJointPainImplicates(
            .elbow,
            exerciseName: exercise.exerciseName,
            muscleTarget: exercise.muscleTarget,
            injuryRiskFocus: injuryRiskFocus
        )
        if elbowIsReported {
            let family = jointStressMovementFamily(for: .elbow, metadata: metadata)
            if family == .curl || family == .tricepsExtension || family == .closeGripPress {
                stress.elbow += sets * 0.4
            }
            if containsAny(name, keywords: ["skull crusher", "preacher curl", "jm press"]) {
                stress.elbow += sets * 0.3
            }
            if family == .horizontalPress || family == .inclinePress
                || family == .verticalPress || family == .dip {
                stress.elbow += sets * 0.2
            }
        }

        let lowerBackIsReported = reportedJointPainImplicates(
            .lowerBack,
            exerciseName: exercise.exerciseName,
            muscleTarget: exercise.muscleTarget,
            injuryRiskFocus: injuryRiskFocus
        )
        if lowerBackIsReported {
            let family = jointStressMovementFamily(for: .lowerBack, metadata: metadata)
            if (family == .hinge || family == .squat) && metadata.equipment != "Machine" {
                stress.lowerBack += Double(metadata.fatigueCost) * sets * 0.4
            }
            if family == .row && !containsAny(name, keywords: ["chest supported", "machine", "cable", "seated cable"]) {
                stress.lowerBack += sets * 0.3
            }
            if name.contains("good morning") {
                stress.lowerBack += sets * 0.5
            }
        }

        let kneeIsReported = reportedJointPainImplicates(
            .knee,
            exerciseName: exercise.exerciseName,
            muscleTarget: exercise.muscleTarget,
            injuryRiskFocus: injuryRiskFocus
        )
        if kneeIsReported,
           jointStressMovementFamily(for: .knee, metadata: metadata) != nil {
            stress.knee += Double(metadata.fatigueCost) * sets * 0.3
        }

        return stress
    }

    func sessionJointStress(for day: WorkoutDayResponse, injuryRiskFocus: String) -> JointStressBudget {
        guard !day.isRestDay else { return JointStressBudget() }
        return day.exercises.reduce(into: JointStressBudget()) { total, exercise in
            let stress = exerciseJointStress(for: exercise, injuryRiskFocus: injuryRiskFocus)
            total.shoulder += stress.shoulder
            total.elbow += stress.elbow
            total.lowerBack += stress.lowerBack
            total.knee += stress.knee
        }
    }

    func validateJointStressBudget(on day: WorkoutDayResponse, injuryRiskFocus: String) -> [String] {
        guard !day.isRestDay else { return [] }
        let stress = sessionJointStress(for: day, injuryRiskFocus: injuryRiskFocus)
        var issues: [String] = []

        let shoulderBudget = 12.0
        if stress.shoulder > shoulderBudget {
            issues.append(
                "Day \(day.dayNumber) accumulates excessive shoulder joint stress (\(String(format: "%.0f", stress.shoulder)) vs \(String(format: "%.0f", shoulderBudget)) budget). Swap a compound press for a machine or cable alternative, or drop a redundant pressing slot."
            )
        }
        if stress.elbow > 14 {
            issues.append(
                "Day \(day.dayNumber) accumulates excessive elbow joint stress (\(String(format: "%.0f", stress.elbow)) vs 14 budget). Reduce overlapping curl/extension work or swap a barbell movement for a cable variant."
            )
        }
        if stress.lowerBack > 14 {
            issues.append(
                "Day \(day.dayNumber) accumulates excessive lower-back stress (\(String(format: "%.0f", stress.lowerBack)) vs 14 budget). Replace a free-weight hinge or row with a chest-supported or machine alternative."
            )
        }
        if stress.knee > 14 {
            issues.append(
                "Day \(day.dayNumber) accumulates excessive knee joint stress (\(String(format: "%.0f", stress.knee)) vs 14 budget). Consider swapping a compound squat for a machine press or reducing heavy quad work."
            )
        }

        return issues
    }

    // MARK: - Contradiction Detection

    func validateNoteContradictions(on day: WorkoutDayResponse, blueprint: ProgramBlueprint, dayStart: Int) -> [String] {
        guard !day.isRestDay else { return [] }
        let note = normalizedPriorityText(day.notes)
        let dayName = normalizedPriorityText(day.dayName)
        let combined = "\(note) \(dayName)"
        var issues: [String] = []

        // GAP 2 (2026-09-04 coverage audit): the literal keyword list below caught the REJECTED
        // candidate but missed the ACCEPTED one, which framed the identical intent as "a balanced
        // lower session to maintain leg mass without adding fatigue" over Back Squat + Barbell
        // Romanian Deadlift (both fatigueCost 3) — no word here overlapped the original list at
        // all. The additions are common paraphrases of the same claim: writing that a session
        // won't spend/add fatigue, will keep it low, or is deliberately light/easy on the system.
        // Deliberately NOT added: bare "fatigue" or "taxing" alone, which would also match a note
        // correctly warning that a day WILL be fatiguing ("this session will be fatiguing, pace
        // yourself") — the false positive that phrase would create costs more trust than the
        // paraphrase gap it would close. Every addition below is a multi-word claim that the
        // session is easy on the system, not a bare mention that fatigue exists.
        if containsAny(combined, keywords: [
            // Whole claims about the day, never the bare words: the note includes the warm-up, and
            // "5 min easy bike" on a heavy day bought a second AI call (2026-12-29).
            "low fatigue", "low-fatigue", "deload",
            "recovery session", "recovery day", "recovery workout", "active recovery",
            "easy session", "easy day", "easy workout", "easier session", "easier day",
            "without adding fatigue", "won't add fatigue", "wont add fatigue",
            "not add fatigue", "won't add much fatigue",
            "keep fatigue low", "keeping fatigue low", "keeps fatigue low",
            "manage fatigue", "managing fatigue", "minimal fatigue",
            "light session", "lighter session", "not too taxing", "not overly taxing",
            "conserve energy", "conserving energy", "save your energy",
            "saving your energy", "spare your energy", "sparing your energy",
            "without taxing", "low-stress session", "low stress session"
        ]) {
            let heavyCompoundCount = day.exercises.filter { exercise in
                let metadata = exerciseMetadata(for: exercise)
                return metadata.fatigueCost >= 3
            }.count
            // The deload week is exempt, because there the proxy is simply wrong. Counting heavy
            // compounds stands in for "this session is hard", and on weeks 1-3 that holds: a note
            // promising low fatigue over two fatigueCost-3 lifts is the contradiction this rule
            // was written for. A deload KEEPS the main lifts and cuts the sets — that is what a
            // deload is — so the same day carries the same compounds while genuinely being
            // easier, and the note saying "deload" is accurate rather than contradictory.
            //
            // Found by the user-journey simulation, which produced this finding on week 4 for two
            // of five personas and on no other week. It was not free: the finding is
            // `.correctionPass`, so on the AI path every deload week bought a paid correction
            // call — and one demanding a repair the menu lock forbids, since the model may not
            // change exercise selection. Set counts on this week belong to the allocator and are
            // already reduced, so nothing the model could legally do would clear it.
            let weekNumber = ((dayStart - 1) / 7) + 1
            if heavyCompoundCount >= 2, !MesocyclePhase.isDeloadWeek(weekNumber) {
                issues.append(
                    // The remedy names the field the model actually OWNS. It used to say "Align
                    // the exercise selection with the session intent", which under menu lock is
                    // an instruction it is forbidden to follow; the note is the model's to write,
                    // and rewriting it is what genuinely resolves the contradiction.
                    "Day \(day.dayNumber) notes describe a low-fatigue or recovery session, but it includes \(heavyCompoundCount) heavy compounds. Rewrite the session note to match the work actually prescribed."
                )
            }
        }

        if containsAny(combined, keywords: ["shoulder friendly", "shoulder-friendly"]) {
            let riskyCount = day.exercises.filter { exercise in
                let metadata = exerciseMetadata(for: exercise)
                return metadata.shoulderRisk >= 3
            }.count
            if riskyCount >= 2 {
                issues.append(
                    "Day \(day.dayNumber) notes describe a shoulder-friendly session, but it includes \(riskyCount) high shoulder-risk exercises. Choose lower-risk pressing or isolation alternatives."
                )
            }
        }

        let matchedPlan = blueprint.dayPlans.first {
            blueprintDayNumber($0.dayIndex, dayStart: dayStart) == day.dayNumber && !$0.isRestDay
        }
        if let focusArea = matchedPlan?.focusArea {
            let focusText = normalizedPriorityText(focusArea)
            if containsAny(combined, keywords: [focusText, "\(focusText) focus", "\(focusText) emphasis"]) {
                let primeCount = day.exercises.filter { exercise in
                    focusStimulusKind(
                        exerciseName: exercise.exerciseName,
                        muscleTarget: exercise.muscleTarget,
                        focusArea: focusArea
                    ) == .prime
                }.count
                if primeCount == 0 {
                    issues.append(
                        "Day \(day.dayNumber) notes claim \(focusArea) emphasis, but the session contains no prime hypertrophy exercises for that area. The notes contradict the actual programming."
                    )
                }
            }
        }

        return issues
    }

    func focusIntentForArea(_ area: String?, within trainingIntent: TrainingIntentPlan) -> MusclePriorityIntent? {
        guard let area else { return nil }
        return trainingIntent.priorities.first { normalizedPriorityText($0.area) == normalizedPriorityText(area) }
    }

    func exerciseMetadata(for exercise: WorkoutExerciseResponse) -> ExerciseMetadata {
        let normalizedName = normalizeExerciseName(exercise.exerciseName)
        if let metadata = exerciseMetadataCatalog[normalizedName] {
            return metadata
        }
        return inferredExerciseMetadata(for: exercise)
    }

    func exerciseMetadata(forExerciseName exerciseName: String, muscleTarget: String) -> ExerciseMetadata {
        exerciseMetadata(
            for: WorkoutExerciseResponse(
                exerciseName: exerciseName,
                sets: 1,
                reps: "1",
                tempo: "",
                restSeconds: 60,
                notes: "",
                muscleTarget: muscleTarget
            )
        )
    }

    func usesDistanceOrDurationPrescription(_ reps: String) -> Bool {
        let normalized = normalizedPriorityText(reps)
        return containsAny(
            normalized,
            keywords: [
                "yard", "yards", "meter", "meters", "metre", "metres",
                "mile", "miles", "foot", "feet", "ft", "seconds", "second",
                "secs", "sec", "minutes", "minute", "mins", "min"
            ]
        )
    }

    func requiresExplicitTempo(
        exerciseName: String,
        muscleTarget: String,
        reps: String
    ) -> Bool {
        let metadata = exerciseMetadata(
            forExerciseName: exerciseName,
            muscleTarget: muscleTarget
        )

        if metadata.movementPattern == "Carry" {
            return false
        }

        if usesDistanceOrDurationPrescription(reps) {
            return false
        }

        return true
    }

    func isDirectCoreHypertrophyMovement(
        exerciseName: String,
        muscleTarget: String,
        reps: String
    ) -> Bool {
        let metadata = exerciseMetadata(
            forExerciseName: exerciseName,
            muscleTarget: muscleTarget
        )
        guard metadata.movementPattern != "Carry" else { return false }

        let directCorePatterns: Set<String> = [
            "Core", "Spinal Flexion", "Leg Raise", "Anti-Extension", "Anti-Rotation"
        ]
        if directCorePatterns.contains(metadata.movementPattern) {
            return true
        }

        let coreAliases = Set(
            ["Core/Abs", "Abs", "Lower Abs", "Anterior Core", "Obliques", "Serratus"]
                .map(normalizedPriorityText)
        )
        let primaryAliases = Set(
            metadata.primaryAreas
                .flatMap { stimulusAreaAliases(for: $0) }
                .map(normalizedPriorityText)
        )

        return !coreAliases.isDisjoint(with: primaryAliases) && !usesDistanceOrDurationPrescription(reps)
    }

    func evidenceTunedCoachingLanguage(_ text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return cleaned }

        let replacements: [(pattern: String, replacement: String)] = [
            (#"(?i)\bAPT correction\b"#, "pelvic-position and bracing work"),
            (#"(?i)\banterior pelvic tilt correction\b"#, "pelvic-position and bracing work"),
            (#"(?i)\bfix(?:ing)? your anterior pelvic tilt\b"#, "improve pelvic control and exercise position"),
            (#"(?i)\bcorrect(?:ing|ion)? your anterior pelvic tilt\b"#, "improve pelvic control and exercise position"),
            (#"(?i)\bcontributing to your anterior pelvic tilt\b"#, "that may be contributing to your hip-position and setup challenges"),
            (#"(?i)\bas important as the lifting\b"#, "supports the lifting quality")
        ]

        for replacement in replacements {
            cleaned = cleaned.replacingOccurrences(
                of: replacement.pattern,
                with: replacement.replacement,
                options: .regularExpression
            )
        }

        return cleaned
    }

    var exerciseMetadataCatalog: [String: ExerciseMetadata] {
        Self.exerciseMetadataCatalogCache
    }

    var exerciseMetadataEntries: [ExerciseMetadata] {
        Self.exerciseMetadataEntriesCache
    }

    static let exerciseMetadataEntriesCache: [ExerciseMetadata] = [
            ExerciseMetadata(canonicalName: "Incline Dumbbell Press", primaryAreas: ["Upper Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Incline Press", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Incline Barbell Press", primaryAreas: ["Upper Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Incline Press", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Flat Barbell Bench Press", primaryAreas: ["Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Horizontal Press", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Machine Chest Press", primaryAreas: ["Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Horizontal Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Cable Fly", primaryAreas: ["Chest"], secondaryAreas: [], movementPattern: "Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Low-Incline Cable Fly", primaryAreas: ["Upper Chest"], secondaryAreas: [], movementPattern: "Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dip (Assisted or Weighted)", primaryAreas: ["Chest", "Triceps"], secondaryAreas: ["Anterior Deltoids"], movementPattern: "Dip", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Seated Dumbbell Shoulder Press", primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Triceps"], movementPattern: "Vertical Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Machine Shoulder Press", primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Triceps"], movementPattern: "Vertical Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Dumbbell Shoulder Press", primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Triceps"], movementPattern: "Vertical Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Dumbbell Arnold Press", primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Lateral Deltoids", "Triceps"], movementPattern: "Vertical Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Cable Lateral Raise", primaryAreas: ["Lateral Deltoids"], secondaryAreas: [], movementPattern: "Lateral Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Machine Lateral Raise", primaryAreas: ["Lateral Deltoids"], secondaryAreas: [], movementPattern: "Lateral Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dumbbell Lateral Raise", primaryAreas: ["Lateral Deltoids"], secondaryAreas: [], movementPattern: "Lateral Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Reverse Pec Deck", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Rear Delt Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Rear Delt Fly", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Rear Delt Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Chest-Supported Rear Delt Row", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back", "Biceps"], movementPattern: "Rear Delt Row", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Face Pull", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Face Pull", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Face Pull with External Rotation", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Face Pull", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Band Pull-Apart", primaryAreas: ["Shoulders"], secondaryAreas: ["Upper Back"], movementPattern: "Scapular Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Prone Incline Y-Raise", primaryAreas: ["Shoulders"], secondaryAreas: ["Upper Back"], movementPattern: "Scapular Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Pull-Up (Weighted or Assisted)", primaryAreas: ["Lats"], secondaryAreas: ["Biceps"], movementPattern: "Vertical Pull", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Lat Pulldown", primaryAreas: ["Lats"], secondaryAreas: ["Biceps"], movementPattern: "Vertical Pull", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Straight-Arm Pulldown", primaryAreas: ["Lats"], secondaryAreas: [], movementPattern: "Pullover", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Chest-Supported Row", primaryAreas: ["Upper Back"], secondaryAreas: ["Lats", "Biceps"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Chest-Supported T-Bar Row", primaryAreas: ["Upper Back"], secondaryAreas: ["Lats", "Biceps"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Wide-Grip Cable Row", primaryAreas: ["Upper Back"], secondaryAreas: ["Lats", "Biceps"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Machine Row", primaryAreas: ["Mid Back"], secondaryAreas: ["Lats", "Biceps"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Seated Cable Row", primaryAreas: ["Mid Back"], secondaryAreas: ["Lats", "Biceps"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Single-Arm Dumbbell Row", primaryAreas: ["Lats"], secondaryAreas: ["Upper Back", "Biceps"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "EZ-Bar Curl", primaryAreas: ["Biceps"], secondaryAreas: ["Forearms"], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Barbell Curl", primaryAreas: ["Biceps"], secondaryAreas: ["Forearms"], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Incline Dumbbell Curl", primaryAreas: ["Biceps"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "EZ-Bar Preacher Curl", primaryAreas: ["Biceps"], secondaryAreas: ["Forearms"], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Curl", primaryAreas: ["Biceps"], secondaryAreas: ["Forearms"], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dumbbell Hammer Curl", primaryAreas: ["Brachialis"], secondaryAreas: ["Biceps", "Forearms"], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Hammer Curl", primaryAreas: ["Brachialis"], secondaryAreas: ["Biceps", "Forearms"], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Rope Triceps Pressdown", primaryAreas: ["Triceps"], secondaryAreas: [], movementPattern: "Pressdown", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Triceps Pressdown", primaryAreas: ["Triceps"], secondaryAreas: [], movementPattern: "Pressdown", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Overhead Cable Triceps Extension", primaryAreas: ["Triceps"], secondaryAreas: [], movementPattern: "Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Close-Grip Barbell Bench Press", primaryAreas: ["Triceps"], secondaryAreas: ["Chest", "Anterior Deltoids"], movementPattern: "Close-Grip Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "EZ-Bar JM Press", primaryAreas: ["Triceps"], secondaryAreas: ["Chest", "Anterior Deltoids"], movementPattern: "Close-Grip Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "EZ-Bar Skull Crusher", primaryAreas: ["Triceps"], secondaryAreas: [], movementPattern: "Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Back Squat", primaryAreas: ["Quads"], secondaryAreas: ["Glutes", "Hamstrings"], movementPattern: "Squat", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Front Squat", primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Squat", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Barbell Romanian Deadlift", primaryAreas: ["Hamstrings"], secondaryAreas: ["Glutes", "Posterior Chain"], movementPattern: "Hinge", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Trap Bar Deadlift", primaryAreas: ["Quads", "Posterior Chain"], secondaryAreas: ["Glutes", "Hamstrings"], movementPattern: "Hinge", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Leg Press", primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "45-Degree Leg Press", primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Single-Leg Press", primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Dumbbell Walking Lunge", primaryAreas: ["Quads/Glutes"], secondaryAreas: ["Quads", "Hamstrings"], movementPattern: "Lunge", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Dumbbell Bulgarian Split Squat", primaryAreas: ["Quads/Glutes"], secondaryAreas: ["Quads"], movementPattern: "Split Squat", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Hack Squat", primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Squat", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Machine Leg Curl", primaryAreas: ["Hamstrings"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Lying Leg Curl", primaryAreas: ["Hamstrings"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Seated Leg Curl", primaryAreas: ["Hamstrings"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Glute-Ham Raise", primaryAreas: ["Hamstrings"], secondaryAreas: ["Glutes"], movementPattern: "Curl", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Machine Leg Extension", primaryAreas: ["Quads"], secondaryAreas: [], movementPattern: "Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Barbell Hip Thrust", primaryAreas: ["Glutes"], secondaryAreas: ["Hamstrings"], movementPattern: "Hip Thrust", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Standing Calf Raise", primaryAreas: ["Calves"], secondaryAreas: [], movementPattern: "Calf Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Seated Calf Raise", primaryAreas: ["Calves"], secondaryAreas: [], movementPattern: "Calf Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Crunch", primaryAreas: ["Abs"], secondaryAreas: [], movementPattern: "Spinal Flexion", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Crossover", primaryAreas: ["Chest"], secondaryAreas: [], movementPattern: "Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Pec Deck", primaryAreas: ["Chest"], secondaryAreas: [], movementPattern: "Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Hanging Knee Raise", primaryAreas: ["Lower Abs"], secondaryAreas: [], movementPattern: "Leg Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Ab Wheel Rollout", primaryAreas: ["Anterior Core"], secondaryAreas: ["Shoulders"], movementPattern: "Anti-Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Pallof Press", primaryAreas: ["Obliques"], secondaryAreas: ["Anterior Core"], movementPattern: "Anti-Rotation", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dumbbell Farmer's Walk", primaryAreas: ["Anterior Core"], secondaryAreas: ["Forearms", "Upper Back"], movementPattern: "Carry", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Barbell Shrug", primaryAreas: ["Upper Back"], secondaryAreas: [], movementPattern: "Shrug", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Landmine Press", primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Upper Chest", "Triceps"], movementPattern: "Landmine Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Incline Smith Machine Press", primaryAreas: ["Upper Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Incline Press", fatigueCost: 2),

            ExerciseMetadata(canonicalName: "Dumbbell Bench Press", primaryAreas: ["Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Horizontal Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Flat Dumbbell Fly", primaryAreas: ["Chest"], secondaryAreas: [], movementPattern: "Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Decline Barbell Bench Press", primaryAreas: ["Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Horizontal Press", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Smith Machine Bench Press", primaryAreas: ["Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Horizontal Press", fatigueCost: 2),

            ExerciseMetadata(canonicalName: "Machine Incline Press", primaryAreas: ["Upper Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Incline Press", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Low-Incline Dumbbell Fly", primaryAreas: ["Upper Chest"], secondaryAreas: [], movementPattern: "Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Reverse-Grip Barbell Bench Press", primaryAreas: ["Upper Chest"], secondaryAreas: ["Triceps"], movementPattern: "Horizontal Press", fatigueCost: 2, shoulderRisk: 2),

            ExerciseMetadata(canonicalName: "Barbell Overhead Press", primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Triceps", "Lateral Deltoids"], movementPattern: "Vertical Press", fatigueCost: 3, shoulderRisk: 3),
            ExerciseMetadata(canonicalName: "Smith Machine Overhead Press", primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Triceps"], movementPattern: "Vertical Press", fatigueCost: 2, shoulderRisk: 2),

            ExerciseMetadata(canonicalName: "Behind-the-Back Cable Lateral Raise", primaryAreas: ["Lateral Deltoids"], secondaryAreas: [], movementPattern: "Lateral Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Leaning Dumbbell Lateral Raise", primaryAreas: ["Lateral Deltoids"], secondaryAreas: [], movementPattern: "Lateral Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Cable Upright Row", primaryAreas: ["Lateral Deltoids"], secondaryAreas: ["Upper Back", "Anterior Deltoids"], movementPattern: "Upright Row", fatigueCost: 2, shoulderRisk: 2),
            ExerciseMetadata(canonicalName: "Lying Incline Dumbbell Lateral Raise", primaryAreas: ["Lateral Deltoids"], secondaryAreas: [], movementPattern: "Lateral Raise", fatigueCost: 1),

            ExerciseMetadata(canonicalName: "Prone Incline Dumbbell Rear Delt Raise", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Rear Delt Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Reverse Cable Crossover", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Rear Delt Fly", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dumbbell Rear Delt Fly", primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Rear Delt Fly", fatigueCost: 1),

            ExerciseMetadata(canonicalName: "Neutral-Grip Lat Pulldown", primaryAreas: ["Lats"], secondaryAreas: ["Biceps"], movementPattern: "Vertical Pull", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Cable Pullover", primaryAreas: ["Lats"], secondaryAreas: [], movementPattern: "Pullover", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Chin-Up", primaryAreas: ["Lats"], secondaryAreas: ["Biceps"], movementPattern: "Vertical Pull", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Machine Lat Pulldown", primaryAreas: ["Lats"], secondaryAreas: ["Biceps"], movementPattern: "Vertical Pull", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Single-Arm Cable Row", primaryAreas: ["Lats"], secondaryAreas: ["Upper Back", "Biceps"], movementPattern: "Row", fatigueCost: 2),

            ExerciseMetadata(canonicalName: "Barbell Bent-Over Row", primaryAreas: ["Upper Back"], secondaryAreas: ["Lats", "Biceps"], movementPattern: "Row", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Landmine Meadows Row", primaryAreas: ["Upper Back", "Lats"], secondaryAreas: ["Biceps"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Cable High Row", primaryAreas: ["Upper Back"], secondaryAreas: ["Rear Deltoids"], movementPattern: "Row", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Dumbbell Shrug", primaryAreas: ["Upper Back"], secondaryAreas: [], movementPattern: "Shrug", fatigueCost: 1),

            ExerciseMetadata(canonicalName: "Dumbbell Spider Curl", primaryAreas: ["Biceps"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Bayesian Cable Curl", primaryAreas: ["Biceps"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dumbbell Concentration Curl", primaryAreas: ["Biceps"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Machine Preacher Curl", primaryAreas: ["Biceps"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 1),

            ExerciseMetadata(canonicalName: "Dumbbell Overhead Triceps Extension", primaryAreas: ["Triceps"], secondaryAreas: [], movementPattern: "Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Machine Dip", primaryAreas: ["Triceps"], secondaryAreas: ["Chest", "Anterior Deltoids"], movementPattern: "Dip", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Cable Kickback", primaryAreas: ["Triceps"], secondaryAreas: [], movementPattern: "Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "V-Bar Pressdown", primaryAreas: ["Triceps"], secondaryAreas: [], movementPattern: "Pressdown", fatigueCost: 1),

            ExerciseMetadata(canonicalName: "Pendulum Squat", primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Squat", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Sissy Squat", primaryAreas: ["Quads"], secondaryAreas: [], movementPattern: "Squat", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Belt Squat", primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Squat", fatigueCost: 2),

            ExerciseMetadata(canonicalName: "Barbell Stiff-Leg Deadlift", primaryAreas: ["Hamstrings"], secondaryAreas: ["Glutes", "Posterior Chain"], movementPattern: "Hinge", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Dumbbell Single-Leg Romanian Deadlift", primaryAreas: ["Hamstrings"], secondaryAreas: ["Glutes"], movementPattern: "Hinge", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Nordic Hamstring Curl", primaryAreas: ["Hamstrings"], secondaryAreas: [], movementPattern: "Curl", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Cable Pull-Through", primaryAreas: ["Glutes", "Hamstrings"], secondaryAreas: ["Posterior Chain"], movementPattern: "Hinge", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Barbell Good Morning", primaryAreas: ["Hamstrings"], secondaryAreas: ["Glutes", "Posterior Chain"], movementPattern: "Hinge", fatigueCost: 3),

            ExerciseMetadata(canonicalName: "Cable Glute Kickback", primaryAreas: ["Glutes"], secondaryAreas: [], movementPattern: "Hip Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Single-Leg Hip Thrust", primaryAreas: ["Glutes"], secondaryAreas: ["Hamstrings"], movementPattern: "Hip Thrust", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "Barbell Sumo Deadlift", primaryAreas: ["Glutes"], secondaryAreas: ["Quads", "Hamstrings", "Posterior Chain"], movementPattern: "Hinge", fatigueCost: 3),
            ExerciseMetadata(canonicalName: "Dumbbell Reverse Lunge", primaryAreas: ["Glutes"], secondaryAreas: ["Quads"], movementPattern: "Lunge", fatigueCost: 2),
            ExerciseMetadata(canonicalName: "45-Degree Back Extension", primaryAreas: ["Glutes"], secondaryAreas: ["Hamstrings", "Posterior Chain"], movementPattern: "Hip Extension", fatigueCost: 1),

            ExerciseMetadata(canonicalName: "Leg Press Calf Raise", primaryAreas: ["Calves"], secondaryAreas: [], movementPattern: "Calf Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Smith Machine Calf Raise", primaryAreas: ["Calves"], secondaryAreas: [], movementPattern: "Calf Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Single-Leg Standing Calf Raise", primaryAreas: ["Calves"], secondaryAreas: [], movementPattern: "Calf Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Donkey Calf Raise", primaryAreas: ["Calves"], secondaryAreas: [], movementPattern: "Calf Raise", fatigueCost: 1),

            ExerciseMetadata(canonicalName: "Hanging Leg Raise", primaryAreas: ["Lower Abs"], secondaryAreas: [], movementPattern: "Leg Raise", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Machine Crunch", primaryAreas: ["Abs"], secondaryAreas: [], movementPattern: "Spinal Flexion", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Decline Weighted Crunch", primaryAreas: ["Abs"], secondaryAreas: [], movementPattern: "Spinal Flexion", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dead Bug", primaryAreas: ["Anterior Core"], secondaryAreas: [], movementPattern: "Anti-Extension", fatigueCost: 1),
            ExerciseMetadata(canonicalName: "Dumbbell Suitcase Carry", primaryAreas: ["Obliques"], secondaryAreas: ["Forearms"], movementPattern: "Carry", fatigueCost: 2)
    ]

    static let exerciseNameAliasCache: [String: String] = {
        let entries: [(String, String)] = [
            // Disambiguation forward-aliases: the pre-rename names, so a model still
            // emitting "Hammer Curl" resolves to the explicit catalog entry instead of
            // creating a second identity. Kept in step with
            // ExerciseNameDisambiguation.renames, which is the source of truth.
            ("Arnold Press", "Dumbbell Arnold Press"),
            ("Bulgarian Split Squat", "Dumbbell Bulgarian Split Squat"),
            ("Bulgarian Split Squats", "Dumbbell Bulgarian Split Squat"),
            ("Close-Grip Bench Press", "Close-Grip Barbell Bench Press"),
            ("Concentration Curl", "Dumbbell Concentration Curl"),
            ("Concentration Curls", "Dumbbell Concentration Curl"),
            ("Face Pull", "Cable Face Pull"),
            ("Face Pulls", "Cable Face Pull"),
            ("Face Pull with External Rotation", "Cable Face Pull with External Rotation"),
            ("Face Pull with External Rotations", "Cable Face Pull with External Rotation"),
            ("Farmer's Walk", "Dumbbell Farmer's Walk"),
            ("Farmer's Walks", "Dumbbell Farmer's Walk"),
            ("Good Morning", "Barbell Good Morning"),
            ("Good Mornings", "Barbell Good Morning"),
            ("Hammer Curl", "Dumbbell Hammer Curl"),
            ("Hammer Curls", "Dumbbell Hammer Curl"),
            ("Hip Thrust", "Barbell Hip Thrust"),
            ("Hip Thrusts", "Barbell Hip Thrust"),
            ("JM Press", "EZ-Bar JM Press"),
            ("Leg Curl", "Machine Leg Curl"),
            ("Leg Curls", "Machine Leg Curl"),
            ("Leg Extension", "Machine Leg Extension"),
            ("Leg Extensions", "Machine Leg Extension"),
            ("Meadows Row", "Landmine Meadows Row"),
            ("Meadows Rows", "Landmine Meadows Row"),
            ("Pallof Press", "Cable Pallof Press"),
            ("Preacher Curl", "EZ-Bar Preacher Curl"),
            ("Preacher Curls", "EZ-Bar Preacher Curl"),
            ("Reverse Lunge", "Dumbbell Reverse Lunge"),
            ("Reverse Lunges", "Dumbbell Reverse Lunge"),
            ("Romanian Deadlift", "Barbell Romanian Deadlift"),
            ("Romanian Deadlifts", "Barbell Romanian Deadlift"),
            ("Single-Leg Romanian Deadlift", "Dumbbell Single-Leg Romanian Deadlift"),
            ("Single-Leg Romanian Deadlifts", "Dumbbell Single-Leg Romanian Deadlift"),
            ("Skull Crusher", "EZ-Bar Skull Crusher"),
            ("Skull Crushers", "EZ-Bar Skull Crusher"),
            ("Spider Curl", "Dumbbell Spider Curl"),
            ("Spider Curls", "Dumbbell Spider Curl"),
            ("Stiff-Leg Deadlift", "Barbell Stiff-Leg Deadlift"),
            ("Stiff-Leg Deadlifts", "Barbell Stiff-Leg Deadlift"),
            ("Suitcase Carry", "Dumbbell Suitcase Carry"),
            ("Suitcase Carrys", "Dumbbell Suitcase Carry"),
            ("Sumo Deadlift", "Barbell Sumo Deadlift"),
            ("Sumo Deadlifts", "Barbell Sumo Deadlift"),
            ("Walking Lunge", "Dumbbell Walking Lunge"),
            ("Walking Lunges", "Dumbbell Walking Lunge"),
            ("Face Pulls", "Cable Face Pull"),
            ("Cable Face Pulls", "Cable Face Pull"),
            ("Cable Rope Pushdown", "Rope Triceps Pressdown"),
            ("Cable Rope Pushdowns", "Rope Triceps Pressdown"),
            ("Rope Pushdown", "Rope Triceps Pressdown"),
            ("Rope Pushdowns", "Rope Triceps Pressdown"),
            ("Cable Pushdown", "Cable Triceps Pressdown"),
            ("Cable Pushdowns", "Cable Triceps Pressdown"),
            ("Cable Tricep Pushdown", "Cable Triceps Pressdown"),
            ("Cable Tricep Pushdowns", "Cable Triceps Pressdown"),
            ("Cable Triceps Pushdown", "Cable Triceps Pressdown"),
            ("Cable Triceps Pushdowns", "Cable Triceps Pressdown"),
            ("Dumbbell Hammer Curls", "Dumbbell Hammer Curl"),
            ("Cable Hammer Curls", "Cable Hammer Curl"),
            ("Barbell Curls", "Barbell Curl"),
            ("Barbell Shrugs", "Barbell Shrug"),
            ("Band Pull Apart", "Band Pull-Apart"),
            ("Band Pull Aparts", "Band Pull-Apart"),
            ("Lying Leg Curls", "Lying Leg Curl"),
            ("Glute Ham Raise", "Glute-Ham Raise"),
            ("Cable Crossovers", "Cable Crossover"),
            ("Chin Up", "Chin-Up"),
            ("Chin Ups", "Chin-Up"),
            ("Chinup", "Chin-Up"),
            ("Chinups", "Chin-Up"),
            ("Weighted Chin-Up", "Chin-Up"),
            ("Neutral Grip Lat Pulldown", "Neutral-Grip Lat Pulldown"),
            ("Neutral Grip Pulldown", "Neutral-Grip Lat Pulldown"),
            // "Close Grip Lat Pulldown" deliberately has NO alias. It used to point at
            // "Close-Grip Lat Pulldown", which is not a catalogue entry — the only one of 173
            // aliases that renamed a model-emitted name into an identity with no metadata
            // behind it, leaving it to `inferredExerciseMetadata`.
            //
            // Removed rather than repointed, because repointing is not history-safe.
            // `ExerciseWeightEntry.canonicalLookupKey` folds punctuation to spaces, so
            // "Close Grip Lat Pulldown" and "Close-Grip Lat Pulldown" are already the SAME
            // weight-history key and dropping the rename moves nobody's logged loads. Aliasing
            // it to "Neutral-Grip Lat Pulldown" instead would have keyed future prescriptions
            // to a different bucket and silently stranded whatever the athlete had logged.
            // Adding a catalogue entry was the other option and is worse still: selection order
            // in `metadataFocusExerciseCatalog` is tie-broken by catalogue POSITION, so a new
            // entry shifts the deterministic menu for every Lats-priority athlete.
            //
            // Enforced by `ExerciseAliasIntegrityTests`.
            ("Cable Pullovers", "Cable Pullover"),
            ("Machine Pulldown", "Machine Lat Pulldown"),
            ("Single Arm Cable Row", "Single-Arm Cable Row"),
            ("One Arm Cable Row", "Single-Arm Cable Row"),
            ("Bent Over Row", "Barbell Bent-Over Row"),
            ("Bent-Over Row", "Barbell Bent-Over Row"),
            ("Barbell Row", "Barbell Bent-Over Row"),
            ("Barbell Rows", "Barbell Bent-Over Row"),
            ("Meadows Rows", "Landmine Meadows Row"),
            ("Dumbbell Shrugs", "Dumbbell Shrug"),
            ("DB Shrug", "Dumbbell Shrug"),
            ("DB Shrugs", "Dumbbell Shrug"),
            ("Cable High Rows", "Cable High Row"),
            ("Behind the Back Cable Lateral Raise", "Behind-the-Back Cable Lateral Raise"),
            ("Behind Back Cable Lateral Raise", "Behind-the-Back Cable Lateral Raise"),
            ("Leaning Lateral Raise", "Leaning Dumbbell Lateral Raise"),
            ("Leaning DB Lateral Raise", "Leaning Dumbbell Lateral Raise"),
            ("Cable Upright Rows", "Cable Upright Row"),
            ("Wide Grip Cable Upright Row", "Cable Upright Row"),
            ("Lying Lateral Raise", "Lying Incline Dumbbell Lateral Raise"),
            ("Incline Lateral Raise", "Lying Incline Dumbbell Lateral Raise"),
            ("Prone Rear Delt Raise", "Prone Incline Dumbbell Rear Delt Raise"),
            ("Incline Rear Delt Raise", "Prone Incline Dumbbell Rear Delt Raise"),
            ("Prone Dumbbell Rear Delt Raise", "Prone Incline Dumbbell Rear Delt Raise"),
            ("Reverse Cable Crossovers", "Reverse Cable Crossover"),
            ("Reverse Cable Fly", "Reverse Cable Crossover"),
            ("Dumbbell Rear Delt Flys", "Dumbbell Rear Delt Fly"),
            ("Bent-Over Dumbbell Rear Delt Fly", "Dumbbell Rear Delt Fly"),
            ("Bent Over Rear Delt Fly", "Dumbbell Rear Delt Fly"),
            ("Spider Curls", "Dumbbell Spider Curl"),
            ("Bayesian Curl", "Bayesian Cable Curl"),
            ("Bayesian Curls", "Bayesian Cable Curl"),
            ("Concentration Curls", "Dumbbell Concentration Curl"),
            ("Machine Preacher Curls", "Machine Preacher Curl"),
            ("Machine Bicep Curl", "Machine Preacher Curl"),
            ("V Bar Pressdown", "V-Bar Pressdown"),
            ("V-Bar Pushdown", "V-Bar Pressdown"),
            ("V Bar Pushdown", "V-Bar Pressdown"),
            ("Cable Kickbacks", "Cable Kickback"),
            ("Tricep Kickback", "Cable Kickback"),
            ("Triceps Kickback", "Cable Kickback"),
            ("Machine Dips", "Machine Dip"),
            ("Assisted Dip Machine", "Machine Dip"),
            ("Dumbbell Overhead Extension", "Dumbbell Overhead Triceps Extension"),
            ("DB Overhead Triceps Extension", "Dumbbell Overhead Triceps Extension"),
            ("Overhead Dumbbell Extension", "Dumbbell Overhead Triceps Extension"),
            ("Pendulum Squats", "Pendulum Squat"),
            ("Sissy Squats", "Sissy Squat"),
            ("Belt Squats", "Belt Squat"),
            ("Stiff Leg Deadlift", "Barbell Stiff-Leg Deadlift"),
            ("Stiff Legged Deadlift", "Barbell Stiff-Leg Deadlift"),
            ("Single Leg Romanian Deadlift", "Dumbbell Single-Leg Romanian Deadlift"),
            ("Single Leg RDL", "Dumbbell Single-Leg Romanian Deadlift"),
            ("Nordic Curl", "Nordic Hamstring Curl"),
            ("Nordic Curls", "Nordic Hamstring Curl"),
            ("Nordic Hamstring Curls", "Nordic Hamstring Curl"),
            ("Cable Pull Through", "Cable Pull-Through"),
            ("Cable Pull Throughs", "Cable Pull-Through"),
            ("Pull Through", "Cable Pull-Through"),
            ("Good Mornings", "Barbell Good Morning"),
            ("Cable Glute Kickbacks", "Cable Glute Kickback"),
            ("Glute Kickback", "Cable Glute Kickback"),
            ("Single Leg Hip Thrust", "Single-Leg Hip Thrust"),
            ("Single-Leg Glute Bridge", "Single-Leg Hip Thrust"),
            ("Sumo Deadlifts", "Barbell Sumo Deadlift"),
            ("Reverse Lunges", "Dumbbell Reverse Lunge"),
            ("Back Extension", "45-Degree Back Extension"),
            ("Hyperextension", "45-Degree Back Extension"),
            ("45 Degree Back Extension", "45-Degree Back Extension"),
            ("Leg Press Calf Raises", "Leg Press Calf Raise"),
            ("Smith Machine Calf Raises", "Smith Machine Calf Raise"),
            ("Single Leg Calf Raise", "Single-Leg Standing Calf Raise"),
            ("Single-Leg Calf Raise", "Single-Leg Standing Calf Raise"),
            ("Donkey Calf Raises", "Donkey Calf Raise"),
            ("Hanging Leg Raises", "Hanging Leg Raise"),
            ("Straight Leg Hanging Raise", "Hanging Leg Raise"),
            ("Machine Crunches", "Machine Crunch"),
            ("Decline Crunch", "Decline Weighted Crunch"),
            ("Weighted Decline Crunch", "Decline Weighted Crunch"),
            ("Dead Bugs", "Dead Bug"),
            ("Suitcase Carries", "Dumbbell Suitcase Carry"),
            ("Dumbbell Bench Presses", "Dumbbell Bench Press"),
            ("DB Bench Press", "Dumbbell Bench Press"),
            ("Flat Dumbbell Flys", "Flat Dumbbell Fly"),
            ("DB Fly", "Flat Dumbbell Fly"),
            ("Flat DB Fly", "Flat Dumbbell Fly"),
            ("Decline Bench Press", "Decline Barbell Bench Press"),
            ("Smith Machine Bench Presses", "Smith Machine Bench Press"),
            ("Machine Incline Presses", "Machine Incline Press"),
            ("Incline Machine Press", "Machine Incline Press"),
            ("Low Incline Dumbbell Fly", "Low-Incline Dumbbell Fly"),
            ("Reverse Grip Bench Press", "Reverse-Grip Barbell Bench Press"),
            ("Reverse-Grip Bench Press", "Reverse-Grip Barbell Bench Press"),
            ("Overhead Press", "Barbell Overhead Press"),
            ("Standing Overhead Press", "Barbell Overhead Press"),
            ("Strict Press", "Barbell Overhead Press"),
            ("Military Press", "Barbell Overhead Press"),
            ("Smith Machine Shoulder Press", "Smith Machine Overhead Press")
        ]
        var dict = [String: String]()
        for (key, value) in entries {
            dict[normalizedExerciseNameKey(key)] = value
        }
        return dict
    }()

    static let exerciseMetadataCatalogCache: [String: ExerciseMetadata] = {
        var dict = [String: ExerciseMetadata]()
        for entry in exerciseMetadataEntriesCache {
            let enriched = ClaudeService.enrichedExerciseMetadata(entry)
            dict[normalizedExerciseNameKey(entry.canonicalName)] = enriched
        }
        return dict
    }()

    func inferredExerciseMetadata(for exercise: WorkoutExerciseResponse) -> ExerciseMetadata {
        let nameText = normalizedPriorityText(exercise.exerciseName)
        let targetText = normalizedPriorityText(exercise.muscleTarget)
        let combinedText = "\(nameText) \(targetText)"

        let targetsBiceps = containsAny(targetText, keywords: ["bicep"])
        let targetsTriceps = containsAny(targetText, keywords: ["tricep"])
        let targetsShoulders = containsAny(targetText, keywords: ["shoulder", "delt", "deltoid"])
        let targetsRearDelts = containsAny(targetText, keywords: ["rear delt", "posterior delt"])
        let targetsLateralDelts = containsAny(targetText, keywords: ["lateral delt", "side delt"])
        let targetsAnteriorDelts = containsAny(targetText, keywords: ["front delt", "anterior delt"])
        let targetsUpperChest = containsAny(targetText, keywords: ["upper chest", "clavicular"])
        let targetsChest = containsAny(targetText, keywords: ["chest", "pec"])
        let targetsLats = containsPriorityPhrase(in: targetText, keywords: ["lat", "lats", "latissimus dorsi", "latissimus"])
        let targetsBack = containsAny(targetText, keywords: ["back"])
        let targetsUpperBack = containsAny(targetText, keywords: ["upper back", "mid back"])
        let targetsQuads = containsAny(targetText, keywords: ["quad"])
        let targetsHamstrings = containsAny(targetText, keywords: ["hamstring", "posterior chain"])
        let targetsGlutes = containsAny(targetText, keywords: ["glute"])
        let isLowerBodyCurlPattern = containsAny(combinedText, keywords: ["leg curl", "hamstring curl"])

        if containsAny(combinedText, keywords: ["core", "abs", "oblique", "crunch", "plank", "rollout", "pallof", "leg raise", "knee raise", "serratus"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Core/Abs"], secondaryAreas: [], movementPattern: "Core", fatigueCost: 1))
        }
        if containsAny(combinedText, keywords: ["calf"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Calves"], secondaryAreas: [], movementPattern: "Calf Raise", fatigueCost: 1))
        }
        if containsAny(combinedText, keywords: ["wrist curl", "wrist extension", "reverse curl"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Forearms"], secondaryAreas: ["Biceps"], movementPattern: "Forearm", fatigueCost: 1))
        }
        if containsAny(combinedText, keywords: ["y raise", "trap 3", "scaption", "wall slide", "external rotation", "pull apart"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Shoulders"], secondaryAreas: ["Upper Back"], movementPattern: "Scapular Raise", fatigueCost: 1))
        }
        if containsAny(combinedText, keywords: ["brachialis", "hammer curl", "cross body curl"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Brachialis"], secondaryAreas: ["Biceps", "Forearms"], movementPattern: "Curl", fatigueCost: 1))
        }
        if targetsBiceps || (containsAny(combinedText, keywords: ["bicep", "curl", "preacher curl", "bayesian curl"]) && !isLowerBodyCurlPattern) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Biceps"], secondaryAreas: ["Forearms"], movementPattern: "Curl", fatigueCost: 1))
        }
        if targetsTriceps || containsAny(combinedText, keywords: ["tricep", "pressdown", "kickback", "skull crusher", "jm press", "triceps extension", "overhead extension"]) {
            let usesCompoundPressPattern = containsAny(nameText, keywords: ["press"]) && !containsAny(nameText, keywords: ["pressdown"])
            return Self.enrichedExerciseMetadata(ExerciseMetadata(
                canonicalName: exercise.exerciseName,
                primaryAreas: ["Triceps"],
                secondaryAreas: usesCompoundPressPattern ? ["Chest", "Anterior Deltoids"] : [],
                movementPattern: usesCompoundPressPattern ? "Close-Grip Press" : "Extension",
                fatigueCost: usesCompoundPressPattern ? 2 : 1
            ))
        }
        if targetsRearDelts || containsAny(combinedText, keywords: ["rear delt", "posterior delt", "reverse fly", "reverse pec deck", "face pull"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Rear Deltoids"], secondaryAreas: ["Upper Back"], movementPattern: "Rear Delt", fatigueCost: 1))
        }
        if targetsLateralDelts || containsAny(combinedText, keywords: ["lateral raise", "lateral delt", "side delt"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Lateral Deltoids"], secondaryAreas: [], movementPattern: "Lateral Raise", fatigueCost: 1))
        }
        if targetsAnteriorDelts || (targetsShoulders && containsAny(nameText, keywords: ["press", "arnold"])) || containsAny(nameText, keywords: ["shoulder press", "overhead press", "arnold press"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Anterior Deltoids"], secondaryAreas: ["Triceps"], movementPattern: "Vertical Press", fatigueCost: 2))
        }
        if containsAny(combinedText, keywords: ["shoulder", "delt", "deltoid"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Shoulders"], secondaryAreas: ["Triceps"], movementPattern: "Shoulder", fatigueCost: 1))
        }
        if targetsUpperBack || containsPluralTolerantPriorityPhrase(in: combinedText, keywords: ["row", "chest supported", "upper back", "mid back", "machine row", "t bar row"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Upper Back"], secondaryAreas: ["Lats", "Biceps"], movementPattern: "Row", fatigueCost: 2))
        }
        if targetsLats || containsPriorityPhrase(in: combinedText, keywords: ["lats", "lat", "latissimus dorsi", "pullup", "pull up", "chinup", "chin up", "pulldown", "straight arm pulldown"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Lats"], secondaryAreas: ["Biceps"], movementPattern: "Vertical Pull", fatigueCost: 2))
        }
        if targetsBack {
            let rowLikePattern = containsPluralTolerantPriorityPhrase(in: nameText, keywords: ["row", "chest supported", "machine row", "t bar row"])
            return Self.enrichedExerciseMetadata(ExerciseMetadata(
                canonicalName: exercise.exerciseName,
                primaryAreas: ["Back"],
                secondaryAreas: ["Lats", "Biceps"],
                movementPattern: rowLikePattern ? "Row" : "Pull",
                fatigueCost: 2
            ))
        }
        if targetsGlutes || containsAny(combinedText, keywords: ["glute", "hip thrust", "glute bridge"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Glutes"], secondaryAreas: ["Hamstrings"], movementPattern: "Glute", fatigueCost: 2))
        }
        if targetsHamstrings || containsAny(combinedText, keywords: ["hamstring", "leg curl", "rdl", "romanian deadlift", "stiff leg", "good morning", "hinge", "deadlift"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Hamstrings"], secondaryAreas: ["Glutes"], movementPattern: "Hinge", fatigueCost: 2))
        }
        if targetsQuads || containsAny(combinedText, keywords: ["quad", "squat", "leg press", "split squat", "lunge", "leg extension", "step up", "hack squat"]) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Quads"], secondaryAreas: ["Glutes"], movementPattern: "Squat", fatigueCost: 2))
        }

        let hasChestPattern = containsAny(combinedText, keywords: ["chest", "pec", "bench", "fly", "dip"])
        let hasPressPattern = containsAny(nameText, keywords: ["press"])
        let isShoulderPressPattern = containsAny(nameText, keywords: ["shoulder press", "overhead press", "arnold press"])
        let isLowerBodyPressPattern = containsAny(nameText, keywords: ["leg press"])
        let isArmPressPattern = containsAny(nameText, keywords: ["pressdown", "jm press"])
        let isUpperChestPattern = targetsUpperChest || (
            containsAny(nameText, keywords: ["incline"])
                && containsAny(nameText, keywords: ["press", "fly"])
                && !containsAny(nameText, keywords: ["curl", "row"])
        )

        if isUpperChestPattern {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Upper Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Incline Press", fatigueCost: 2))
        }
        if targetsChest || hasChestPattern || (hasPressPattern && !isShoulderPressPattern && !isLowerBodyPressPattern && !isArmPressPattern && !targetsShoulders) {
            return Self.enrichedExerciseMetadata(ExerciseMetadata(canonicalName: exercise.exerciseName, primaryAreas: ["Chest"], secondaryAreas: ["Triceps", "Anterior Deltoids"], movementPattern: "Press", fatigueCost: 2))
        }

        return Self.enrichedExerciseMetadata(ExerciseMetadata(
            canonicalName: exercise.exerciseName,
            primaryAreas: [exercise.muscleTarget.trimmedOr(default: "Primary Target")],
            secondaryAreas: [],
            movementPattern: "Unknown",
            fatigueCost: 1
        ))
    }

    static func enrichedExerciseMetadata(_ metadata: ExerciseMetadata) -> ExerciseMetadata {
        func normalized(_ text: String) -> String {
            text
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .lowercased()
                .replacingOccurrences(of: "-", with: " ")
        }

        func containsAnyKeyword(_ text: String, keywords: [String]) -> Bool {
            keywords.contains { text.contains($0) }
        }

        let name = normalizedExerciseNameKey(metadata.canonicalName)
        let pattern = normalized(metadata.movementPattern)
        let primary = Set(metadata.primaryAreas.map(normalized))

        var equipment = metadata.equipment
        var exerciseClass = metadata.exerciseClass
        var systemicFatigue = metadata.systemicFatigue
        var stabilityDemand = metadata.stabilityDemand
        var shoulderRisk = metadata.shoulderRisk
        var preferredContexts = Set(metadata.preferredContexts)
        var avoidContexts = Set(metadata.avoidContexts)

        if name.contains("cable") || pattern.contains("pressdown") || pattern.contains("pullover") {
            equipment = "Cable"
        } else if name.contains("machine") || name.contains("pec deck") || name.contains("hack squat") {
            equipment = "Machine"
        } else if name.contains("barbell") || name.contains("ez-bar") || name.contains("smith") || name.contains("trap bar") {
            equipment = "Barbell"
        } else if name.contains("dumbbell") || name.contains("arnold") {
            equipment = "Dumbbell"
        } else if name.contains("band") {
            equipment = "Band"
        } else if name.contains("pull-up") || name.contains("dip") || name.contains("ab wheel") {
            equipment = "Bodyweight"
        }

        switch metadata.fatigueCost {
        case 3:
            exerciseClass = "Heavy Compound"
            systemicFatigue = max(systemicFatigue, 3)
            stabilityDemand = max(stabilityDemand, equipment == "Machine" ? 2 : 3)
        case 2:
            exerciseClass = pattern.contains("press") || pattern.contains("row") || pattern.contains("pull") || pattern.contains("squat") || pattern.contains("hinge")
                ? "Hypertrophy Compound"
                : "Stable Accessory"
            systemicFatigue = max(systemicFatigue, 2)
            stabilityDemand = max(stabilityDemand, equipment == "Machine" || equipment == "Cable" ? 1 : 2)
        default:
            exerciseClass = containsAnyKeyword(pattern, keywords: ["scapular", "face pull", "anti rotation", "anti extension", "core"])
                ? "Prehab"
                : "Isolation"
            systemicFatigue = max(systemicFatigue, 1)
            stabilityDemand = max(stabilityDemand, equipment == "Cable" || equipment == "Machine" ? 1 : 2)
        }

        if primary.contains(normalized("Upper Chest")) || primary.contains(normalized("Chest")) {
            preferredContexts.formUnion(["hypertrophy", "commercial_gym"])
            if equipment == "Cable" || equipment == "Machine" {
                preferredContexts.insert("shift_work_friendly")
            }
        }

        if primary.contains(normalized("Lateral Deltoids")) {
            preferredContexts.formUnion(["lateral_delt_priority", "physique", "low_systemic_fatigue"])
            if equipment == "Cable" || equipment == "Machine" {
                preferredContexts.formUnion(["shift_work_friendly", "shoulder_friendly"])
            }
        }

        if primary.contains(normalized("Rear Deltoids")) || pattern.contains("face pull") {
            preferredContexts.formUnion(["shoulder_friendly", "posture_support", "low_systemic_fatigue"])
        }

        if containsAnyKeyword(pattern, keywords: ["row", "vertical pull", "pullover"]) && (equipment == "Machine" || equipment == "Cable") {
            preferredContexts.insert("shift_work_friendly")
        }

        if containsAnyKeyword(pattern, keywords: ["squat", "hinge"]) && equipment != "Machine" {
            avoidContexts.insert("low_data_quality")
        }

        if containsAnyKeyword(name, keywords: ["close grip bench", "jm press", "dip", "arnold press", "shoulder press", "overhead press"]) {
            shoulderRisk = max(shoulderRisk, 3)
        }
        if containsAnyKeyword(name, keywords: ["upright row", "dip", "arnold press"]) {
            shoulderRisk = max(shoulderRisk, 4)
        }
        if pattern.contains("vertical press") {
            shoulderRisk = max(shoulderRisk, 3)
        }
        if containsAnyKeyword(name, keywords: ["cable lateral raise", "machine lateral raise", "reverse pec deck", "face pull", "chest supported row", "lat pulldown", "leg press", "hack squat", "seated leg curl", "cable triceps pressdown", "rope triceps pressdown", "machine incline press", "machine lat pulldown", "machine preacher curl", "machine crunch", "machine dip", "v bar pressdown", "behind the back cable", "bayesian cable curl", "cable pullover", "cable high row", "cable kickback", "pendulum squat", "leg press calf raise"]) {
            preferredContexts.formUnion(["shift_work_friendly", "low_data_quality"])
        }
        if containsAnyKeyword(name, keywords: ["close grip bench", "jm press", "dip"]) {
            avoidContexts.formUnion(["shoulder_risk", "arms_pump_day"])
        }
        if containsAnyKeyword(name, keywords: ["back squat", "front squat", "trap bar deadlift", "romanian deadlift"]) {
            if equipment != "Machine" {
                avoidContexts.insert("shift_work_friendly")
            }
        }
        if containsAnyKeyword(name, keywords: ["incline dumbbell press", "machine chest press", "landmine press", "incline smith machine press"]) {
            preferredContexts.formUnion(["hypertrophy", "shoulder_friendly"])
        }
        if containsAnyKeyword(name, keywords: ["landmine press"]) {
            shoulderRisk = min(shoulderRisk, 2)
            preferredContexts.insert("shoulder_risk")
        }
        if primary.contains(normalized("Anterior Deltoids")) && pattern.contains("vertical press") {
            avoidContexts.insert("shoulder_risk")
        }

        if primary.contains(normalized("Quads")) && (equipment == "Machine" || name.contains("leg press") || name.contains("hack squat")) {
            preferredContexts.insert("shift_work_friendly")
        }

        if equipment == "Cable" || equipment == "Machine" {
            stabilityDemand = min(stabilityDemand, 2)
        }

        return ExerciseMetadata(
            canonicalName: metadata.canonicalName,
            primaryAreas: metadata.primaryAreas,
            secondaryAreas: metadata.secondaryAreas,
            movementPattern: metadata.movementPattern,
            fatigueCost: metadata.fatigueCost,
            equipment: equipment,
            exerciseClass: exerciseClass,
            systemicFatigue: systemicFatigue,
            stabilityDemand: stabilityDemand,
            shoulderRisk: shoulderRisk,
            preferredContexts: Array(preferredContexts).sorted(),
            avoidContexts: Array(avoidContexts).sorted()
        )
    }

    func priorityAccessoryCatalog(for intent: MusclePriorityIntent) -> [(name: String, target: String)] {
        intent.accessoryCatalog
    }

    func priorityCoverageKeywords(for focusArea: String) -> [String] {
        let profile = priorityProfile(for: focusArea)
        let normalizedArea = normalizedPriorityText(focusArea)
        let profileKeywords = profile.coverageKeywords.map(normalizedPriorityText)
        let rawAreaTokens = normalizedArea
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !$0.isEmpty }
        let qualifierTokens: Set<String> = [
            "upper", "lower", "front", "rear", "anterior", "posterior", "lateral", "mid"
        ]
        let hasSpecificQualifier = rawAreaTokens.count > 1 && rawAreaTokens.contains(where: qualifierTokens.contains)
        let areaTokens = hasSpecificQualifier ? [String]() : rawAreaTokens

        return Array(Set(profileKeywords + areaTokens + [normalizedArea]))
    }

    /// Every area name the profile table can actually resolve, for prompts and error messages.
    var recognizedPriorityAreaLabels: [String] {
        priorityProfiles.map(\.label)
    }

    /// Whether `focusArea` resolves to a real profile instead of the synthesized generic one
    /// below.
    ///
    /// `priorityProfile(for:)` cannot fail — an unrecognized area silently produces a profile
    /// carrying the 8-movement `genericExerciseCatalog()` and every training style — so "did this
    /// resolve?" has to be a separate question from "give me a profile". The body-analysis AI
    /// writes `StructuredTrainingPriority.area` freely (the prompt constrains `preferredStyles`
    /// but never the area itself), which makes an unrecognized name a live possibility on every
    /// generation. It used to degrade exercise selection with nothing shown to the owner.
    ///
    /// This deliberately reuses the trigger-keyword match below rather than comparing labels, so
    /// the check and the lookup can never disagree about what counts as recognized.
    func isRecognizedPriorityArea(_ focusArea: String) -> Bool {
        let normalizedArea = normalizedPriorityText(focusArea)
        guard !normalizedArea.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return priorityProfiles.contains { profile in
            profile.triggerKeywords.contains { containsPriorityPhrase(in: normalizedArea, keywords: [$0]) }
        }
    }

    /// Whether an area string names several muscles at once, e.g. "Biceps and Triceps".
    ///
    /// `priorityProfile(for:)` can only return ONE profile, so every muscle after the winner is
    /// dropped with nothing surfaced — the same silent volume loss that the Arms/Biceps trigger
    /// separation removed, arriving by a different route. `isRecognizedPriorityArea` cannot catch
    /// it, because a compound string does resolve to a real profile.
    ///
    /// Deliberately syntactic. Asking "does this match more than one profile?" does not work:
    /// broad profiles legitimately overlap specific ones, so "Upper Chest" fires both Upper Chest
    /// and Chest, and "Lateral Deltoids" fires both Lateral Deltoids and Shoulders — correctly in
    /// both cases. A conjunction is the thing that actually distinguishes a compound request, and
    /// no name in `recognizedPriorityAreaLabels` contains one.
    func priorityAreaNamesMultipleMuscles(_ focusArea: String) -> Bool {
        let tokens = priorityTextTokens(focusArea)
        if tokens.contains("and") || tokens.contains("plus") { return true }
        return focusArea.contains(",") || focusArea.contains("&") || focusArea.contains("+")
    }

    func priorityProfile(for focusArea: String) -> PriorityFocusProfile {
        let normalizedArea = normalizedPriorityText(focusArea)
        // DECLARATION ORDER is the tie-break, and it has to be, because both specificity keys
        // genuinely tie for several real pairs in `priorityProfiles`: (1 token, 6 chars) for
        // Biceps / Glutes / Calves, (1, 8) for Obliques / Arms, and (2, 16) for Lats / Lateral
        // Deltoids. This comparator decides profile IDENTITY — the winner supplies
        // `preferredStyles`, `accessoryCatalog` and the canonical area name — so a compound
        // request like "Lats and Lateral Deltoids" needs a winner that is written down.
        //
        // Swift's sort is not stable, so relying on it was resting on an implementation detail.
        // But the fix must PRESERVE the order that detail was producing, not pick a new one:
        // sorting ties alphabetically instead would have handed those three pairs to the other
        // profile and quietly re-pointed a back request at the shoulders. Catalogue position is
        // the same tie-break `metadataFocusExerciseCatalog` and `weekDiff` already use, and it
        // is reviewable — reorder the table and you have changed the precedence on purpose.
        if let matchedProfile = priorityProfiles
            .enumerated()
            .sorted(by: { lhs, rhs in
                let lhsRank = priorityProfileSpecificityRank(lhs.element)
                let rhsRank = priorityProfileSpecificityRank(rhs.element)
                if lhsRank.tokens != rhsRank.tokens { return lhsRank.tokens > rhsRank.tokens }
                if lhsRank.length != rhsRank.length { return lhsRank.length > rhsRank.length }
                return lhs.offset < rhs.offset
            })
            .first(where: { profile in
                profile.element.triggerKeywords.contains(where: { containsPriorityPhrase(in: normalizedArea, keywords: [$0]) })
            }) {
            return matchedProfile.element
        }

        return PriorityFocusProfile(
            label: focusArea,
            triggerKeywords: [focusArea],
            coverageKeywords: [focusArea],
            preferredStyles: ["Upper", "Push", "Pull", "Legs", "Arms", "Lower"],
            accessoryCatalog: genericExerciseCatalog()
        )
    }

    var priorityProfiles: [PriorityFocusProfile] {
        [
            PriorityFocusProfile(
                label: "Biceps",
                triggerKeywords: ["bicep", "biceps"],
                coverageKeywords: ["bicep", "biceps", "curl", "preacher curl", "incline curl", "cable curl"],
                preferredStyles: ["Arms", "Pull", "Upper"],
                accessoryCatalog: [
                    ("EZ-Bar Curl", "Biceps"),
                    ("Incline Dumbbell Curl", "Biceps"),
                    ("Dumbbell Spider Curl", "Biceps"),
                    ("Bayesian Cable Curl", "Biceps"),
                    ("Dumbbell Concentration Curl", "Biceps"),
                    ("Machine Preacher Curl", "Biceps")
                ]
            ),
            PriorityFocusProfile(
                label: "Triceps",
                triggerKeywords: ["tricep", "triceps"],
                coverageKeywords: ["tricep", "triceps", "pressdown", "triceps extension", "skull crusher", "close-grip", "jm press"],
                preferredStyles: ["Arms", "Push", "Upper"],
                accessoryCatalog: [
                    ("Rope Triceps Pressdown", "Triceps"),
                    ("Overhead Cable Triceps Extension", "Triceps"),
                    ("V-Bar Pressdown", "Triceps"),
                    ("Cable Kickback", "Triceps"),
                    ("Dumbbell Overhead Triceps Extension", "Triceps")
                ]
            ),
            PriorityFocusProfile(
                label: "Lats",
                triggerKeywords: ["lat", "lats", "latissimus dorsi", "latissimus"],
                coverageKeywords: ["lat", "lats", "latissimus dorsi", "lat pulldown", "pull-up", "pull up", "straight-arm pulldown", "single-arm row"],
                preferredStyles: ["Pull", "Upper"],
                accessoryCatalog: [
                    ("Lat Pulldown", "Lats"),
                    ("Straight-Arm Pulldown", "Lats"),
                    ("Neutral-Grip Lat Pulldown", "Lats"),
                    ("Cable Pullover", "Lats"),
                    ("Machine Lat Pulldown", "Lats")
                ]
            ),
            PriorityFocusProfile(
                label: "Upper Back",
                triggerKeywords: ["upper back", "mid back", "scap"],
                coverageKeywords: ["upper back", "mid back", "row", "chest-supported row", "machine row", "t-bar row", "face pull"],
                preferredStyles: ["Pull", "Upper"],
                accessoryCatalog: [
                    ("Chest-Supported Row", "Upper Back"),
                    ("Machine Row", "Mid Back"),
                    ("Cable High Row", "Upper Back"),
                    ("Barbell Bent-Over Row", "Upper Back"),
                    ("Landmine Meadows Row", "Upper Back")
                ]
            ),
            PriorityFocusProfile(
                label: "Lower Abs",
                triggerKeywords: ["lower abs"],
                coverageKeywords: ["lower abs", "leg raise", "knee raise", "reverse crunch"],
                preferredStyles: ["Legs", "Lower", "Upper"],
                accessoryCatalog: [
                    ("Hanging Knee Raise", "Lower Abs"),
                    ("Cable Crunch", "Abs")
                ]
            ),
            PriorityFocusProfile(
                label: "Obliques",
                triggerKeywords: ["oblique", "obliques"],
                coverageKeywords: ["oblique", "obliques", "pallof", "side plank", "woodchop"],
                preferredStyles: ["Legs", "Lower", "Upper"],
                accessoryCatalog: [
                    ("Cable Pallof Press", "Obliques"),
                    ("Ab Wheel Rollout", "Anterior Core")
                ]
            ),
            PriorityFocusProfile(
                label: "Anterior Core",
                triggerKeywords: ["anterior core"],
                coverageKeywords: ["anterior core", "ab wheel", "rollout", "plank", "dead bug"],
                preferredStyles: ["Legs", "Lower", "Upper"],
                accessoryCatalog: [
                    ("Ab Wheel Rollout", "Anterior Core"),
                    ("Cable Pallof Press", "Obliques")
                ]
            ),
            PriorityFocusProfile(
                label: "Lateral Deltoids",
                triggerKeywords: ["lateral deltoids", "lateral delt", "side delt"],
                coverageKeywords: ["lateral deltoids", "lateral delt", "side delt", "lateral raise", "cable lateral raise", "machine lateral raise", "dumbbell lateral raise"],
                preferredStyles: ["Push", "Upper", "Arms"],
                accessoryCatalog: [
                    ("Cable Lateral Raise", "Lateral Deltoids"),
                    ("Machine Lateral Raise", "Lateral Deltoids"),
                    ("Dumbbell Lateral Raise", "Lateral Deltoids"),
                    ("Behind-the-Back Cable Lateral Raise", "Lateral Deltoids"),
                    ("Leaning Dumbbell Lateral Raise", "Lateral Deltoids"),
                    ("Lying Incline Dumbbell Lateral Raise", "Lateral Deltoids")
                ]
            ),
            PriorityFocusProfile(
                label: "Posterior Deltoids",
                // "rear deltoids" is the spelling the exercise catalogs use for this muscle
                // target, and it matched NONE of the old triggers. It must stay listed here so
                // this two-token profile out-ranks the broader Shoulders profile in the
                // specificity sort — otherwise a rear-delt priority resolves to Shoulders,
                // whose preferredStyles omit Pull, and loses the very days it belongs on.
                triggerKeywords: ["posterior deltoids", "posterior delt", "rear deltoids", "rear delts", "rear delt"],
                coverageKeywords: ["posterior deltoids", "posterior delt", "rear deltoids", "rear delts", "rear delt", "reverse pec deck", "reverse fly", "face pull"],
                preferredStyles: ["Pull", "Upper"],
                accessoryCatalog: [
                    ("Reverse Pec Deck", "Rear Deltoids"),
                    ("Cable Rear Delt Fly", "Rear Deltoids"),
                    ("Chest-Supported Rear Delt Row", "Rear Deltoids"),
                    ("Prone Incline Dumbbell Rear Delt Raise", "Rear Deltoids"),
                    ("Reverse Cable Crossover", "Rear Deltoids"),
                    ("Dumbbell Rear Delt Fly", "Rear Deltoids")
                ]
            ),
            PriorityFocusProfile(
                label: "Anterior Deltoids",
                triggerKeywords: ["anterior deltoids", "anterior delt", "front delts", "front delt"],
                coverageKeywords: ["anterior deltoids", "anterior delt", "front delts", "front delt", "shoulder press", "overhead press"],
                preferredStyles: ["Push", "Upper"],
                accessoryCatalog: [
                    ("Seated Dumbbell Shoulder Press", "Anterior Deltoids"),
                    ("Machine Shoulder Press", "Anterior Deltoids")
                ]
            ),
            PriorityFocusProfile(
                label: "Upper Chest",
                triggerKeywords: ["upper chest", "clavicular"],
                coverageKeywords: ["upper chest", "clavicular", "incline press", "incline dumbbell press", "incline barbell press", "low incline", "incline fly"],
                preferredStyles: ["Push", "Upper"],
                accessoryCatalog: [
                    ("Incline Dumbbell Press", "Upper Chest"),
                    ("Incline Barbell Press", "Upper Chest"),
                    ("Low-Incline Cable Fly", "Upper Chest"),
                    ("Machine Incline Press", "Upper Chest"),
                    ("Low-Incline Dumbbell Fly", "Upper Chest"),
                    ("Incline Smith Machine Press", "Upper Chest")
                ]
            ),
            PriorityFocusProfile(
                label: "Chest",
                triggerKeywords: ["chest", "pec"],
                coverageKeywords: ["chest", "pec", "bench press", "chest press", "incline press", "fly", "dip"],
                preferredStyles: ["Push", "Upper"],
                accessoryCatalog: [
                    ("Machine Chest Press", "Chest"),
                    ("Cable Fly", "Chest"),
                    ("Dumbbell Bench Press", "Chest"),
                    ("Flat Dumbbell Fly", "Chest"),
                    ("Pec Deck", "Chest")
                ]
            ),
            PriorityFocusProfile(
                label: "Shoulders",
                // Plurals are REQUIRED, not decoration. `containsPriorityPhrase` compares whole
                // tokens, so "shoulder" does not match the area string "Shoulders" — and the
                // body analysis names priorities in the plural. Without these the profile never
                // matched its own muscle: "Shoulders" fell through to the generic default whose
                // preferredStyles is all six styles, which is how a Lower day could end up
                // labelled "focus: Shoulders" with a lateral raise appended to it.
                triggerKeywords: ["shoulder", "shoulders", "delt", "delts", "deltoid", "deltoids"],
                coverageKeywords: ["shoulder", "delt", "deltoid", "lateral raise", "rear delt", "shoulder press", "face pull"],
                preferredStyles: ["Push", "Upper", "Arms"],
                accessoryCatalog: [
                    ("Cable Lateral Raise", "Lateral Deltoids"),
                    ("Reverse Pec Deck", "Rear Deltoids")
                ]
            ),
            PriorityFocusProfile(
                label: "Back",
                triggerKeywords: ["back", "lat", "lats"],
                coverageKeywords: ["back", "lat", "lats", "row", "pulldown", "pull-up", "upper back", "mid back"],
                preferredStyles: ["Pull", "Upper"],
                accessoryCatalog: [
                    ("Chest-Supported Row", "Upper Back"),
                    ("Lat Pulldown", "Lats")
                ]
            ),
            PriorityFocusProfile(
                label: "Arms",
                // Same whole-token rule as Shoulders above: "arm" never matched "Arms".
                //
                // Sub-muscle names are deliberately NOT triggers here, only coverage. A trigger
                // decides *identity* — which profile a requested area IS — while coverage decides
                // what counts as training it. Listing "biceps" as an Arms trigger made both true
                // at once, and `priorityProfileSpecificitySort` handed the tie to Arms because its
                // longest keyword ("forearms", 8) beats "biceps" (6) and "triceps" (7). The Biceps
                // and Triceps profiles below were therefore unreachable code, and worse: a request
                // for Biceps AND a request for Triceps both canonicalized to "Arms", so
                // `mergedPriorityIntents` keyed them the same and folded two priorities into one
                // with `max()` (not sum) of their set targets — roughly half the intended arm
                // volume, silently. A curl still *covers* arms; asking for biceps is not asking
                // for arms. Same reasoning removes "oblique" from Core/Abs below.
                //
                // Known edge: a single compound area string ("Biceps and Triceps") now resolves to
                // Triceps rather than Arms, dropping the other muscle. That is not silent —
                // `priorityAreaNamesMultipleMuscles` makes BodyAnalysisValidator warn and name the
                // muscle that actually won — but it is still a real loss, so the analysis prompt
                // also tells the model to name one muscle per priority.
                triggerKeywords: ["arm", "arms", "forearm", "forearms"],
                coverageKeywords: ["arm", "bicep", "tricep", "triceps", "biceps", "curl", "pressdown", "triceps extension", "skull crusher", "close-grip", "hammer curl", "forearm", "brachialis"],
                preferredStyles: ["Arms", "Upper", "Push", "Pull"],
                accessoryCatalog: [
                    ("Incline Dumbbell Curl", "Biceps"),
                    ("Overhead Cable Triceps Extension", "Triceps")
                ]
            ),
            PriorityFocusProfile(
                label: "Core/Abs",
                // "oblique" is coverage, not identity — see the Arms note above. It previously
                // shadowed the dedicated Obliques profile for the singular form only, so
                // "Obliques" and "Oblique" resolved to two different profiles.
                triggerKeywords: ["core", "abs", "abdominal", "serratus", "midsection", "rectus"],
                coverageKeywords: ["core", "abs", "abdominal", "oblique", "serratus", "crunch", "plank", "pallof", "rollout", "leg raise", "knee raise"],
                preferredStyles: ["Legs", "Lower", "Upper"],
                accessoryCatalog: coreExerciseCatalog()
            ),
            PriorityFocusProfile(
                label: "Glutes",
                triggerKeywords: ["glute", "glutes"],
                coverageKeywords: ["glute", "hip thrust", "split squat", "rdl", "romanian deadlift", "hinge"],
                preferredStyles: ["Lower", "Legs"],
                accessoryCatalog: [
                    ("Barbell Hip Thrust", "Glutes"),
                    ("Dumbbell Bulgarian Split Squat", "Quads/Glutes"),
                    ("Cable Glute Kickback", "Glutes"),
                    ("Single-Leg Hip Thrust", "Glutes"),
                    ("Dumbbell Reverse Lunge", "Glutes"),
                    ("45-Degree Back Extension", "Glutes")
                ]
            ),
            PriorityFocusProfile(
                label: "Quads",
                triggerKeywords: ["quad", "quads"],
                coverageKeywords: ["quad", "quads", "squat", "leg press", "leg extension", "hack squat"],
                preferredStyles: ["Lower", "Legs"],
                accessoryCatalog: [
                    ("Front Squat", "Quads"),
                    ("Machine Leg Extension", "Quads"),
                    ("Pendulum Squat", "Quads"),
                    ("Belt Squat", "Quads"),
                    ("Hack Squat", "Quads")
                ]
            ),
            PriorityFocusProfile(
                label: "Hamstrings",
                triggerKeywords: ["hamstring", "hamstrings"],
                coverageKeywords: ["hamstring", "hamstrings", "rdl", "romanian deadlift", "leg curl", "hinge"],
                preferredStyles: ["Lower", "Legs"],
                accessoryCatalog: [
                    ("Barbell Romanian Deadlift", "Hamstrings"),
                    ("Seated Leg Curl", "Hamstrings"),
                    ("Nordic Hamstring Curl", "Hamstrings"),
                    ("Lying Leg Curl", "Hamstrings"),
                    ("Barbell Stiff-Leg Deadlift", "Hamstrings")
                ]
            ),
            PriorityFocusProfile(
                label: "Calves",
                triggerKeywords: ["calf", "calves"],
                coverageKeywords: ["calf", "calves", "calf raise"],
                preferredStyles: ["Lower", "Legs"],
                accessoryCatalog: [
                    ("Standing Calf Raise", "Calves"),
                    ("Seated Calf Raise", "Calves")
                ]
            )
        ]
    }

    func normalizedPriorityText(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
    }

    func priorityTextTokens(_ text: String) -> [String] {
        normalizedPriorityText(text)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    func containsPriorityPhrase(in text: String, keywords: [String]) -> Bool {
        let haystackTokens = priorityTextTokens(text)

        return keywords.contains { keyword in
            let needleTokens = priorityTextTokens(keyword)
            guard !needleTokens.isEmpty, needleTokens.count <= haystackTokens.count else {
                return false
            }

            for startIndex in 0...(haystackTokens.count - needleTokens.count) {
                let slice = Array(haystackTokens[startIndex..<(startIndex + needleTokens.count)])
                if slice == needleTokens {
                    return true
                }
            }

            return false
        }
    }

    /// `containsPriorityPhrase`, but tolerant of the plural a person actually writes.
    ///
    /// Whole TOKENS, never raw substrings, and that is the whole reason this exists. The shoulder
    /// rules match lifting phrases against free prose an analysis model wrote about a joint, and
    /// several of those phrases are three letters long. `"narrowing of the subacromial space"` —
    /// ordinary impingement language — contains the substring "row", so a plain `contains` read it
    /// as a report naming the row. That is not a harmless extra bit of caution: the same phrase
    /// list decides whether a report named ANY movement, so one accidental hit switches OFF the
    /// general fallback and narrows every shoulder rule onto rows while clearing every press.
    ///
    /// The plural allowance is on the LAST token only, because that is where English puts it:
    /// "dips", "pulldowns", "face pulls", "lateral raises", "presses". `containsPriorityPhrase`
    /// demands exact tokens and would miss every one of them, which is why the shoulder rules
    /// cannot simply call it.
    func containsPluralTolerantPriorityPhrase(in text: String, keywords: [String]) -> Bool {
        let haystackTokens = priorityTextTokens(text)

        return keywords.contains { keyword in
            let needleTokens = priorityTextTokens(keyword)
            guard !needleTokens.isEmpty, needleTokens.count <= haystackTokens.count else {
                return false
            }

            let lastNeedleIndex = needleTokens.count - 1
            for startIndex in 0...(haystackTokens.count - needleTokens.count) {
                var matched = true
                for offset in needleTokens.indices {
                    let candidate = haystackTokens[startIndex + offset]
                    let wanted = needleTokens[offset]
                    if candidate == wanted { continue }
                    if offset == lastNeedleIndex,
                       candidate == wanted + "s" || candidate == wanted + "es" {
                        continue
                    }
                    matched = false
                    break
                }
                if matched { return true }
            }

            return false
        }
    }

    /// How specific a profile's trigger list is: most tokens first, then longest keyword.
    ///
    /// Split out from the comparator so the ordering key and the TIE-BREAK can be reasoned
    /// about separately — see `priorityProfile(for:)`, which supplies the tie-break.
    func priorityProfileSpecificityRank(_ profile: PriorityFocusProfile) -> (tokens: Int, length: Int) {
        (
            tokens: profile.triggerKeywords.map { priorityTextTokens($0).count }.max() ?? 0,
            length: profile.triggerKeywords.map(\.count).max() ?? 0
        )
    }

    func priorityProfileSpecificitySort(_ lhs: PriorityFocusProfile, _ rhs: PriorityFocusProfile) -> Bool {
        let lhsRank = priorityProfileSpecificityRank(lhs)
        let rhsRank = priorityProfileSpecificityRank(rhs)
        if lhsRank.tokens != rhsRank.tokens {
            return lhsRank.tokens > rhsRank.tokens
        }
        return lhsRank.length > rhsRank.length
    }

    func exerciseMatchesTrainingIntent(name: String, target: String, intent: MusclePriorityIntent) -> Bool {
        let combined = normalizedPriorityText("\(name) \(target)")
        if containsPriorityPhrase(in: combined, keywords: intent.coverageKeywords) {
            return true
        }
        let aliases = Set(stimulusAreaAliases(for: intent.area))
        let metadata = exerciseMetadata(forExerciseName: name, muscleTarget: target)
        return !aliases.isDisjoint(with: Set(metadata.primaryAreas))
    }

    func exerciseMatchesDayStyle(_ exercise: WorkoutExerciseResponse, style: String) -> Bool {
        let exerciseText = "\(exercise.exerciseName) \(exercise.muscleTarget)".lowercased()
        let forbidden = forbiddenKeywords(for: style)
        if forbidden.contains(where: { (keyword: String) -> Bool in exerciseText.contains(keyword) }) {
            return false
        }

        let preferred = preferredKeywords(for: style)
        if preferred.isEmpty {
            return true
        }
        return preferred.contains(where: { (keyword: String) -> Bool in exerciseText.contains(keyword) })
    }

    func preferredKeywords(for style: String) -> [String] {
        switch style.lowercased() {
        case "arms":
            return ["bicep", "tricep", "arm", "curl", "extension", "pressdown", "brachialis", "close-grip", "skull crusher"]
        case "legs", "lower":
            return ["quad", "hamstring", "glute", "calf", "squat", "deadlift", "lunge", "leg press", "hip thrust", "core", "abs", "oblique"]
        case "push":
            return ["chest", "shoulder", "tricep", "press", "fly", "dip", "lateral raise"]
        case "pull":
            return ["back", "lat", "row", "pulldown", "rear delt", "bicep", "brachialis", "face pull"]
        case "upper":
            return ["chest", "back", "lat", "shoulder", "delt", "rear delt", "tricep", "bicep", "row", "press", "pulldown", "lateral raise", "face pull", "core", "abs", "oblique"]
        default:
            return []
        }
    }

    /// NOTE ON MATCHING: these are raw substring tests against "<name> <muscleTarget>" lowercased,
    /// so a keyword can match inside a longer word. "back" matches "kick*back*", which is how a
    /// `Cable Glute Kickback` passed as legitimate Upper-day work — it hit the "back" PREFERRED
    /// keyword and nothing in the forbidden list stopped it.
    ///
    /// An earlier version of this note said forbidding glute wording "closes that hole for the
    /// case that can actually reach a menu". It did not. Replaying every catalogue entry through
    /// this matcher found eleven wrong pairings still live, and the biggest was not the kickback
    /// at all: "lat" matches inside "*lat*eral raise", so SIX lateral-raise variants qualified as
    /// Pull-day work. Also live were `Cable Kickback` (Triceps) on Pull via "kick*back*",
    /// `Flat Dumbbell Fly` (Chest) on Pull via "f*lat*", `Straight-Arm Pulldown` (Lats) and
    /// `Dumbbell Farmer's Walk` (Anterior Core) on Arms via "*arm*", and `Nordic Hamstring Curl`
    /// on Arms via "curl". None of those qualify for that day for any training reason — only on
    /// letters sitting inside another word.
    ///
    /// The entries added below kill exactly those eleven and nothing else: replayed over the
    /// whole catalogue, no other pairing changes and no exercise is left matching no style.
    ///
    /// The general substring weakness is still untouched on purpose: widening this to
    /// word-boundary matching moves every selection in the app and is not a change to make while
    /// fixing something else. Note it would not even fix all of these — `priorityTextTokens`
    /// splits on the hyphen, so "arm" is a whole token of "Straight-Arm Pulldown" and that case
    /// would survive. Treat this list as the place to kill a proven wrong pairing, and re-run the
    /// replay before trusting a claim that a hole is closed.
    func forbiddenKeywords(for style: String) -> [String] {
        switch style.lowercased() {
        case "arms":
            // "pulldown", "farmer" and "hamstring" are here because the PREFERRED keyword "arm"
            // matches inside "straight-*arm*" and "f*arm*er's", and "curl" matches a hamstring
            // curl. No arm session wants a lat pulldown, a loaded carry, or a leg curl.
            return ["squat", "deadlift", "lunge", "leg press", "leg extension", "leg curl", "calf raise", "hip thrust", "glute", "lat pulldown", "pulldown", "farmer", "hamstring", "pull-up", "pull up", "row", "rear delt row"]
        case "legs", "lower":
            return ["bench", "chest press", "row", "pulldown", "pull-up", "triceps", "biceps", "lateral raise", "shoulder press"]
        case "push":
            return ["squat", "deadlift", "lunge", "leg press", "leg extension", "leg curl", "calf raise", "glute"]
        case "pull":
            // "lateral raise", "kickback" and "flat" are here because the PREFERRED keyword
            // "lat" matches inside "*lat*eral" and "f*lat*", and "back" matches inside
            // "kick*back*". A lateral raise, a triceps kickback and a flat fly are all pushing
            // or shoulder work; none of them is a pulling movement. Lateral raises keep their
            // legitimate home on Push and Upper, which list them explicitly.
            return ["squat", "deadlift", "lunge", "leg press", "leg extension", "leg curl", "calf raise", "glute", "bench press", "lateral raise", "kickback", "flat"]
        case "upper":
            return ["squat", "leg press", "leg extension", "leg curl", "walking lunge", "calf raise", "hip thrust", "glute"]
        default:
            return []
        }
    }

    func polishedTrainingDayNotes(
        rawNotes: String,
        dayStyle: String?,
        weekNumber: Int,
        exercises: [WorkoutExerciseResponse]
    ) -> String {
        let trimmed = rawNotes.trimmingCharacters(in: .whitespacesAndNewlines)

        // Trust the AI. Only synthesize a fallback when the model truly gave us nothing
        // usable (empty or a handful of words). Never overwrite real coaching content just
        // because it didn't contain certain keywords.
        if isEmptyOrTooShortSessionNote(trimmed) {
            let style = dayStyle ?? "Training"
            let primaryLift = exercises.first?.exerciseName ?? "first compound movement"
            let warmup = warmupCue(for: style, primaryLift: primaryLift)
            let mobility = mobilityCue(for: style)
            let phase = phaseSentence(for: weekNumber)
            return evidenceTunedCoachingLanguage(
                "\(style) session. \(phase) Warm-up: \(warmup) Mobility/activation: \(mobility)"
            )
        }

        return evidenceTunedCoachingLanguage(trimmed)
    }

    /// Only true when the note is genuinely missing content — empty, or so short it can't
    /// carry the intent + warm-up guidance we need. Does NOT keyword-sniff.
    func isEmptyOrTooShortSessionNote(_ notes: String) -> Bool {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let wordCount = trimmed.split { $0.isWhitespace || $0.isNewline }.count
        return wordCount < 6
    }

    func isGenericSessionNote(_ notes: String, exercises: [WorkoutExerciseResponse]) -> Bool {
        let lowered = notes.lowercased()
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        if isEmptyOrTooShortSessionNote(trimmed) { return false }

        if !lowered.contains("warm-up:") && !lowered.contains("warm up:") {
            return true
        }

        let genericPhrases = [
            "progressive overload session",
            "training session. warm-up:",
            "standard hypertrophy",
            "follow the plan",
            "stick to the program"
        ]
        if genericPhrases.contains(where: { lowered.contains($0) }) {
            return true
        }

        if let warmupStart = lowered.range(of: "warm-up:")?.upperBound ?? lowered.range(of: "warm up:")?.upperBound {
            let warmupText = String(lowered[warmupStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let warmupLine = warmupText.components(separatedBy: "\n").first ?? warmupText

            let specificIndicators = [
                "band", "stretch", "rotation", "activation", "pull-apart", "ramp set",
                "hip", "shoulder", "thoracic", "ankle", "glute", "scap", "bridge",
                "face pull", "lat stretch", "pec stretch", "external rotation"
            ]
            let hasSpecific = specificIndicators.contains { warmupLine.contains($0) }

            if !hasSpecific && warmupLine.count < 80 {
                return true
            }
        }

        return false
    }

    func warmupCue(for style: String, primaryLift: String) -> String {
        switch style.lowercased() {
        case "legs", "lower":
            return "5-7 min bike, then 2-3 ramp sets into \(primaryLift) with progressive loading."
        case "arms":
            return "3-5 min light cardio, then elbow and shoulder prep plus 2 ramp sets for \(primaryLift)."
        case "push":
            return "Band shoulder prep, thoracic extension work, then 2-3 ramp sets into \(primaryLift)."
        case "pull":
            return "Scapular pull activation, lat engagement drills, then 2-3 ramp sets for \(primaryLift)."
        case "upper":
            return "5 min incline walk, shoulder/scap prep, then 2-3 progressive ramp sets into \(primaryLift)."
        default:
            return "5 min light cardio and 2-3 progressive ramp sets into \(primaryLift)."
        }
    }

    func mobilityCue(for style: String) -> String {
        switch style.lowercased() {
        case "legs", "lower":
            return "ankle dorsiflexion drills, hip flexor stretch, and adductor rock-backs between early sets."
        case "arms":
            return "wrist flexor/extensor mobility and light band triceps/biceps activation."
        case "push":
            return "pec minor stretch, band external rotations, and serratus activation before pressing."
        case "pull":
            return "thoracic extension work, lat stretch, and band pull-aparts for scapular control."
        case "upper":
            return "thoracic mobility plus shoulder internal/external rotation prep between warm-up sets."
        default:
            return "dynamic mobility for the primary joints, then activation for the target muscle groups."
        }
    }

    func phaseSentence(for weekNumber: Int) -> String {
        switch weekNumber {
        case 2:
            return "Volume build: add quality work while keeping reps clean."
        case 3:
            return "Peak stress week: push top sets hard without sacrificing position."
        case 4:
            return "Deload emphasis: reduce fatigue and sharpen execution."
        default:
            return "Baseline week: establish repeatable technique and progression anchors."
        }
    }

}
