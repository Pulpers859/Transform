import Foundation
import SwiftData

/// A replacement is new remaining work, never a rename of recorded work. Catalog matching
/// preserves programming intent; it is not a claim that an alternative is pain-free.
enum ExerciseReplacement {
    enum Failure: LocalizedError {
        case unavailableSession, alreadyReplaced, noRemainingSets, ineligibleCandidate, unsavedChanges, incompleteHistory, preferenceUnavailable

        nonisolated var errorDescription: String? {
            switch self {
            case .unavailableSession: return "This session is finished or unavailable."
            case .alreadyReplaced: return "This exercise has already been replaced."
            case .noRemainingSets: return "There are no remaining sets to replace."
            case .ineligibleCandidate: return "This replacement is no longer available. Choose another exercise."
            case .unsavedChanges: return "Save your current changes before replacing this exercise."
            case .incompleteHistory: return "Can't switch back: this exercise's set log has gaps. Nothing was changed."
            case .preferenceUnavailable: return "This exercise works for today only. Turn off Prefer this in future workouts to continue."
            }
        }
    }

    /// Only explicit catalog entries/aliases qualify; inferred metadata is too permissive
    /// for a user-facing assertion that two movements fill the same slot.
    private static func metadata(_ name: String) -> ClaudeService.ExerciseMetadata? {
        let service = ClaudeService.shared
        let key = service.normalizeExerciseName(name)
        let resolved = ClaudeService.exerciseNameAliasCache[key].map(service.normalizeExerciseName) ?? key
        return service.exerciseMetadataCatalog[resolved]
    }

    static func compatible(originalName: String, candidateName: String) -> Bool {
        compatible(originalName: originalName, candidateName: candidateName, returning: false)
    }

    /// `live` is the in-session picker: `liveBlockers` decides it. Otherwise this is the strict
    /// rule the planner uses for future preferences: identical primary areas, the same movement
    /// family, class and procedural role, and never harder.
    private static func compatible(originalName: String, candidateName: String, returning: Bool, live: Bool = false) -> Bool {
        guard let original = metadata(originalName), let candidate = metadata(candidateName),
              ExerciseWeightEntry.canonicalLookupKey(original.canonicalName)
                != ExerciseWeightEntry.canonicalLookupKey(candidate.canonicalName) else { return false }
        if live { return liveBlockers(original, candidate, returning: returning).isEmpty }
        let service = ClaudeService.shared
        return Set(original.primaryAreas) == Set(candidate.primaryAreas)
            && sameMovementFamily(original, candidate)
            && original.exerciseClass == candidate.exerciseClass
            && service.proceduralExerciseRole(for: original.canonicalName,
                                              muscleTarget: original.primaryAreas.joined(separator: ", "))
                == service.proceduralExerciseRole(for: candidate.canonicalName,
                                                  muscleTarget: candidate.primaryAreas.joined(separator: ", "))
            && (returning || (candidate.shoulderRisk <= original.shoulderRisk
                && candidate.systemicFatigue <= original.systemicFatigue
                && candidate.fatigueCost <= original.fatigueCost))
    }

    /// Which live swap rules refuse `candidateName` as a stand-in for `originalName` (empty when
    /// the in-session picker would offer it, ignoring which exercises are already in the day).
    /// SwapCoverageEvidenceTests pins the result and writes every exercise's list.
    static func liveSwapBlockers(originalName: String, candidateName: String) -> [String] {
        guard let original = metadata(originalName), let candidate = metadata(candidateName) else { return ["unknown"] }
        guard ExerciseWeightEntry.canonicalLookupKey(original.canonicalName)
                != ExerciseWeightEntry.canonicalLookupKey(candidate.canonicalName) else { return ["same"] }
        return liveBlockers(original, candidate, returning: false)
    }

