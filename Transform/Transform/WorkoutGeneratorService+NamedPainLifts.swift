import Foundation

/// Lifts the lifter names in the Settings pain note, offered as switches that leave them out.
///
/// Until 2026-12-27 a note reading "elbow discomfort on skull crushers" changed nothing about
/// selection, and the skull crusher shipped in all four simulated weeks. Two versions of this file
/// then tried to decide from the wording which lift was to blame. Independent audits broke both:
/// "incline bench hurts" removed flat bench, and "Don't skip leg press" removed leg press.
///
/// So nothing here interprets the note any more. Every lift it names is offered in Settings, and
/// only one the lifter switches on is left out. Owner's standing instruction: "Don't attack
/// exercises that I don't mark or talk about hurting."
///
/// A switched-on lift joins `ExerciseHistoryContext.painExercises`, the channel "Skipped, pain"
/// already uses, which every planning pass respects.
///
/// Pinned by NamedPainLiftTests.
extension ClaudeService {
    /// The history the planner should use: what was marked in the app plus what was switched on in
    /// Settings. Returns `history` untouched when nothing is switched on, so nil stays nil.
    func exerciseHistory(_ history: ExerciseHistoryContext?, leavingOut lifts: [String]) -> ExerciseHistoryContext? {
        guard !lifts.isEmpty else { return history }
        let pain = Set(lifts.map(ExerciseWeightEntry.canonicalLookupKey)).union(history?.painExercises ?? [])
        return ExerciseHistoryContext(
            painExercises: pain,
            equipmentSkipExercises: (history?.equipmentSkipExercises ?? []).subtracting(pain),
            priorMesocycleExercises: history?.priorMesocycleExercises ?? [],
            mesocycleIndex: history?.mesocycleIndex ?? 0,
            preferredReplacements: history?.preferredReplacements ?? [:],
            recentBlockDaysByStyle: history?.recentBlockDaysByStyle ?? []
        )
    }

    /// Catalogue lifts the note names, in the order it names them. Never says which one hurts.
    func liftsNamed(in note: String) -> [String] {
        let tokens = PainWords.tokens(note)
        var used = Array(repeating: false, count: tokens.count)
        var found: [(position: Int, lifts: [String])] = []
        // Longest name first, each word used once, so "Romanian deadlifts" does not also read as a
        // bare "deadlift" and "incline bench" does not read as "bench".
        for phrase in Self.liftPhrases where phrase.tokens.count <= tokens.count {
            for start in 0...(tokens.count - phrase.tokens.count) {
                let span = start..<(start + phrase.tokens.count)
                guard !span.contains(where: { used[$0] }) else { continue }
                let matches = phrase.tokens.indices.allSatisfy { offset in
                    let word = tokens[start + offset], wanted = phrase.tokens[offset]
                    return word == wanted
                        || (offset == phrase.tokens.count - 1 && (word == wanted + "s" || word == wanted + "es"))
                }
                guard matches else { continue }
                span.forEach { used[$0] = true }
                found.append((start, phrase.lifts))
            }
        }
        var seen = Set<String>()
        return found.sorted { $0.position < $1.position }.flatMap { $0.lifts }.filter { seen.insert($0).inserted }
    }

