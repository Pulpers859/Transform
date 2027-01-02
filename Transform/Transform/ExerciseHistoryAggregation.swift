import Foundation
import SwiftData

/// What past sessions say about which movements to avoid and which to push down the list.
///
/// It no longer says anything about how long a session should be. It briefly did, and that trim
/// is what turned the FIRST bug below from a curiosity into a real defect.
///
/// WHY THIS IS ITS OWN TYPE
/// -----------------------
/// This lived as a method on `WorkoutView`, a SwiftUI file the headless generator harness cannot
/// compile, so the rules that decide whether a movement is banned outright, deprioritised, or
/// counted against the session clock had no executed coverage at all — and they are keyed on
/// `ExerciseWeightEntry.canonicalLookupKey`, the naming path that silently erased logged weights
/// once before. Moving the aggregation here is what lets those rules be pinned by tests.
///
/// TWO BUGS THIS HAS NOW OUTLIVED
/// ------------------------------
/// The original walked EVERY program with no notion of when anything happened, so two skips in
/// January still counted in December and the evidence only ever grew. That became a real defect
/// once a skipped-for-time count started shortening the session clock: the trim had no release,
/// and a lifter who fixed his schedule and finished every session for six months was still handed
/// a permanently shortened week. That trim has since been removed outright — see the note where
/// the session cap is derived — but the ratchet it exposed was real for equipment skips too.
///
/// The first fix — expire circumstantial skips after 84 CALENDAR days — released the ratchet but
/// bought a second defect with it. The bar is two skips inside one window, so a lifter training
/// less often than roughly every 84 days could never reach it: each skip aged out before the next
/// one landed, and a genuinely recurring problem stayed invisible. A rule that quietly stops
/// working for anyone training twice a month is not a rule about recency, it is a rule about
/// frequency, and frequency was never the question being asked.
///
/// So the window counts SESSIONS, not days. "Recently" now means "in the last
/// `recentSessionWindow` times you actually trained", which is the same span for someone lifting
/// five times a week as for someone lifting twice a month. At the owner's roughly five sessions a
/// week, 60 sessions is about the same twelve weeks the calendar rule gave him — so this fixes
/// the sporadic case without disturbing the case that already worked.
///
/// The `@MainActor` is load-bearing rather than decorative. The Xcode app target sets
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so it is redundant there — but the SPM harness
/// target that compiles this file for `swift test` sets no such default, and without it the
/// MainActor-isolated tests could not call this synchronously. `SessionLifecycle.swift` is the
/// precedent for that exact combination (@MainActor + SwiftData models inside the harness);
/// `SessionLogResolution.swift`, cited when this file was created, is the precedent for moving a
/// view method into the harness for testability but is NOT @MainActor — it takes plain values.
@MainActor
enum ExerciseHistoryAggregator {

    /// How many of the lifter's most recent TRAINED sessions a circumstantial skip still counts
    /// in. Sixty is about twelve weeks at five sessions a week — the span the previous calendar
    /// rule gave the owner — but it now means the same thing for someone training far less often,
    /// which is the whole point of counting sessions instead of days.
    static let recentSessionWindow = 60

    /// A backstop the session window cannot provide on its own. Someone returning after a long
    /// layoff still has their last sixty sessions on record, but a machine that was always
    /// occupied before a two-year gap says nothing about the gym he trains in now. Equipment
    /// skips are the only circumstantial skips left, so this is the only place calendar age still
    /// decides anything.
    static let staleSessionCutoffDays = 730

    /// A skip only counts once it has happened twice: once is a bad day, twice is a pattern.
    static let recurrenceBar = 2

    /// One trained session, with the date used to order it.
    ///
    /// `programCreatedDate` and `dayNumber` are carried purely as tiebreakers: Swift's `sorted`
    /// is not guaranteed stable, and many days legitimately share a date — every day of a program
    /// trained before the session clock existed inherits that program's creation date. Without a
    /// total order, which sessions fall inside the window could vary between runs of the same
    /// data, which is exactly the kind of quiet non-determinism this repo has been bitten by.
    private struct TrainedSession {
        let date: Date
        let programCreatedDate: Date
        let dayNumber: Int
        let day: WorkoutDay
    }