    /// What the picker shows under an offered alternative: whether it is a step more tiring
    /// than the planned exercise, and whether its primary areas differ (e.g. Chest instead of
    /// Upper Chest). Nil otherwise, which includes a different pattern for the same areas
    /// (Lat Pulldown to Single-Arm Cable Row). Pinned by SwapCoverageEvidenceTests.
    static func liveSwapNote(originalName: String, candidateName: String) -> String? {
        guard let original = metadata(originalName), let candidate = metadata(candidateName) else { return nil }
        var notes: [String] = []
        if candidate.fatigueCost > original.fatigueCost || candidate.systemicFatigue > original.systemicFatigue {
            notes.append("Harder: more tiring than the planned exercise")
        }
        if Set(candidate.primaryAreas) != Set(original.primaryAreas) {
            notes.append("Works \(candidate.primaryAreas.joined(separator: ", ")) rather than \(original.primaryAreas.joined(separator: ", "))")
        }
        return notes.isEmpty ? nil : notes.joined(separator: ". ")
    }

    /// The training jobs the live picker swaps within: a set of primary areas (any one
    /// qualifies) crossed with movement patterns that do the same joint action for them. The
    /// catalog splits some areas finely (Mid Back vs Upper Back rows, Chest vs Upper Chest
    /// presses, Biceps vs Brachialis curls); a job spans those splits. Patterns are paired
    /// with muscles because labels are shared across unrelated muscles ("Curl" is a leg curl
    /// and a biceps curl, "Extension" a leg extension and a triceps extension). Machine and
    /// free-weight versions, and one- and two-sided versions, sit in the same job: a
    /// meta-analysis found no hypertrophy difference between machine and free-weight training
    /// (Haugen 2023, BMC Sports Sci Med Rehabil) and one found none between unilateral and
    /// bilateral (Kassiano 2025, Sports Med). Owner, 2026-10-27: broaden the swap lists.
    private static let liveSwapJobs: [(areas: Set<String>, patterns: Set<String>)] = [
        (["Chest", "Upper Chest"], ["Horizontal Press", "Incline Press"]),
        (["Chest", "Upper Chest"], ["Fly"]),
        (["Anterior Deltoids"], ["Vertical Press", "Landmine Press"]),
        (["Lateral Deltoids"], ["Lateral Raise"]),
        (["Lateral Deltoids"], ["Upright Row"]),
        (["Rear Deltoids"], ["Rear Delt Fly", "Rear Delt Row"]),
        (["Rear Deltoids", "Shoulders"], ["Face Pull", "Scapular Raise"]),
        (["Lats"], ["Vertical Pull", "Row"]),
        (["Lats"], ["Pullover"]),
        (["Lats", "Mid Back", "Upper Back"], ["Row"]),
        (["Upper Back"], ["Shrug"]),
        (["Quads"], ["Press", "Squat", "Lunge", "Split Squat"]),
        (["Quads"], ["Extension", "Squat"]),
        (["Quads", "Glutes"], ["Lunge", "Split Squat"]),
        (["Hamstrings", "Glutes", "Posterior Chain"], ["Hinge"]),
        (["Glutes"], ["Hip Thrust", "Hip Extension", "Hinge"]),
        (["Hamstrings"], ["Curl"]),
        (["Biceps", "Brachialis"], ["Curl"]),
        (["Triceps"], ["Extension", "Pressdown"]),
        (["Triceps"], ["Close-Grip Press", "Dip"]),
        (["Calves"], ["Calf Raise"]),
        (["Abs", "Lower Abs"], ["Spinal Flexion", "Leg Raise"]),
        (["Anterior Core", "Obliques"], ["Anti-Extension", "Anti-Rotation"]),
        (["Anterior Core", "Obliques"], ["Carry"]),
    ]

    private static func liveSwapJobIndices(_ metadata: ClaudeService.ExerciseMetadata) -> Set<Int> {
        // Some entries hold two areas in one label ("Quads/Glutes").
        let areas = Set(metadata.primaryAreas.flatMap { label in
            label.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
        })
        return Set(liveSwapJobs.indices.filter { index in
            liveSwapJobs[index].patterns.contains(metadata.movementPattern)
                && !liveSwapJobs[index].areas.isDisjoint(with: areas)
        })
    }

