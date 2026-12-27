import Foundation

/// Lifts the lifter names as painful in their own saved pain note.
///
/// Until 2026-12-27 a note reading "elbow discomfort on skull crushers" changed nothing about
/// selection: only shoulder reports moved the catalogue, and the skull crusher shipped in all four
/// simulated weeks. A lift marked "Skipped, pain" was already excluded everywhere in planning
/// (`ExerciseHistoryContext.painExercises`), and one repeatedly skipped for equipment was already
/// kept as a last resort (`equipmentSkipExercises`). This feeds those two proven channels instead
/// of adding a third rule for every pass to remember.
///
/// Owner's standing instruction: "Don't attack exercises that I don't mark or talk about hurting."
/// So a lift is touched only when it is NAMED, beside a word for hurting, in a clause that does
/// not deny it. A joint complaint that names no lift changes nothing here.
///
/// Pinned by NamedPainLiftTests.
extension ClaudeService {
    struct NamedPainLifts: Equatable {
        /// Canonical catalogue names left out of new weeks.
        var excluded: Set<String> = []
        /// Canonical catalogue names used only when nothing else covers the muscle.
        var lastResort: Set<String> = []

        var isEmpty: Bool { excluded.isEmpty && lastResort.isEmpty }
    }

    /// What the lifter's own words rule out, plus what the analysis text only makes less preferred.
    ///
    /// `injuryRiskNotes` is written by the AI and often names the lift it RECOMMENDS ("favor
    /// pressdowns over skull crushers"), so it may lower a lift's rank and never remove one.
    func namedPainLifts(from analysis: BodyAnalysisResult) -> NamedPainLifts {
        let own = [
            analysis.inputContext?.profile.painHistory ?? "",
            analysis.inputContext?.checkIn?.sorenessPain ?? ""
        ].map(namedPainLifts(in:))
        let written = namedPainLifts(in: analysis.injuryRiskNotes)

        var result = NamedPainLifts()
        for report in own {
            result.excluded.formUnion(report.excluded)
            result.lastResort.formUnion(report.lastResort)
        }
        result.lastResort.formUnion(written.excluded)
        result.lastResort.formUnion(written.lastResort)
        result.lastResort.subtract(result.excluded)
        return result
    }

    /// The history the planner should use: what was marked in the app plus what the note names.
    /// Returns `history` untouched when the note names no lift, so nil stays nil.
    func exerciseHistory(
        _ history: ExerciseHistoryContext?,
        addingPainNamedIn analysis: BodyAnalysisResult
    ) -> ExerciseHistoryContext? {
        let named = namedPainLifts(from: analysis)
        guard !named.isEmpty else { return history }
        let pain = Set(named.excluded.map(ExerciseWeightEntry.canonicalLookupKey))
            .union(history?.painExercises ?? [])
        let lastResort = Set(named.lastResort.map(ExerciseWeightEntry.canonicalLookupKey))
            .union(history?.equipmentSkipExercises ?? [])
            .subtracting(pain)
        return ExerciseHistoryContext(
            painExercises: pain,
            equipmentSkipExercises: lastResort,
            priorMesocycleExercises: history?.priorMesocycleExercises ?? [],
            mesocycleIndex: history?.mesocycleIndex ?? 0,
            preferredReplacements: history?.preferredReplacements ?? [:],
            recentBlockDaysByStyle: history?.recentBlockDaysByStyle ?? []
        )
    }