    /// Every catalogue name, the bare words people actually write, then aliases. A bare word lists
    /// the lift it plainly means first, then its close relatives. "Rows", "curls" and "presses"
    /// are left out: they would offer 12 to 24 switches.
    private static let liftPhrases: [(tokens: [String], lifts: [String])] = {
        var phrases: [[String]: [String]] = [:]
        func add(_ phrase: String, _ lifts: [String]) {
            // "Dip (Assisted or Weighted)" is written "dips", and "Pull-Up" also "pullup".
            let base = phrase.components(separatedBy: "(").first ?? phrase
            for spelling in [base, base.replacingOccurrences(of: "-", with: "")] {
                let tokens = PainWords.tokens(spelling)
                if !tokens.isEmpty, phrases[tokens] == nil { phrases[tokens] = lifts }
            }
        }
        let names = Set(exerciseMetadataEntriesCache.map(\.canonicalName)).sorted()
        for name in names { add(name, [name]) }

        let deadlifts = ["Trap Bar Deadlift", "Barbell Sumo Deadlift", "Barbell Romanian Deadlift",
                         "Barbell Stiff-Leg Deadlift", "Dumbbell Single-Leg Romanian Deadlift"]
        let squats = ["Back Squat", "Front Squat", "Hack Squat", "Pendulum Squat", "Belt Squat", "Sissy Squat",
                      "Dumbbell Bulgarian Split Squat"]
        let benches = ["Flat Barbell Bench Press", "Smith Machine Bench Press", "Dumbbell Bench Press",
                       "Decline Barbell Bench Press"]
        let inclines = ["Incline Barbell Press", "Incline Dumbbell Press", "Incline Smith Machine Press"]
        let pressdowns = ["Rope Triceps Pressdown", "Cable Triceps Pressdown", "V-Bar Pressdown"]
        add("rdl", ["Barbell Romanian Deadlift", "Dumbbell Single-Leg Romanian Deadlift"])
        for word in ["deadlift", "deadlifting"] { add(word, deadlifts) }
        for word in ["squat", "squatting"] { add(word, squats) }
        add("split squat", ["Dumbbell Bulgarian Split Squat"])
        add("lunge", ["Dumbbell Walking Lunge", "Dumbbell Reverse Lunge"])
        for word in ["bench press", "bench", "benching", "bench pressing"] { add(word, benches) }
        for word in ["flat bench", "flat bench press", "barbell bench", "barbell bench press"] { add(word, [benches[0]]) }
        for word in ["incline bench", "incline bench press", "incline press", "incline benching"] { add(word, inclines) }
        for word in ["incline dumbbell bench", "incline dumbbell bench press"] { add(word, ["Incline Dumbbell Press"]) }
        add("dumbbell bench", ["Dumbbell Bench Press"])
        add("decline bench", ["Decline Barbell Bench Press"])
        add("close grip bench", ["Close-Grip Barbell Bench Press"])
        add("smith bench", ["Smith Machine Bench Press"])
        add("shoulder press", ["Machine Shoulder Press", "Seated Dumbbell Shoulder Press", "Dumbbell Shoulder Press"])
        add("skullcrusher", ["EZ-Bar Skull Crusher"])
        add("ohp", ["Barbell Overhead Press"])
        add("t bar row", ["Chest-Supported T-Bar Row"])
        for word in ["pushdown", "pressdown", "tricep pushdown", "triceps pushdown", "triceps pressdown"] {
            add(word, pressdowns)
        }
        // Family words short enough to offer whole.
        let otherSpellings = ["lateral raise": ["lat raise", "side raise"], "leg curl": ["hamstring curl"],
                              "triceps extension": ["tricep extension"], "fly": ["flies"]]
        for family in ["lateral raise", "calf raise", "leg raise", "leg curl", "preacher curl", "hammer curl",
                       "triceps extension", "upright row", "cable row", "pulldown", "fly", "shrug", "kickback", "pullover"] {
            let members = names.filter { " \(PainWords.tokens($0).joined(separator: " ")) ".contains(" \(family) ") }
            guard !members.isEmpty else { continue }
            for spelling in [family] + (otherSpellings[family] ?? []) { add(spelling, members) }
        }
        // Nicknames last: "leg curls" should offer all three, not the one its nickname points to.
        for (alias, name) in exerciseNameAliasCache.sorted(by: { $0.key < $1.key }) where names.contains(name) {
            add(alias, [name])
        }
        // Longest first; ties in a fixed order so the same note always reads the same way.
        return phrases.map { (tokens: $0.key, lifts: $0.value) }.sorted {
            $0.tokens.count != $1.tokens.count
                ? $0.tokens.count > $1.tokens.count
                : $0.tokens.joined(separator: " ") < $1.tokens.joined(separator: " ")
        }
    }()