    /// The live picker's rules. Same job (above). Same class, where the loaded classes
    /// (heavy, hypertrophy compound, stable accessory) count as one and a stable accessory may
    /// step down to an isolation of the same job (Glute-Ham Raise to a leg curl), never the
    /// reverse. Never more shoulder risk, and a harder option never on a shoulder-risk-3+ lift.
    /// At most one step more tiring: a harder option is offered and labelled by
    /// `liveSwapNote`, so Leg Press offers Back Squat; with today's
    /// catalog no same-job, same-class pair differs by more than one step, so that cap does
    /// not refuse anything yet (computed by a script that reproduces swap-coverage.txt; not
    /// covered by a test). A returning exercise skips the shoulder and fatigue rules, as before.
    private static func liveBlockers(_ original: ClaudeService.ExerciseMetadata,
                                     _ candidate: ClaudeService.ExerciseMetadata,
                                     returning: Bool) -> [String] {
        var blockers: [String] = []
        if liveSwapJobIndices(original).isDisjoint(with: liveSwapJobIndices(candidate)) { blockers.append("job") }
        let loadedClasses: Set<String> = ["Heavy Compound", "Hypertrophy Compound", "Stable Accessory"]
        let classAllowed = original.exerciseClass == candidate.exerciseClass
            || (loadedClasses.contains(original.exerciseClass) && loadedClasses.contains(candidate.exerciseClass))
            || (original.exerciseClass == "Stable Accessory" && candidate.exerciseClass == "Isolation")
        if !classAllowed { blockers.append("class") }
        guard !returning else { return blockers }
        let harder = candidate.systemicFatigue > original.systemicFatigue || candidate.fatigueCost > original.fatigueCost
        // A harder option never lands on a shoulder-risk-3+ lift: Dumbbell Shoulder Press does
        // not offer Barbell Overhead Press (same risk number, but the owner reports pain
        // pressing overhead). Pinned by SwapCoverageEvidenceTests.
        if candidate.shoulderRisk > original.shoulderRisk || (harder && candidate.shoulderRisk >= 3) {
            blockers.append("shoulder")
        }
        if candidate.systemicFatigue > original.systemicFatigue + 1 || candidate.fatigueCost > original.fatigueCost + 1 {
            blockers.append("fatigue")
        }
        return blockers
    }

    /// Movement patterns the strict (planner) rule treats as interchangeable. Identical patterns are.
    /// A quads-only leg press ("Press") and a quads-only machine squat ("Squat") are too: both
    /// are knee-dominant compounds for the same muscles, so leg press, hack, pendulum and belt
    /// squat can stand in for each other. Barbell squats share the family but stay out of the
    /// strict rule through its fatigue check (fatigue cost 3 against the leg press's 2); the
    /// live picker offers them as a harder option. Owner request, 2026-10-27; pinned by
    /// OwnerWorkoutFeedbackTests.
    private static func sameMovementFamily(_ original: ClaudeService.ExerciseMetadata,
                                           _ candidate: ClaudeService.ExerciseMetadata) -> Bool {
        if original.movementPattern == candidate.movementPattern { return true }
        let kneeDominantQuads: Set<String> = ["Press", "Squat"]
        return Set(original.primaryAreas) == ["Quads"]
            && kneeDominantQuads.contains(original.movementPattern)
            && kneeDominantQuads.contains(candidate.movementPattern)
    }

    static func identity(_ name: String) -> String {
        ExerciseWeightEntry.canonicalLookupKey(metadata(name)?.canonicalName ?? name)
    }

