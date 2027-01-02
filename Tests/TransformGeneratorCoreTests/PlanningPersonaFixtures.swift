import Foundation
@testable import Transform

/// Small synthetic lifters for whole-week planning tests. No owner data.
@MainActor
enum PlanningPersonaFixtures {
    struct Lifter {
        let name: String
        let days: Int
        let priorities: [(area: String, level: String, styles: [String])]
        var painHistory = ""
        /// Switched off under the pain note in Settings.
        var leftOut: [String] = []
        var writtenInjuryNotes = ""
        var nutritionAssessment = ""
        var profile = Profile()
    }

    /// What a person fills in under Settings, in the words the app's own menus store.
    struct Profile {
        var age = "", sex = "", trainingFrequency = "", trainingAge = "", equipmentAccess = ""
        var averageSleep = "", primaryGoal = "", lifestyleConstraints = ""
    }

    /// The five shapes `UserJourneySimulationTests` runs, plus the owner's.
    static let lifters: [Lifter] = [
        Lifter(name: "six-day back", days: 6, priorities: [("Back", "High", ["Pull", "Upper"]), ("Rear Deltoids", "Medium", ["Pull", "Upper"])]),
        Lifter(name: "four-day chest", days: 4, priorities: [("Chest", "High", ["Push", "Upper"]), ("Quads", "Medium", ["Legs", "Lower"])]),
        Lifter(name: "five-day hamstrings", days: 5, priorities: [("Hamstrings", "High", ["Legs", "Lower"]), ("Lats", "Medium", ["Pull", "Upper"])]),
        Lifter(name: "five-day side delts", days: 5, priorities: [("Lateral Deltoids", "High", ["Push", "Upper"]), ("Calves", "Medium", ["Legs", "Lower"])]),
        Lifter(name: "four-day arms", days: 4, priorities: [("Biceps", "High", ["Pull", "Arms"]), ("Triceps", "High", ["Push", "Arms"])]),
        Lifter(name: "owner-shaped", days: 5, priorities: [("Upper Chest", "High", ["Push", "Upper"]),
                                                           ("Lateral Deltoids", "High", ["Push", "Upper", "Arms"]),
                                                           ("Core/Abs", "Medium", ["Upper", "Legs"])]),
        ownerShaped(sleep: "5-6 hours")
    ]

    /// The owner's shape with the limits that go with it, which change the week: the plain "owner-shaped"
    /// lifter above never showed a deload that left side delts at full volume.
    static func ownerShaped(sleep: String, food: String = "") -> Lifter {
        Lifter(name: "owner-shaped, \(sleep) sleep", days: 5,
               priorities: [("Upper Chest", "High", ["Push", "Upper"]), ("Lateral Deltoids", "High", ["Push", "Upper", "Arms"]),
                            ("Core/Abs", "Medium", ["Upper", "Legs"])],
               painHistory: "Shoulder pain during neutral-grip overhead pressing.", nutritionAssessment: food,
               profile: Profile(trainingAge: TrainingExperienceOption.intermediate.rawValue,
                                equipmentAccess: EquipmentAccessOption.commercialGym.rawValue, averageSleep: sleep,
                                primaryGoal: "\(GoalCategory.recomposition.rawValue) — \(GoalCategory.recomposition.defaultDetail)"))
    }

    static func analysis(_ lifter: Lifter) -> BodyAnalysisResult {
        BodyAnalysisResult(
            overallAssessment: "Synthetic lifter.", trainingAssessment: "", nutritionAssessment: lifter.nutritionAssessment,
            recoveryRiskAssessment: "", adherenceAssessment: "", analysisLimitations: "",
            inputContext: AnalysisInputContext(
                profile: AnalysisProfileSnapshot(
                    age: lifter.profile.age, sex: lifter.profile.sex, build: "", height: "", currentWeight: "",
                    occupation: "", trainingFrequency: lifter.profile.trainingFrequency,
                    trainingAge: lifter.profile.trainingAge, equipmentAccess: lifter.profile.equipmentAccess,
                    averageSleep: lifter.profile.averageSleep, painHistory: lifter.painHistory,
                    activityLevel: "", primaryGoal: lifter.profile.primaryGoal,
                    lifestyleConstraints: lifter.profile.lifestyleConstraints,
                    workoutGoalPolicy: WorkoutGoalPolicy.capture(primaryGoal: lifter.profile.primaryGoal)
                ),
                checkIn: nil,
                progress: nil
            ),
            regionBreakdown: [], topLeverageChange: "", priorityMuscles: lifter.priorities.map(\.area),
            workoutRecommendations: [], dietRecommendations: [], posturalNotes: "", estimatedBodyFat: "",
            metabolicHealthNotes: "", psychologicalInsights: "", injuryRiskNotes: lifter.writtenInjuryNotes,
            macroTargets: nil,
            structuredTrainingIntent: StructuredTrainingIntent(
                splitRecommendation: lifter.days >= 6 ? "Push / Pull / Legs" : "Upper / Lower",
                weeklyTrainingDays: lifter.days,
                priorities: lifter.priorities.map {
                    StructuredTrainingPriority(
                        area: $0.area, priorityLevel: $0.level, rationale: "Synthetic.",
                        weeklyDayTarget: $0.level == "High" ? 2 : 1, weeklyExerciseTarget: $0.level == "High" ? 3 : 2,
                        preferredStyles: $0.styles, preferredMovementPatterns: [],
                        volumeBias: $0.level == "High" ? "High" : "Moderate", directWorkBias: "Direct emphasis")
                },
                programmingNotes: [])
        )
    }

    struct PlannedWeek {
        let blueprint: ClaudeService.ProgramBlueprint
        let menus: [[ClaudeService.PreSelectedExercise]]
        let days: [WorkoutDayResponse]
        var names: Set<String> { Set(menus.joined().map(\.exerciseName)) }
    }

    /// Weeks 1 to `weeks` as the live planner builds them, each planned from the one before.
    /// Planning is the slow part of these tests, so ask for no more weeks than the test reads.
    static func block(_ lifter: Lifter, service: ClaudeService, weeks: Int = 4,
                      history: ClaudeService.ExerciseHistoryContext? = nil) -> [PlannedWeek] {
        let result = analysis(lifter)
        let intent = service.trainingIntentPlan(from: result)
        var previous: [WorkoutDayResponse]?
        return (1...weeks).map { week in
            let plan = service.preSelectedExercisePlan(
                for: service.programBlueprint(for: intent, weekNumber: week), trainingIntent: intent, weekNumber: week,
                previousWeekDays: previous, exerciseHistory: service.exerciseHistory(history, leavingOut: lifter.leftOut))
            let days = plan.menus.indices.map { index in
                WorkoutDayResponse(
                    dayNumber: (week - 1) * 7 + index + 1,
                    dayName: plan.blueprint.dayPlans[index].style, muscleGroups: "",
                    isRestDay: plan.menus[index].isEmpty, notes: "",
                    exercises: plan.menus[index].map { item in
                        WorkoutExerciseResponse(
                            exerciseName: item.exerciseName, sets: item.prescribedSets,
                            reps: service.proceduralRepRange(for: week, exerciseName: item.exerciseName, muscleTarget: item.muscleTarget),
                            tempo: "2-0-1-0", restSeconds: 90, notes: "Control each rep.", muscleTarget: item.muscleTarget)
                    })
            }
            previous = days
            return PlannedWeek(blueprint: plan.blueprint, menus: plan.menus, days: days)
        }
    }
}