    /// True when some clause blames the shoulder in plain words and does not deny it there: "elbow
    /// hurts on skull crushers, shoulders are fine" is not a shoulder report. A wrong yes only makes
    /// pressing choices more careful; it removes nothing.
    static func blamesShoulder(in text: String) -> Bool {
        for sentence in text.components(separatedBy: CharacterSet(charactersIn: ".;!?\n\r")) {
            var previous: [String] = []
            for part in sentence.components(separatedBy: ",") {
                for clause in PainWords.tokens(part).split(whereSeparator: { PainWords.turns.contains($0) }) {
                    let words = Array(clause)
                    var readings = [words] + words.split(separator: "and").map { Array($0) }
                    // "Right shoulder, hurts on bench": the second half has no subject of its own.
                    if let first = words.first, PainWords.isPain(first) { readings.append(previous + words) }
                    if readings.contains(where: { PainWords.blamesShoulder($0) }) { return true }
                    previous = words
                }
            }
        }
        return false
    }
}

private enum PainWords {
    static let pain = ["pain", "hurt", "discomfort", "aggravat", "irritat", "flare", "tweak", "cranky", "bother",
                       "pinch", "injur", "twinge", "nagging", "tendin", "tendon", "inflam", "impinge", "strain", "sprain"]
    static let negations: Set<String> = ["no", "not", "never", "without", "zero", "dont", "doesnt", "didnt", "isnt", "arent", "wasnt", "wont", "havent"]
    static let contractions: Set<String> = ["don", "doesn", "didn", "isn", "aren", "wasn", "hasn", "haven", "won", "wouldn"]
    static let clear: Set<String> = [
        "fine", "ok", "okay", "great", "better",
        "resolved", "healed", "gone", "recovered", "previously", "former", "formerly", "painless"
    ]
    static let relief = ["help", "reliev", "rehab", "improv"]
    static let turns: Set<String> = ["but", "however", "though", "although", "whereas", "except", "unless", "yet", "so", "than", "because"]
    static let shorthand = ["db": "dumbbell", "bb": "barbell"]

    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { shorthand[String($0)] ?? String($0) }
    }

    static func blamesShoulder(_ tokens: [String]) -> Bool {
        let namesIt = tokens.indices.contains { index in
            (tokens[index].hasPrefix("shoulder") || tokens[index].hasPrefix("delt"))
                && !(index + 1 < tokens.count && tokens[index + 1] == "width")
        }
        guard namesIt, clear.isDisjoint(with: tokens),
              !tokens.contains(where: { word in relief.contains { word.hasPrefix($0) } }) else { return false }
        return tokens.indices.contains { index in
            isPain(tokens[index]) && !isDenied(index, in: tokens)
        }
    }

    static func isPain(_ word: String) -> Bool { pain.contains { word.hasPrefix($0) } }

    private static func isDenied(_ index: Int, in tokens: [String]) -> Bool {
        if index + 1 < tokens.count, tokens[index + 1] == "free" { return true }
        // "Won't stop hurting", "hasn't stopped hurting".
        if index > 0, tokens[index - 1].hasPrefix("stop") { return false }
        return (max(0, index - 4)..<index).contains { before in
            // "Can't press without shoulder pain" is a complaint.
            if tokens[before] == "without" { return !(tokens.contains("can") || tokens.contains("cannot") || tokens.contains("cant")) }
            return negations.contains(tokens[before])
                || (tokens[before] == "t" && before > 0 && contractions.contains(tokens[before - 1]))
        }
    }
}

extension BodyAnalysisResult {
    /// Weeks 2-4 are planned from the analysis saved with the program, so an edited pain note did
    /// nothing until the next body analysis. The stored analysis is not touched. The check-in's
    /// "Soreness or pain" is deliberately left as saved: it describes the day of that analysis, and
    /// the check-in has a Clear button (`BodyAnalysisView.clearCheckIn`), so reading its current
    /// value could erase pain the lifter did report. An old analysis saved without its context is
    /// returned unchanged, because there is nowhere to put the note.
    func withPainHistory(_ painHistory: String) -> BodyAnalysisResult {
        guard let context = inputContext else { return self }
        var profile = context.profile
        profile.painHistory = painHistory
        return withInputContext(AnalysisInputContext(
            profile: profile,
            checkIn: context.checkIn,
            progress: context.progress,
            measurements: context.measurements,
            medicalScreening: context.medicalScreening
        ))
    }
}