    /// Walk backward through this slot only. Never adopt another slot's historical card.
    @MainActor
    private static func ancestors(of exercise: WorkoutExercise) -> [WorkoutExercise] {
        guard let day = exercise.day else { return [] }
        var result: [WorkoutExercise] = []
        var visited: Set<String> = [identity(exercise.exerciseName)]
        var current = exercise
        while true {
            let predecessors = day.exercises.filter {
                !$0.replacementName.isEmpty && identity($0.replacementName) == identity(current.exerciseName)
            }
            guard predecessors.count == 1, let previous = predecessors.first,
                  visited.insert(identity(previous.exerciseName)).inserted else { break }
            result.append(previous)
            current = previous
        }
        return result
    }

    @MainActor
    private static func returningExercise(for exercise: WorkoutExercise, name: String) -> WorkoutExercise? {
        let matching = exercise.day?.exercises.filter { identity($0.exerciseName) == identity(name) } ?? []
        guard matching.count == 1, let prior = matching.first,
              // Reversal must not erase a recorded skip/pain disposition.
              prior.completionStatus?.isSkipped != true,
              ancestors(of: exercise).contains(where: { $0 === prior }) else { return nil }
        return prior
    }

    @MainActor
    static func candidates(for exercise: WorkoutExercise, avoidedKeys: Set<String>, now: Date = .now) -> [String] {
        guard exercise.replacementName.isEmpty, let day = exercise.day,
              sessionAllowsReplacement(exercise, now: now) else { return [] }
        let occupied = Set(day.exercises.flatMap { item in
            [ExerciseWeightEntry.canonicalLookupKey(item.exerciseName),
             ExerciseWeightEntry.canonicalLookupKey(metadata(item.exerciseName)?.canonicalName ?? item.exerciseName)]
        })
        return ClaudeService.shared.exerciseMetadataCatalog.values
            .filter { candidate in
                let key = ExerciseWeightEntry.canonicalLookupKey(candidate.canonicalName)
                let returning = returningExercise(for: exercise, name: candidate.canonicalName) != nil
                return (!occupied.contains(key) || returning) && !avoidedKeys.contains(key)
                    && compatible(originalName: exercise.exerciseName, candidateName: candidate.canonicalName, returning: returning, live: true)
            }
            .map(\.canonicalName)
            .sorted()
    }

    /// Visible only when the picker is empty. Do not call a session/storage gate a
    /// shortage of exercises; this report uses the same predicates as the picker.
    @MainActor
    static func emptyCandidateExplanation(for exercise: WorkoutExercise, avoidedKeys: Set<String>, now: Date = .now) -> String {
        if !exercise.replacementName.isEmpty {
            return "This is a previous replacement card. Open Replace on the active exercise instead. [R2: previous-card]"
        }
        if let reason = sessionBlockReason(exercise, now: now) { return reason }
        guard let day = exercise.day else { return "The exercise is not linked to its workout day. [R2: missing-day]" }
        guard metadata(exercise.exerciseName) != nil else {
            return "The exercise name could not be matched to the exercise library. [R2: unknown-name]"
        }
        let occupied = Set(day.exercises.flatMap { item in
            [ExerciseWeightEntry.canonicalLookupKey(item.exerciseName), identity(item.exerciseName)]
        })
        let compatibleNames = ClaudeService.shared.exerciseMetadataCatalog.values.filter {
            compatible(originalName: exercise.exerciseName, candidateName: $0.canonicalName,
                returning: returningExercise(for: exercise, name: $0.canonicalName) != nil, live: true)
        }.map(\.canonicalName)
        let unoccupied = compatibleNames.filter {
            !occupied.contains(ExerciseWeightEntry.canonicalLookupKey($0)) || returningExercise(for: exercise, name: $0) != nil
        }
        let available = unoccupied.filter { !avoidedKeys.contains(ExerciseWeightEntry.canonicalLookupKey($0)) }
        let counts = "[R2: compatible=\(compatibleNames.count), after-day-filter=\(unoccupied.count), after-pain-filter=\(available.count)]"
        if compatibleNames.isEmpty { return "The library has no alternative meeting this exercise's current matching rules. \(counts)" }
        if unoccupied.isEmpty { return "Matching alternatives are already on this day or belong to protected replacement history. \(counts)" }
        if available.isEmpty { return "The remaining matching alternatives are left out because of pain. If that has changed, review them in Exercise Preferences or under Pain / Injury Context in Settings. \(counts)" }
        return "Alternatives were found, but the list did not display them. Close and reopen this picker. \(counts)"
    }