    /// - Parameter now: injected so the backstop is testable without touching the clock,
    ///   following the parameter-seam precedent `RecoveryModulationTests` sets for stored state.
    static func context(
        from programs: [WorkoutProgram],
        now: Date = Date(),
        planningNewBlock: Bool = false
    ) -> ClaudeService.ExerciseHistoryContext {
        let painExercises = ExercisePainReview.activeKeys(from: programs)
        var equipmentSkipExercises = Set<String>()
        var priorMesocycleExercises = Set<String>()

        var equipmentCounts: [String: Int] = [:]

        var trainedSessions: [TrainedSession] = []

        // Pass one: everything that ignores the window — pain, and the prior-mesocycle memory
        // that exists to vary work between blocks and is supposed to be historical.
        for program in programs {
            let isArchived = program.isArchived
            for day in program.sortedDays where !day.isRestDay {
                var showsEvidenceOfTraining = !day.sessionCalendarDates.isEmpty

                for exercise in day.sortedExercises {
                    let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
                    guard !key.isEmpty else { continue }

                    if isArchived {
                        priorMesocycleExercises.insert(key)
                    }

                    guard let status = exercise.completionStatus else { continue }
                    showsEvidenceOfTraining = true
                    guard status != .completed else { continue }

                }

                // Only days the lifter actually trained can occupy a slot in the window. A day
                // scheduled for next week has no stamps and no dispositions, and letting it count
                // would let an untrained future push real history out of view.
                guard showsEvidenceOfTraining else { continue }

                // A day that was trained carries its own session stamps. A day from before the
                // session clock existed carries none, so it inherits its program's creation date
                // — always present, and enough to order a whole old block together.
                trainedSessions.append(
                    TrainedSession(
                        date: day.sessionCalendarDates.max() ?? program.createdDate,
                        programCreatedDate: program.createdDate,
                        dayNumber: day.dayNumber,
                        day: day
                    )
                )
            }
        }

        let staleCutoff = Calendar.current.date(
            byAdding: .day,
            value: -staleSessionCutoffDays,
            to: now
        ) ?? .distantPast

        let recentSessions = trainedSessions
            .sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                if lhs.programCreatedDate != rhs.programCreatedDate {
                    return lhs.programCreatedDate > rhs.programCreatedDate
                }
                return lhs.dayNumber > rhs.dayNumber
            }
            .prefix(recentSessionWindow)
            .filter { $0.date >= staleCutoff }

        // Pass two: the circumstantial skips, which only count inside the window.
        for session in recentSessions {
            for exercise in session.day.sortedExercises {
                let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
                guard !key.isEmpty, let status = exercise.completionStatus else { continue }
                switch status {
                case .skippedEquipment:
                    equipmentCounts[key, default: 0] += 1
                default:
                    // Skipped for TIME is deliberately not aggregated. It used to drive two
                    // things — a shorter session budget and a deprioritised exercise — and both
                    // rested on the same wrong premise: that running out of time says something
                    // about the PROGRAM. For this owner it says he arrived late or got distracted,
                    // and the first week built on that premise came back with his squat, deadlift
                    // and Romanian deadlift all cut to 2 sets. Nothing consumes it now, so nothing
                    // computes it; reviving it needs evidence that session length is the cause.
                    break
                }
            }
        }

        for (key, count) in equipmentCounts where count >= recurrenceBar {
            equipmentSkipExercises.insert(key)
        }
        let activeCount = programs.filter { !$0.isArchived }.count
        let archivedCount = programs.filter { $0.isArchived }.count
        // A new block is planned while the block it replaces is still active; that block is
        // archived only afterwards, and only if it was trained (an untrained one is deleted). So
        // the new block's index counts it now. Counting archived programs alone gave every new
        // block its predecessor's index: the first two blocks came out identical and each later
        // rotation landed between week 1 and week 2. Pinned by ExerciseHistoryRecencyTests and
        // BlockRotationEvidenceTests.
        let mesocycleIndex: Int
        if planningNewBlock {
            mesocycleIndex = archivedCount + programs.filter { !$0.isArchived && $0.hasAthleteHistory }.count
        } else {
            mesocycleIndex = activeCount > 0 ? archivedCount : max(0, archivedCount - 1)
        }

