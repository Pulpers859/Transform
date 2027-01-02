import XCTest
@testable import Transform

/// Four-week example plans for a broad set of newcomers, written out for people to judge (owner,
/// 2026-12-31: "for a random person to start using this app"). Synthetic people, no owner data and no
/// paid AI: these are the app's own exercise choices, sets, reps, rests and cues, which is what a
/// person gets when the AI reply is unusable. A live week keeps the same exercises and sets.
///
/// Training days and focus muscles come from the photo analysis in the app; here they are typed in.
/// Writes one file per test into TRANSFORM_EXAMPLE_PLANS_DIR when set.
///
/// The newcomer plans are shelved (owner, 2027-01-02: the app is only theirs for now) and run only with
/// TRANSFORM_NEWCOMER_PLANS set. The owner-shaped block always runs: it is what the scorecard reads.
@MainActor
final class NewcomerExamplePlansTests: XCTestCase {
    private typealias Lifter = PlanningPersonaFixtures.Lifter
    private typealias Profile = PlanningPersonaFixtures.Profile
    private let service = ClaudeService.shared

    private func requireNewcomerPlans() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TRANSFORM_NEWCOMER_PLANS"] != nil, "Shelved 2027-01-02")
    }

    /// The owner's shape, not the owner's data: five days, the same focus areas and kind of limits. Three
    /// versions show what short sleep and missing food logs each cost.
    func testOwnerShapedBlock() throws {
        func owner(_ name: String, sleep: String, food: String) -> Lifter {
            Lifter(name: name, days: 5,
                   priorities: [("Upper Chest", "High", ["Push", "Upper"]), ("Lateral Deltoids", "High", ["Push", "Upper", "Arms"]),
                                ("Core/Abs", "Medium", ["Upper", "Legs"])],
                   painHistory: "Shoulder pain during neutral-grip overhead pressing.", nutritionAssessment: food,
                   profile: Profile(trainingAge: TrainingExperienceOption.intermediate.rawValue,
                                    equipmentAccess: EquipmentAccessOption.commercialGym.rawValue,
                                    averageSleep: sleep, primaryGoal: goal(.recomposition)))
        }
        let noFood = "No nutrition logs were recorded."
        try write("owner-shaped", [
            owner("OWNER 1. short sleep, no food logs", sleep: "5-6 hours", food: noFood),
            owner("OWNER 2. short sleep, food logged", sleep: "5-6 hours", food: ""),
            owner("OWNER 3. good sleep, food logged", sleep: "8 hours", food: "")
        ])
    }

    private func goal(_ category: GoalCategory) -> String { "\(category.rawValue) — \(category.defaultDetail)" }

    private var newcomer: Lifter {
        Lifter(name: "A. Woman, 28, never lifted, wants 3 days, full gym, fat loss", days: 4,
               priorities: [("Glutes", "High", ["Legs", "Lower"]), ("Core/Abs", "Medium", ["Upper", "Legs"])],
               profile: Profile(age: "28", sex: "Female", trainingFrequency: "3 days per week",
                                trainingAge: TrainingExperienceOption.beginner.rawValue,
                                equipmentAccess: EquipmentAccessOption.commercialGym.rawValue, primaryGoal: goal(.fatLoss)))
    }

    func testBeginners() throws {
        try requireNewcomerPlans()
        try write("beginners", [
            newcomer,
            Lifter(name: "B. Man, 22, beginner, 4 days, only dumbbells and a bench at home, muscle gain", days: 4,
                   priorities: [("Chest", "High", ["Push", "Upper"]), ("Biceps", "Medium", ["Pull", "Arms"])],
                   profile: Profile(age: "22", sex: "Male", trainingFrequency: "4 days per week",
                                    trainingAge: TrainingExperienceOption.beginner.rawValue,
                                    equipmentAccess: EquipmentAccessOption.dumbbellsBench.rawValue, primaryGoal: goal(.muscleGain))),
            Lifter(name: "C. Woman, 64, beginner, wants 2 days, full gym, general health, knee arthritis", days: 4,
                   priorities: [("Glutes", "Medium", ["Legs", "Lower"]), ("Upper Back", "Medium", ["Pull", "Upper"])],
                   painHistory: "Arthritis in both knees. Knee pain with deep squats and stairs.",
                   profile: Profile(age: "64", sex: "Female", trainingFrequency: "2 days per week",
                                    trainingAge: TrainingExperienceOption.beginner.rawValue,
                                    equipmentAccess: EquipmentAccessOption.commercialGym.rawValue, primaryGoal: goal(.generalHealth)))
        ])
    }

    func testLimitedEquipmentAndTime() throws {
        try requireNewcomerPlans()
        try write("equipment-and-time", [
            Lifter(name: "D. Parent, 41, novice, wants 3 days, bands and bodyweight only, fat loss, sleeps 5-6 hours", days: 4,
                   priorities: [("Core/Abs", "High", ["Upper", "Legs"]), ("Glutes", "Medium", ["Legs", "Lower"])],
                   profile: Profile(age: "41", trainingFrequency: "3 days per week",
                                    trainingAge: TrainingExperienceOption.novice.rawValue,
                                    equipmentAccess: EquipmentAccessOption.minimal.rawValue,
                                    averageSleep: "5-6 hours", primaryGoal: goal(.fatLoss),
                                    lifestyleConstraints: "30-40 minutes per session, young kids")),
            Lifter(name: "E. Man, 35, intermediate, wants 3 days, home gym (rack, barbell, dumbbells), strength", days: 4,
                   priorities: [("Quads", "High", ["Legs", "Lower"]), ("Chest", "Medium", ["Push", "Upper"])],
                   profile: Profile(age: "35", sex: "Male", trainingFrequency: "3 days per week",
                                    trainingAge: TrainingExperienceOption.intermediate.rawValue,
                                    equipmentAccess: EquipmentAccessOption.homeGym.rawValue, primaryGoal: goal(.strength))),
            Lifter(name: "F. Woman, 47, returning after a layoff, 4 days, full gym, recomposition, disc injury", days: 4,
                   priorities: [("Lats", "High", ["Pull", "Upper"]), ("Glutes", "Medium", ["Legs", "Lower"])],
                   painHistory: "Herniated disc L5-S1. Low back pain when bending or lifting from the floor.",
                   profile: Profile(age: "47", sex: "Female", trainingFrequency: "4 days per week",
                                    trainingAge: TrainingExperienceOption.returning.rawValue,
                                    equipmentAccess: EquipmentAccessOption.commercialGym.rawValue, primaryGoal: goal(.recomposition)))
        ])
    }

    func testExperiencedLifters() throws {
        try requireNewcomerPlans()
        try write("experienced", [
            Lifter(name: "G. Man, 31, advanced, 6 days, full gym, muscle gain", days: 6,
                   priorities: [("Lats", "High", ["Pull", "Upper"]), ("Lateral Deltoids", "High", ["Push", "Upper", "Arms"]),
                                ("Quads", "Medium", ["Legs", "Lower"])],
                   profile: Profile(age: "31", sex: "Male", trainingFrequency: "6 days per week",
                                    trainingAge: TrainingExperienceOption.advanced.rawValue,
                                    equipmentAccess: EquipmentAccessOption.commercialGym.rawValue, primaryGoal: goal(.muscleGain))),
            Lifter(name: "H. Woman, 33, advanced, 4 days, full gym, strength (squat, bench, deadlift)", days: 4,
                   priorities: [("Quads", "High", ["Legs", "Lower"]), ("Chest", "High", ["Push", "Upper"])],
                   profile: Profile(age: "33", sex: "Female", trainingFrequency: "4 days per week",
                                    trainingAge: TrainingExperienceOption.advanced.rawValue,
                                    equipmentAccess: EquipmentAccessOption.commercialGym.rawValue,
                                    primaryGoal: "\(GoalCategory.strength.rawValue) — Add weight to my squat, bench press and deadlift.")),
            Lifter(name: "I. Man, 52, intermediate, 5 days, full gym, muscle gain, shoulder impingement", days: 5,
                   priorities: [("Upper Chest", "High", ["Push", "Upper"]), ("Triceps", "Medium", ["Push", "Arms"])],
                   painHistory: "Right shoulder impingement. Overhead pressing and lateral raises hurt.",
                   profile: Profile(age: "52", sex: "Male", trainingFrequency: "5 days per week",
                                    trainingAge: TrainingExperienceOption.intermediate.rawValue,
                                    equipmentAccess: EquipmentAccessOption.commercialGym.rawValue, primaryGoal: goal(.muscleGain)))
        ])
    }

    /// One person, one Settings answer changed at a time: does week 1 change? Recorded, not asserted.
    func testWhichProfileAnswersChangeTheWeek() throws {
        try requireNewcomerPlans()
        func week(_ edit: (inout Lifter) -> Void) -> [String] {
            var person = newcomer
            edit(&person)
            return PlanningPersonaFixtures.block(person, service: service, weeks: 1)[0].menus.map { day in
                day.map { "\($0.exerciseName) x\($0.prescribedSets)" }.joined(separator: ", ")
            }
        }
        let base = week { _ in }
        XCTAssertFalse(base.joined().isEmpty)
        let edits: [(String, (inout Lifter) -> Void)] = [
            ("equipment: dumbbells and bench", { $0.profile.equipmentAccess = EquipmentAccessOption.dumbbellsBench.rawValue }),
            ("equipment: bands and bodyweight", { $0.profile.equipmentAccess = EquipmentAccessOption.minimal.rawValue }),
            ("experience: advanced", { $0.profile.trainingAge = TrainingExperienceOption.advanced.rawValue }),
            ("goal: strength", { $0.profile.primaryGoal = GoalCategory.strength.rawValue }),
            ("goal: muscle gain", { $0.profile.primaryGoal = GoalCategory.muscleGain.rawValue }),
            ("age: 70", { $0.profile.age = "70" }),
            ("time: 30 minutes a session", { $0.profile.lifestyleConstraints = "Only 30 minutes per session" }),
            ("sleep: 5 hours", { $0.profile.averageSleep = "5 hours" }),
            ("pain: knee pain with squats and lunges", { $0.painHistory = "Knee pain with squats and lunges." }),
            ("pain: low back pain when deadlifting", { $0.painHistory = "Low back pain when deadlifting." }),
            ("pain: shoulder pain with overhead pressing", { $0.painHistory = "Shoulder pain with overhead pressing." })
        ]
        var lines = ["BASE (\(newcomer.name))"] + base.map { "  \($0)" }
        for (label, edit) in edits {
            let changed = week(edit)
            lines.append(changed == base ? "SAME WEEK    \(label)" : "DIFFERENT    \(label)")
            for (old, new) in zip(base, changed) where old != new { lines += ["    was: \(old)", "    now: \(new)"] }
        }
        try save("which-answers-matter", lines)
    }

    // MARK: - Writing

    private func write(_ file: String, _ people: [Lifter]) throws {
        var lines: [String] = []
        for person in people {
            let focus = person.priorities.map { "\($0.area) (\($0.level))" }.joined(separator: ", ")
            lines.append("\n==================== \(person.name)")
            lines.append("focus: \(focus) | pain note: \(person.painHistory.isEmpty ? "none" : person.painHistory)")
            let result = PlanningPersonaFixtures.analysis(person)
            let intent = service.trainingIntentPlan(from: result)
            var previous: [WorkoutDayResponse]?
            for week in 1...4 {
                let plan = service.preSelectedExercisePlan(
                    for: service.programBlueprint(for: intent, weekNumber: week), trainingIntent: intent, weekNumber: week,
                    previousWeekDays: previous, exerciseHistory: nil)
                let days = week == 1
                    ? try service.validatedProceduralWeekOneProgram(
                        from: result, trainingIntent: intent, blueprint: plan.blueprint, exerciseMenus: plan.menus).days
                    : try service.validatedProceduralWeek(
                        weekNumber: week, dayStart: (week - 1) * 7 + 1, dayEnd: week * 7, splitType: intent.splitRecommendation,
                        programName: "Example", trainingIntent: intent, blueprint: plan.blueprint, previousWeekDays: previous,
                        exerciseMenus: plan.menus).days
                XCTAssertFalse(days.allSatisfy(\.isRestDay), person.name)
                let direct: [String: Double] = service.buildWeekStimulusReport(from: days).directSets
                let totals = direct.keys.sorted().map { "\($0) \(direct[$0] ?? 0)" }.joined(separator: ", ")
                lines.append("\n--- WEEK \(week) | direct sets a week: \(totals)")
                for day in days {
                    guard !day.isRestDay else { lines.append("Day \(day.dayNumber): REST"); continue }
                    lines.append("Day \(day.dayNumber): \(day.dayName) | about \(service.estimatedSessionMinutes(for: day, countingRepTempo: true)) min")
                    if week == 1 { lines.append("   day note: \(day.notes)") }
                    for item in day.exercises {
                        let gear = service.exerciseMetadata(for: item).equipment
                        let spare = item.targetRIR.map { "\($0)" } ?? "-"
                        lines.append("   \(item.exerciseName) [\(gear)] \(item.sets) x \(item.reps), rest \(item.restSeconds)s, tempo \(item.tempo), RIR \(spare) -> \(item.muscleTarget)")
                        if week == 1 { lines.append("        cue: \(item.notes)") }
                    }
                }
                previous = days
            }
        }
        try save(file, lines)
    }

    private func save(_ file: String, _ lines: [String]) throws {
        guard let folder = ProcessInfo.processInfo.environment["TRANSFORM_EXAMPLE_PLANS_DIR"], !folder.isEmpty else { return }
        let url = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: url.appendingPathComponent("\(file).txt"), atomically: true, encoding: .utf8)
    }
}