    @MainActor
    private static func sessionAllowsReplacement(_ exercise: WorkoutExercise, now: Date) -> Bool {
        sessionBlockReason(exercise, now: now) == nil
    }

    /// Whether a saved session-end stamp still belongs to the session being trained now.
    ///
    /// It used to be "the end is today". A session that starts at 23:30 and runs past
    /// midnight ends YESTERDAY until the first set logged after midnight moves the stamp, so
    /// for those minutes Replace showed nothing while the set logger, which uses the app's
    /// live-session rule, kept working (bug audit 2026-11-17, F6). Accepted: the same calendar
    /// day as `now` (the rule before this fix, kept, which on its own can span up to a whole
    /// day), or no more than `SessionLogResolution.maximumLiveSessionGap` (12 hours) before
    /// `now`, the gap the set logger's live-session check uses. The logger's check is gap-only,
    /// so this is the wider of the two. Never a stamp in the future.
    /// Pinned by ExerciseReplacementTests.
    static func endBelongsToCurrentSession(_ end: Date, now: Date, calendar: Calendar = .current) -> Bool {
        if calendar.isDate(end, inSameDayAs: now) { return true }
        let elapsed = now.timeIntervalSince(end)
        return elapsed >= 0 && elapsed <= SessionLogResolution.maximumLiveSessionGap
    }

    @MainActor
    private static func sessionBlockReason(_ exercise: WorkoutExercise, now: Date) -> String? {
        guard let day = exercise.day else { return "The exercise is not linked to its workout day. [R2: missing-day]" }
        if day.isRestDay { return "This day is stored as a rest day. [R2: rest-day]" }
        if day.program?.isArchived == true { return "This workout belongs to an archived program. [R2: archived-program]" }
        if day.feedbackSubmittedAt != nil { return "This workout has submitted session feedback and is protected from replacement. [R2: rated-session]" }
        if let end = day.sessionEndedAt, !endBelongsToCurrentSession(end, now: now) {
            return "This workout's session ended on an earlier day and is no longer in progress, even if it appears unfinished. [R2: different-end-date]"
        }
        guard day.hasReviewableSession else { return nil }
        // Skipping the final lift auto-closes the day. Choosing an alternative for that lift
        // afterwards is still the same session, unlike editing a historical/explicit finish.
        // "Afterwards" is `endBelongsToCurrentSession`: same calendar day, or within 12 hours
        // across midnight. Before 2026-11-18 it was same calendar day only, which already
        // allowed up to a day's gap but refused a skip at 23:58 followed by a choice at 00:03.
        if day.isCompleted && (exercise.completionStatus?.isSkipped ?? false)
            && day.sessionEndedAt.map({ endBelongsToCurrentSession($0, now: now) }) == true { return nil }
        return "This workout is stored as completed or closed, even if sets remain. [R2: completed=\(day.isCompleted), closed=\(day.isSessionClosed)]"
    }