        // The blocks before the one being planned: the trained active block when a new block
        // is planned (it is archived only afterwards), and archived blocks either way. The same
        // rule as `mesocycleIndex`, so week 1 and weeks 2-4 of a block read the same history
        // and the block cannot change its lineup between week 1 and week 2.
        let recentBlocks = programs
            .filter { $0.isArchived || (planningNewBlock && $0.hasAthleteHistory) }
            .sorted { $0.createdDate > $1.createdDate }
            .prefix(2)
            .map { blockDaysByStyle($0) }

        return ClaudeService.ExerciseHistoryContext(
            painExercises: painExercises,
            equipmentSkipExercises: equipmentSkipExercises,
            priorMesocycleExercises: priorMesocycleExercises,
            mesocycleIndex: mesocycleIndex,
            preferredReplacements: preferredReplacements(from: programs),
            recentBlockDaysByStyle: Array(recentBlocks)
        )
    }

    /// One block's lineup: its latest trained non-deload week (planned weeks only when none was
    /// trained), grouped by training style and ordered by day, as canonical keys. Replaced
    /// originals are excluded; the replacement is what was trained.
    static func blockDaysByStyle(_ program: WorkoutProgram) -> [String: [[ClaudeService.BlockExercise]]] {
        let service = ClaudeService.shared
        let trainingDays = program.sortedDays.filter { !$0.isRestDay && !$0.activeExercises.isEmpty }
        // Prefer weeks that were actually trained; an abandoned block's untouched week 3 is a
        // plan, not what the lifter did. Fall back to planned weeks when nothing was stamped.
        let trained = trainingDays.filter { $0.isCompleted || $0.sessionStartedAt != nil }
        let pool = trained.isEmpty ? trainingDays : trained
        let fullWeeks = pool.map(\.weekNumber).filter { !MesocyclePhase.isDeloadWeek($0) }
        guard let week = fullWeeks.max() ?? pool.map(\.weekNumber).max() else { return [:] }
        let days = trainingDays.filter { $0.weekNumber == week }.sorted { $0.dayNumber < $1.dayNumber }
        var result: [String: [[ClaudeService.BlockExercise]]] = [:]
        for day in days {
            let style = service.canonicalTrainingStyle(
                service.inferredDayStyle(dayName: day.dayName, muscleGroups: day.muscleGroups) ?? "Unknown")
            let lineup = day.activeExercises.map {
                ClaudeService.BlockExercise(name: $0.exerciseName, target: $0.muscleTarget)
            }
            result[style, default: []].append(lineup)
        }
        return result
    }

    static func preferredReplacements(from programs: [WorkoutProgram]) -> [String: String] {
        var result: [String: String] = [:]
        for program in programs.sorted(by: { $0.createdDate > $1.createdDate }) {
            for day in program.sortedDays.reversed() {
                for exercise in day.sortedExercises {
                    let key = ExerciseWeightEntry.canonicalLookupKey(exercise.exerciseName)
                    let preferred = exercise.preferredReplacementName
                    guard result[key] == nil, !preferred.isEmpty,
                          ExerciseReplacement.compatible(originalName: exercise.exerciseName, candidateName: preferred) else { continue }
                    // Newest first, so an older choice that would lead back to this lift lost: swapped A
                    // for B, later B for A again.
                    var end = ExerciseWeightEntry.canonicalLookupKey(preferred)
                    while end != key, let next = result[end] { end = ExerciseWeightEntry.canonicalLookupKey(next) }
                    guard end != key else { continue }
                    result[key] = preferred
                }
            }
        }
        return result
    }
}