    /// Reads one report. Exposed for Settings, which shows the lifter what the note will do.
    func namedPainLifts(in report: String) -> NamedPainLifts {
        var result = NamedPainLifts()
        let sentences = normalizedPriorityText(report)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet(charactersIn: ".;!?\n\r"))
        for sentence in sentences {
            // One clean complaint reads as a whole ("On skull crushers, my elbow hurts"). A
            // sentence that also denies something, turns ("but"), or names an alternative is read
            // clause by clause, so "I had knee pain but squats feel great" spares the squats.
            let whole = priorityTextTokens(sentence)
            let turns = !Self.contrastWords.isDisjoint(with: whole)
            let clauses = turns || Self.deniesOrRedirects(whole) ? painClauses(of: sentence) : [whole]
            for tokens in clauses {
                guard Self.reportsPain(tokens), !Self.deniesOrRedirects(tokens) else { continue }
                let lifts = liftsNamed(in: tokens)
                if Self.isMildOrOccasional(tokens) {
                    result.lastResort.formUnion(lifts.excluded)
                } else {
                    result.excluded.formUnion(lifts.excluded)
                }
                result.lastResort.formUnion(lifts.lastResort)
            }
        }
        result.lastResort.subtract(result.excluded)
        return result
    }

    private func painClauses(of sentence: String) -> [[String]] {
        let breaks = Self.contrastWords.union(["while", "so", "yet"])
        return sentence.components(separatedBy: ",").flatMap { part -> [[String]] in
            var clauses: [[String]] = [[]]
            for token in priorityTextTokens(part) {
                if breaks.contains(token) {
                    clauses.append([])
                } else {
                    clauses[clauses.count - 1].append(token)
                }
            }
            return clauses
        }
    }

    /// Longest name first, each word used once, so "Romanian deadlifts hurt" does not also read as
    /// a bare "deadlift".
    private func liftsNamed(in tokens: [String]) -> NamedPainLifts {
        var used = Array(repeating: false, count: tokens.count)
        var result = NamedPainLifts()
        for entry in Self.painLiftPhrases {
            let length = entry.tokens.count
            guard length > 0, length <= tokens.count else { continue }
            for start in 0...(tokens.count - length) {
                let span = start..<(start + length)
                guard !span.contains(where: { used[$0] }) else { continue }
                let matches = entry.tokens.indices.allSatisfy { offset in
                    let word = tokens[start + offset], wanted = entry.tokens[offset]
                    return word == wanted
                        || (offset == length - 1 && (word == wanted + "s" || word == wanted + "es"))
                }
                guard matches else { continue }
                span.forEach { used[$0] = true }
                result.excluded.formUnion(entry.excluded)
                result.lastResort.formUnion(entry.lastResort)
            }
        }
        return result
    }

    private struct PainLiftPhrase {
        let tokens: [String]
        let excluded: Set<String>
        let lastResort: Set<String>
    }

    /// Every catalogue name and alias, then the bare family words people actually write.
    ///
    /// A bare family word removes the lift it plainly means and only demotes its relatives:
    /// "deadlifts hurt" is about pulling from the floor, and Romanian deadlifts may still be fine.
    private static let painLiftPhrases: [PainLiftPhrase] = {
        func words(_ name: String) -> [String] {
            // "Dip (Assisted or Weighted)" is written "dips".
            let base = name.components(separatedBy: "(").first ?? name
            return base
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
        }
        var phrases: [[String]: PainLiftPhrase] = [:]
        func add(_ phrase: String, excluded: Set<String>, lastResort: Set<String> = []) {
            let tokens = words(phrase)
            guard !tokens.isEmpty, phrases[tokens] == nil else { return }
            phrases[tokens] = PainLiftPhrase(tokens: tokens, excluded: excluded, lastResort: lastResort)
        }
        let catalogue = Set(exerciseMetadataEntriesCache.map(\.canonicalName))
        for name in catalogue.sorted() { add(name, excluded: [name]) }
        for (alias, name) in exerciseNameAliasCache.sorted(by: { $0.key < $1.key }) where catalogue.contains(name) {
            add(alias, excluded: [name])
        }
        let romanian: Set<String> = ["Barbell Romanian Deadlift", "Barbell Stiff-Leg Deadlift",
                                     "Dumbbell Single-Leg Romanian Deadlift"]
        add("rdl", excluded: ["Barbell Romanian Deadlift"], lastResort: ["Dumbbell Single-Leg Romanian Deadlift"])
        add("deadlift", excluded: ["Trap Bar Deadlift", "Barbell Sumo Deadlift"], lastResort: romanian)
        add("deadlifting", excluded: ["Trap Bar Deadlift", "Barbell Sumo Deadlift"], lastResort: romanian)
        let otherSquats: Set<String> = ["Front Squat", "Hack Squat", "Pendulum Squat", "Belt Squat",
                                        "Sissy Squat", "Dumbbell Bulgarian Split Squat"]
        add("squat", excluded: ["Back Squat"], lastResort: otherSquats)
        add("squatting", excluded: ["Back Squat"], lastResort: otherSquats)
        add("split squat", excluded: ["Dumbbell Bulgarian Split Squat"])
        add("lunge", excluded: ["Dumbbell Walking Lunge", "Dumbbell Reverse Lunge"])
        let otherBenches: Set<String> = ["Smith Machine Bench Press", "Dumbbell Bench Press",
                                         "Decline Barbell Bench Press"]
        add("bench press", excluded: ["Flat Barbell Bench Press"], lastResort: otherBenches)
        add("bench", excluded: ["Flat Barbell Bench Press"], lastResort: otherBenches)
        add("benching", excluded: ["Flat Barbell Bench Press"], lastResort: otherBenches)
        // Longest first; ties in a fixed order so the same note always reads the same way.
        return phrases.values.sorted {
            $0.tokens.count != $1.tokens.count
                ? $0.tokens.count > $1.tokens.count
                : $0.tokens.joined(separator: " ") < $1.tokens.joined(separator: " ")
        }
    }()

    // MARK: - Words

    private static let contrastWords: Set<String> = ["but", "however", "though", "although", "whereas", "except", "unless"]

    private static func reportsPain(_ tokens: [String]) -> Bool {
        let stems = ["pain", "hurt", "discomfort", "aggravat", "irritat", "flare", "tweak", "cranky",
                     "bother", "pinch", "injur", "twinge", "nagging"]
        if tokens.contains(where: { token in stems.contains { token.hasPrefix($0) } }) { return true }
        // "Sore" and "achy" usually mean ordinary muscle soreness ("legs sore from RDLs"), which is
        // no reason to drop a lift. They count only about a joint with little muscle of its own.
        let soft = ["sore", "ache", "achy", "aching", "tender"]
        let joints = ["elbow", "knee", "wrist", "ankle", "tendon", "joint"]
        return tokens.contains { token in soft.contains { token.hasPrefix($0) } }
            && tokens.contains { token in joints.contains { token.hasPrefix($0) } }
    }

    /// The words deny the pain, put it in the past, or name what is done INSTEAD.
    private static func deniesOrRedirects(_ tokens: [String]) -> Bool {
        let present = Set(tokens)
        // "Can't do skull crushers without pain" is a complaint, not a denial.
        if present.contains("without"),
           present.contains("cannot") || present.contains("cant") || hasPair(tokens, "can", "t") || hasPair(tokens, "can", "not") {
            return false
        }
        let markers: Set<String> = [
            "no", "not", "don", "dont", "doesn", "doesnt", "didn", "didnt", "isn", "isnt", "aren", "arent",
            "never", "without", "painless", "fine", "ok", "okay", "great", "better",
            "resolved", "healed", "gone", "recovered", "previously", "former", "formerly",
            "instead", "use", "using", "prefer", "favor", "favour", "swap", "swapped", "replace",
            "replaced", "switch", "switched", "substitute", "substituted", "choose", "rather"
        ]
        // Pairs, because the single words are ordinary: "free weight squats", "good mornings",
        // "past parallel".
        return !present.isDisjoint(with: markers)
            || hasPair(tokens, "used", "to")
            || hasPair(tokens, "pain", "free")
            || hasPair(tokens, "feel", "good") || hasPair(tokens, "feels", "good")
            || hasPair(tokens, "the", "past")
    }

    private static func isMildOrOccasional(_ tokens: [String]) -> Bool {
        !Set(tokens).isDisjoint(with: [
            "occasional", "occasionally", "sometimes", "mild", "mildly", "slight", "slightly", "minor",
            "little", "bit", "rare", "rarely", "monitor"
        ])
    }

    private static func hasPair(_ tokens: [String], _ first: String, _ second: String) -> Bool {
        zip(tokens, tokens.dropFirst()).contains { $0 == first && $1 == second }
    }
}

extension BodyAnalysisResult {
    /// The same analysis with the Settings pain note as it reads today.
    ///
    /// Weeks 2-4 are planned from the analysis saved with the program, so an edited pain note did
    /// nothing until the next body analysis. The stored analysis is not touched. The check-in's
    /// "Soreness or pain" is deliberately left as saved: it describes the day of that analysis, and
    /// the check-in has a Clear button (`BodyAnalysisView.clearCheckIn`), so reading its current
    /// value could erase pain the lifter did report. An old analysis saved without its context is returned unchanged,
    /// because there is nowhere to put the note.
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