    /// `loggedSetNumbers` must come from the session resolver for THIS day, not global history.
    /// A clean context prevents rollback from discarding an unrelated pending user edit.
    /// `save` is a failure-injection seam; production uses a single ModelContext save.
    @discardableResult
    @MainActor
    static func replace(
        _ exercise: WorkoutExercise,
        with candidateName: String,
        loggedSetNumbers: Set<Int>,
        preferFuture: Bool,
        avoidedKeys: Set<String> = [],
        modelContext: ModelContext,
        now: Date = .now,
        save: @MainActor (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> WorkoutExercise {
        guard let day = exercise.day, sessionAllowsReplacement(exercise, now: now),
              day.exercises.contains(where: { $0 === exercise }) else { throw Failure.unavailableSession }
        guard exercise.replacementName.isEmpty else { throw Failure.alreadyReplaced }
        let completedCount = loggedSetNumbers.filter { $0 > 0 }.count
        guard exercise.sets > completedCount else { throw Failure.noRemainingSets }
        guard !modelContext.hasChanges else { throw Failure.unsavedChanges }

        // Re-read exclusions when committing: a stale picker must not bypass a new pain flag.
        let programs = try modelContext.fetch(FetchDescriptor<WorkoutProgram>())
        let exclusions = avoidedKeys.union(ExercisePainReview.activeKeys(from: programs))
        guard candidates(for: exercise, avoidedKeys: exclusions, now: now).contains(candidateName),
              let candidate = metadata(candidateName) else { throw Failure.ineligibleCandidate }
        guard !preferFuture || compatible(originalName: exercise.exerciseName, candidateName: candidateName)
        else { throw Failure.preferenceUnavailable }
        // Logs are keyed by canonical name + day number + session date, not model identity.
        // Refuse an already-logged destination even if its old card is no longer on the day.
        // "This session" spans every calendar day it touches: a lift logged at 23:50 belongs
        // to the same session as a replacement chosen at 00:05, so checking only `now`'s day
        // would let that lift be added a second time.
        let candidateKey = ExerciseWeightEntry.canonicalLookupKey(candidateName)
        let destinationLogs = try modelContext.fetch(FetchDescriptor<ExercisePerformanceLog>())
        let returning = returningExercise(for: exercise, name: candidateName)
        let sessionDays = day.sessionCalendarDates + [now]
        let programStart = day.program?.createdDate
        guard returning != nil || !destinationLogs.contains(where: { log in
            log.canonicalExerciseKey == candidateKey && log.workoutDayNumber == day.dayNumber
                && SessionLogResolution.belongsToProgram(logDate: log.loggedAt, programStart: programStart)
                && sessionDays.contains { Calendar.current.isDate(log.loggedAt, inSameDayAs: $0) }
        }) else { throw Failure.ineligibleCandidate }

        let priorLog = returning.flatMap { ExerciseSessionLog.resolve(for: $0, among: destinationLogs, on: now) }
        let priorNumbers = Set((priorLog?.decodedSetLogs ?? []).map(\.setNumber).filter { $0 > 0 })
        // A warm-up-only row (`warmupSetsJSON`, empty `setLogsJSON`) has no working sets, so
        // there is nothing to check: switching back is allowed, with no sets carried.
        if returning != nil, let priorLog, !(priorLog.setLogsJSON.isEmpty && !priorLog.decodedWarmupSets.isEmpty) {
            guard !priorLog.decodedSetLogs.isEmpty,
                  priorNumbers.count == priorLog.decodedSetLogs.count,
                  priorNumbers == Set(1...max(1, priorNumbers.count)) else { throw Failure.incompleteHistory }
        }

        let oldExercises = day.exercises
        let oldOrders = oldExercises.map { ($0, $0.order) }
        let oldStatus = exercise.completionStatusRaw
        let oldCompleted = exercise.isCompleted
        let oldReplacement = exercise.replacementName
        let oldPreference = exercise.preferredReplacementName
        let sourceKey = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
        // Choosing a previous exercise as the future preference must not leave A→B→A.
        let preferenceKeys: Set<String> = returning == nil ? [sourceKey] : [sourceKey, candidateKey]
        let oldPreferences = preferFuture ? programs.flatMap(\.days).flatMap(\.exercises)
            .filter { preferenceKeys.contains(ExerciseWeightEntry.canonicalLookupKey($0.exerciseName)) }
            .map { ($0, $0.preferredReplacementName) } : []
        let oldDayCompleted = day.isCompleted
        let oldDayClosed = day.isSessionClosed
        let oldDayEnded = day.sessionEndedAt
        let oldReturning = returning.map { ($0.sets, $0.completionStatusRaw, $0.isCompleted, $0.replacementName) }
        let oldIncoming = returning.map { prior in
            day.exercises.filter { !$0.replacementName.isEmpty && identity($0.replacementName) == identity(prior.exerciseName) }
                .map { ($0, $0.replacementName) }
        } ?? []
        // A harder pick (Leg Press -> Back Squat) is a heavier lift with no load history in this
        // slot: keep at least 2 reps in reserve rather than inheriting a near-failure target.
        let harder = metadata(exercise.exerciseName).map {
            candidate.fatigueCost > $0.fatigueCost || candidate.systemicFatigue > $0.systemicFatigue
        } ?? false
        let replacement = returning ?? WorkoutExercise(
            order: 0, exerciseName: candidate.canonicalName,
            sets: exercise.sets - completedCount, reps: exercise.reps,
            tempo: exercise.tempo, restSeconds: exercise.restSeconds,
            notes: harder
                ? "Replacement for \(exercise.exerciseName). Harder than the planned exercise: start lighter and stop at least 2 reps short of failure; stop if it causes pain."
                : "Replacement for \(exercise.exerciseName). Choose a load for this exercise; stop if it causes pain.",
            muscleTarget: candidate.primaryAreas.joined(separator: ", "),
            targetRIR: harder ? max(exercise.targetRIR ?? 2, 2) : exercise.targetRIR
        )
        // Normalize slot order rather than adding one to a possibly noncontiguous order.
        var ordered = day.sortedExercises
        guard let index = ordered.firstIndex(where: { $0 === exercise }) else { throw Failure.unavailableSession }
        ordered.removeAll { $0 === replacement }
        let insertionIndex = ordered.firstIndex(where: { $0 === exercise }) ?? index
        ordered.insert(replacement, at: insertionIndex + 1)
        let autosave = modelContext.autosaveEnabled
        modelContext.autosaveEnabled = false
        defer { modelContext.autosaveEnabled = autosave }
        if returning == nil { modelContext.insert(replacement) }
        else {
            // Remove the reused node from its old position before appending it as active.
            // This keeps A→B→C→A→C a chain, not two competing predecessors of C.
            for (incoming, _) in oldIncoming { incoming.replacementName = replacement.replacementName }
            replacement.sets = priorNumbers.count + exercise.sets - completedCount
            replacement.completionStatusRaw = ""
            replacement.isCompleted = false
            replacement.replacementName = ""
        }
        replacement.day = day
        day.exercises = ordered
        for (position, item) in ordered.enumerated() { item.order = position }
        exercise.replacementName = candidate.canonicalName
        if exercise.completionStatus?.isSkipped != true { exercise.completionStatus = .substituted }
        exercise.isCompleted = true
        if preferFuture {
            for (item, _) in oldPreferences { item.preferredReplacementName = "" }
            exercise.preferredReplacementName = candidate.canonicalName
        }
        SessionLifecycle.syncDayCompletion(for: day)
        do {
            try save(modelContext)
        } catch {
            modelContext.rollback()
            // Restore in-memory references as well as persisted values; SwiftUI can still
            // hold these objects after rollback. No logs or weight entries were mutated.
            day.exercises = oldExercises
            for (item, order) in oldOrders { item.order = order }
            exercise.completionStatusRaw = oldStatus
            exercise.isCompleted = oldCompleted
            exercise.replacementName = oldReplacement
            exercise.preferredReplacementName = oldPreference
            for (incoming, name) in oldIncoming { incoming.replacementName = name }
            if let returning, let oldReturning {
                returning.sets = oldReturning.0
                returning.completionStatusRaw = oldReturning.1
                returning.isCompleted = oldReturning.2
                returning.replacementName = oldReturning.3
            }
            for (item, preference) in oldPreferences { item.preferredReplacementName = preference }
            day.isCompleted = oldDayCompleted
            day.isSessionClosed = oldDayClosed
            day.sessionEndedAt = oldDayEnded
            throw error
        }
        return replacement
    }
}
