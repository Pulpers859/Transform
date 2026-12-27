import Foundation

/// Lifts the lifter names as painful in the Settings pain note.
///
/// Until 2026-12-27 a note reading "elbow discomfort on skull crushers" changed nothing about
/// selection: only shoulder reports moved the catalogue, and the skull crusher shipped in all four
/// simulated weeks. A lift marked "Skipped, pain" was already excluded everywhere in planning
/// (`ExerciseHistoryContext.painExercises`), and one repeatedly skipped for equipment was already
/// kept as a last resort (`equipmentSkipExercises`). This feeds those two proven channels instead
/// of adding a third rule for every pass to remember.
///
/// Owner's standing instruction: "Don't attack exercises that I don't mark or talk about hurting."
/// So the note is read clause by clause, and a lift is touched only when its own clause (or one that
/// plainly refers to it) blames or avoids it. The first version matched words across the whole
/// sentence; an independent audit found it removed flat bench for "incline bench hurts" and face
/// pulls for "face pulls help my shoulder pain". Reading free text will still miss phrasings. A miss
/// changes nothing, and Settings shows what was understood.
///
/// Only the lifter's own Settings note is read. The analysis text is written by the AI, which often
/// names the lift it recommends, and neither it nor the old check-in is visible where the lifter
/// could see why a lift disappeared.
///
/// Pinned by NamedPainLiftTests.
extension ClaudeService {
    struct NamedPainLifts: Equatable {
        /// Canonical catalogue names left out of new weeks.
        var excluded: Set<String> = []
        /// Canonical catalogue names used only when nothing else covers the muscle.
        var lastResort: Set<String> = []
        /// Words that blame a whole family ("lateral raise"), where guessing one version would be
        /// wrong. They change nothing; Settings asks for the exact exercise.
        var unclear: Set<String> = []
    }

    /// The history the planner should use: what was marked in the app plus what the note names.
    /// Returns `history` untouched when the note names no lift, so nil stays nil.
    func exerciseHistory(_ history: ExerciseHistoryContext?, addingPainNamedIn note: String) -> ExerciseHistoryContext? {
        let named = namedPainLifts(in: note)
        guard !named.excluded.isEmpty || !named.lastResort.isEmpty else { return history }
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

    /// Reads one note. Also used by Settings, to show the lifter what the note will do.
    func namedPainLifts(in note: String) -> NamedPainLifts {
        var result = NamedPainLifts()
        func take(_ clause: PainClause, mild: Bool = false) {
            if mild || clause.isMild {
                result.lastResort.formUnion(clause.lifts.excluded)
            } else {
                result.excluded.formUnion(clause.lifts.excluded)
            }
            result.lastResort.formUnion(clause.lifts.lastResort)
            result.unclear.formUnion(clause.lifts.unclear)
        }

        let sentences = normalizedPriorityText(note).components(separatedBy: CharacterSet(charactersIn: ".;!?\n\r"))
        for sentence in sentences {
            let clauses = Self.painClauses(of: sentence)
            for (index, clause) in clauses.enumerated() {
                if clause.namesLift && (clause.hurts || clause.avoids) { take(clause) }
                guard clause.hurts else { continue }
                // Backwards: "On skull crushers, my elbow hurts", "No skull crushers, they hurt my
                // elbow", and the front of a list, "Skull crushers, pushdowns and dips hurt".
                var isAdjacent = true
                var brokeAtATurn = clause.followsATurn
                for before in clauses.prefix(index).reversed() where !clause.namesLift || clause.opensWithLift {
                    guard before.namesLift, !before.hurts, !before.isClear, !before.deniesPain else { break }
                    let isReferredTo = isAdjacent && !clause.namesLift
                    let isSameList = before.isOnlyLifts && (isReferredTo || !brokeAtATurn)
                    guard isSameList || (isReferredTo && !PainWords.pronouns.isDisjoint(with: clause.tokens)) else { break }
                    take(before, mild: clause.isMild)
                    isAdjacent = false
                    brokeAtATurn = before.followsATurn
                }
                // "Elbow pain on skull crushers, preacher curls and dips" and "worse with deadlifts".
                for next in clauses.dropFirst(index + 1) {
                    guard next.namesLift, !next.hurts, !next.isClear, !next.deniesPain else { break }
                    let continuesTheList = next.isOnlyLifts && !next.followsATurn
                        && (!clause.namesLift || clause.endsWithLift)
                    let isSingledOut = !clause.namesLift && !PainWords.worse.isDisjoint(with: next.tokens)
                    guard continuesTheList || isSingledOut else { break }
                    take(next, mild: clause.isMild)
                }
            }
        }
        result.lastResort.subtract(result.excluded)
        return result
    }

    /// True when some clause of the text blames one of `areaPrefixes` ("shoulder") in plain words.
    /// Deliberately does not look up lifts: selection asks this inside its sort comparators.
    static func painNoteBlames(areaPrefixes: [String], in text: String) -> Bool {
        for sentence in text.components(separatedBy: CharacterSet(charactersIn: ".;!?\n\r")) {
            for (tokens, _) in PainWords.clauses(of: sentence) {
                let halves = tokens.split(separator: "and").map { Array($0) }
                for part in [tokens] + (halves.count > 1 ? halves : []) {
                    guard part.contains(where: { word in areaPrefixes.contains { word.hasPrefix($0) } }) else { continue }
                    let clause = PainClause(tokens: part, lifts: NamedPainLifts(), spans: [], followsATurn: false)
                    if clause.hurts { return true }
                }
            }
        }
        return false
    }

    private static func painClauses(of sentence: String) -> [PainClause] {
        PainWords.clauses(of: sentence).flatMap { tokens, followsATurn -> [PainClause] in
            let whole = readClause(tokens, followsATurn: followsATurn)
            // "Skull crushers hurt and rope pushdowns are fine" is two statements; "squats and
            // lunges are fine" is one. Split at "and" only when the halves really disagree.
            guard whole.namesLift, whole.isClear || whole.deniesPain, tokens.contains("and") else { return [whole] }
            let halves = tokens.split(separator: "and").map { readClause(Array($0), followsATurn: true) }
            let disagree = halves.contains(where: \.hurts) && halves.contains { $0.isClear || $0.deniesPain }
            return disagree ? halves : [whole]
        }
    }

    /// Longest name first, each word used once, so "Romanian deadlifts hurt" does not also read as
    /// a bare "deadlift" and "incline bench" does not read as "bench".
    private static func readClause(_ tokens: [String], followsATurn: Bool) -> PainClause {
        var used = Array(repeating: false, count: tokens.count)
        var lifts = NamedPainLifts()
        var spans: [Range<Int>] = []
        func scan(_ phrase: [String], _ found: () -> Void) {
            guard !phrase.isEmpty, phrase.count <= tokens.count else { return }
            for start in 0...(tokens.count - phrase.count) {
                let span = start..<(start + phrase.count)
                guard !span.contains(where: { used[$0] }) else { continue }
                let matches = phrase.indices.allSatisfy { offset in
                    let word = tokens[start + offset], wanted = phrase[offset]
                    return word == wanted
                        || (offset == phrase.count - 1 && (word == wanted + "s" || word == wanted + "es"))
                }
                guard matches else { continue }
                span.forEach { used[$0] = true }
                spans.append(span)
                // "Front squats, not back squats": the second one is the lift that is fine.
                let isContrasted = start > 0 && tokens[start - 1] == "not" && !(start > 1 && tokens[start - 2] == "can")
                if !isContrasted { found() }
            }
        }
        for phrase in painLiftPhrases {
            scan(phrase.tokens) {
                lifts.excluded.formUnion(phrase.excluded)
                lifts.lastResort.formUnion(phrase.lastResort)
            }
        }
        for family in PainWords.unclearFamilies {
            scan(family.components(separatedBy: " ")) { lifts.unclear.insert(family) }
        }
        return PainClause(tokens: tokens, lifts: lifts, spans: spans, followsATurn: followsATurn)
    }

    private struct PainLiftPhrase {
        let tokens: [String]
        let excluded: Set<String>
        let lastResort: Set<String>
    }

    /// Every catalogue name and alias, then the bare words people actually write.
    ///
    /// A bare word removes the lift it plainly means and only demotes its relatives: "deadlifts
    /// hurt" is about pulling from the floor, and Romanian deadlifts may still be fine.
    private static let painLiftPhrases: [PainLiftPhrase] = {
        var phrases: [[String]: PainLiftPhrase] = [:]
        func add(_ phrase: String, _ excluded: [String], lastResort: [String] = []) {
            // "Dip (Assisted or Weighted)" is written "dips", and "Pull-Up" also "pullup".
            let base = phrase.components(separatedBy: "(").first ?? phrase
            for spelling in [base, base.replacingOccurrences(of: "-", with: "")] {
                let tokens = PainWords.tokens(spelling)
                guard !tokens.isEmpty, phrases[tokens] == nil else { continue }
                phrases[tokens] = PainLiftPhrase(tokens: tokens, excluded: Set(excluded), lastResort: Set(lastResort))
            }
        }
        let catalogue = Set(exerciseMetadataEntriesCache.map(\.canonicalName))
        for name in catalogue.sorted() { add(name, [name]) }
        for (alias, name) in exerciseNameAliasCache.sorted(by: { $0.key < $1.key }) where catalogue.contains(name) {
            add(alias, [name])
        }

        let floorPulls = ["Trap Bar Deadlift", "Barbell Sumo Deadlift"]
        let hinges = ["Barbell Romanian Deadlift", "Barbell Stiff-Leg Deadlift", "Dumbbell Single-Leg Romanian Deadlift"]
        let otherSquats = ["Front Squat", "Hack Squat", "Pendulum Squat", "Belt Squat", "Sissy Squat",
                           "Dumbbell Bulgarian Split Squat"]
        let flatBench = "Flat Barbell Bench Press"
        let otherBenches = ["Smith Machine Bench Press", "Dumbbell Bench Press", "Decline Barbell Bench Press"]
        let otherInclines = ["Incline Dumbbell Press", "Incline Smith Machine Press"]
        let pressdowns = ["Rope Triceps Pressdown", "Cable Triceps Pressdown", "V-Bar Pressdown"]
        add("rdl", ["Barbell Romanian Deadlift"], lastResort: ["Dumbbell Single-Leg Romanian Deadlift"])
        for word in ["deadlift", "deadlifting"] { add(word, floorPulls, lastResort: hinges) }
        for word in ["squat", "squatting"] { add(word, ["Back Squat"], lastResort: otherSquats) }
        add("split squat", ["Dumbbell Bulgarian Split Squat"])
        add("lunge", ["Dumbbell Walking Lunge", "Dumbbell Reverse Lunge"])
        for word in ["bench press", "bench", "benching", "bench pressing"] { add(word, [flatBench], lastResort: otherBenches) }
        for word in ["flat bench", "flat bench press", "barbell bench", "barbell bench press"] { add(word, [flatBench]) }
        for word in ["incline bench", "incline bench press", "incline press", "incline benching"] {
            add(word, ["Incline Barbell Press"], lastResort: otherInclines)
        }
        for word in ["incline dumbbell bench", "incline dumbbell bench press"] { add(word, ["Incline Dumbbell Press"]) }
        add("dumbbell bench", ["Dumbbell Bench Press"])
        add("decline bench", ["Decline Barbell Bench Press"])
        add("close grip bench", ["Close-Grip Barbell Bench Press"])
        add("smith bench", ["Smith Machine Bench Press"])
        add("shoulder press", ["Machine Shoulder Press", "Seated Dumbbell Shoulder Press", "Dumbbell Shoulder Press"])
        add("upright row", ["Cable Upright Row"])
        add("cable row", ["Seated Cable Row"])
        add("skullcrusher", ["EZ-Bar Skull Crusher"])
        for word in ["pushdown", "pressdown", "tricep pushdown", "triceps pushdown", "triceps pressdown"] {
            add(word, pressdowns)
        }
        // Longest first; ties in a fixed order so the same note always reads the same way.
        return phrases.values.sorted {
            $0.tokens.count != $1.tokens.count
                ? $0.tokens.count > $1.tokens.count
                : $0.tokens.joined(separator: " ") < $1.tokens.joined(separator: " ")
        }
    }()
}

/// One statement of a pain note: the lifts it names and what it says about them.
private struct PainClause {
    let tokens: [String]
    let lifts: ClaudeService.NamedPainLifts
    /// The clause began at "but", "so", "than" and the like, so it is not a list carrying on.
    let followsATurn: Bool
    let namesLift: Bool
    /// Pain, past, relieved, or replaced by something else: whatever is named here is not to blame.
    let isClear: Bool
    /// The pain itself is denied ("no pain on rows"), as opposed to the lift ("no rows").
    let deniesPain: Bool
    let hurts: Bool
    let avoids: Bool
    let isMild: Bool
    /// The lift comes before the pain ("dips hurt"), so a list before it may share the blame; after
    /// it ("pain on dips"), a list that follows may. "I do squats and bench, my knee hurts on
    /// lunges" therefore spares the first two.
    let opensWithLift: Bool
    let endsWithLift: Bool
    /// Nothing but lift names and joining words.
    let isOnlyLifts: Bool

    init(tokens: [String], lifts: ClaudeService.NamedPainLifts, spans: [Range<Int>], followsATurn: Bool) {
        self.tokens = tokens
        self.lifts = lifts
        self.followsATurn = followsATurn
        namesLift = !spans.isEmpty

        let present = Set(tokens)
        func inLift(_ index: Int) -> Bool { spans.contains { $0.contains(index) } }
        func has(_ pair: (String, String)) -> Bool {
            zip(tokens, tokens.dropFirst()).contains { $0 == pair.0 && $1 == pair.1 }
        }
        func starts(_ word: String, _ stems: [String]) -> Bool { stems.contains { word.hasPrefix($0) } }

        // "Sore" and "achy" usually mean ordinary muscle soreness ("legs sore from RDLs"), which is
        // no reason to drop a lift. They count only beside a joint with little muscle of its own.
        let namesJoint = tokens.contains { starts($0, PainWords.joints) }
        let painIndices = tokens.indices.filter { index in
            !inLift(index) && tokens[index] != "painless"
                && (starts(tokens[index], PainWords.pain) || (namesJoint && starts(tokens[index], PainWords.soreness)))
        }
        let cannot = present.contains("cannot") || present.contains("cant") || has(("can", "t")) || has(("can", "not"))
        let negations = tokens.indices.filter { index in
            PainWords.negations.contains(tokens[index])
                || (tokens[index] == "t" && index > 0 && PainWords.contractions.contains(tokens[index - 1]))
        }
        func isDenied(_ pain: Int) -> Bool {
            if pain + 1 < tokens.count, tokens[pain + 1] == "free" { return true }
            return negations.contains { negation in
                guard negation < pain, pain - negation <= 4 else { return false }
                // "Can't do skull crushers without pain" is a complaint.
                if tokens[negation] == "without", cannot { return false }
                if tokens[negation] == "not", negation > 0, tokens[negation - 1] == "can" { return false }
                guard let lift = spans.first(where: { $0.lowerBound > negation && $0.upperBound <= pain }) else { return true }
                // "No skull crushers, they hurt" refuses the lift; "no squat pain" denies the pain.
                return tokens[negation] == "no" && lift.lowerBound == negation + 1 && lift.upperBound == pain
            }
        }
        deniesPain = painIndices.contains(where: isDenied)

        let datesTheProblem = tokens.contains { $0.count == 4 && ($0.hasPrefix("19") || $0.hasPrefix("20")) && Int($0) != nil }
            && present.isDisjoint(with: ["since", "still"])
        let clear = !present.isDisjoint(with: PainWords.clear)
            || tokens.contains { starts($0, PainWords.relief) }
            || datesTheProblem
            || PainWords.clearPairs.contains(where: has)
        isClear = clear
        let firstPain = painIndices.first { !isDenied($0) }
        hurts = !clear && firstPain != nil
        let liftStarts = spans.map(\.lowerBound)
        opensWithLift = firstPain.map { pain in liftStarts.contains { $0 < pain } } ?? false
        endsWithLift = firstPain.map { pain in liftStarts.contains { $0 > pain } } ?? false

        let refusesALift = spans.contains { span in
            let before = Array(tokens[..<span.lowerBound].suffix(3))
            return before.last == "no" || Array(before.suffix(2)) == ["no", "more"]
                || before == ["don", "t", "do"] || Array(before.suffix(2)) == ["dont", "do"]
        }
        avoids = !spans.isEmpty && !clear && !deniesPain
            && (cannot || refusesALift || !present.isDisjoint(with: PainWords.avoiding))
        isMild = !present.isDisjoint(with: PainWords.mild)
        isOnlyLifts = !spans.isEmpty && tokens.indices.allSatisfy { inLift($0) || PainWords.joining.contains(tokens[$0]) }
    }
}

private enum PainWords {
    static let pain = ["pain", "hurt", "discomfort", "aggravat", "irritat", "flare", "tweak", "cranky", "bother",
                       "pinch", "injur", "twinge", "nagging", "tendin", "tendon", "inflam", "impinge", "strain", "sprain"]
    static let soreness = ["sore", "ache", "achy", "aching", "tender"]
    static let joints = ["elbow", "knee", "wrist", "ankle", "tendon", "joint"]
    static let negations: Set<String> = ["no", "not", "never", "without", "zero", "dont", "doesnt", "didnt", "isnt", "arent", "wasnt"]
    static let contractions: Set<String> = ["don", "doesn", "didn", "isn", "aren", "wasn", "hasn"]
    static let clear: Set<String> = [
        "fine", "ok", "okay", "great", "better", "strong",
        "resolved", "healed", "gone", "recovered", "previously", "former", "formerly", "ago", "painless",
        "instead", "use", "using", "prefer", "favor", "favour", "choose", "rather"
    ]
    static let relief = ["help", "reliev", "rehab", "improv", "swap", "replac", "switch", "substitut"]
    /// Pairs, because the single words are ordinary: "good mornings", "past parallel", "free weights".
    static let clearPairs: [(String, String)] = [
        ("used", "to"), ("feel", "good"), ("feels", "good"), ("the", "past"), ("last", "year"), ("pain", "free")
    ]
    static let avoiding: Set<String> = ["avoid", "avoiding", "avoided", "skip", "skipping", "stop", "stopped"]
    static let worse: Set<String> = ["worse", "worst", "especially", "mostly", "mainly", "particularly", "avoid"]
    static let mild: Set<String> = [
        "occasional", "occasionally", "sometimes", "mild", "mildly", "slight", "slightly", "minor",
        "little", "bit", "rare", "rarely", "monitor"
    ]
    static let pronouns: Set<String> = ["they", "it", "these", "those", "that", "them", "this", "both"]
    static let joining: Set<String> = [
        "on", "with", "during", "after", "when", "doing", "from", "i", "do", "no", "don", "t", "dont", "and", "or",
        "also", "plus", "the", "my", "any", "heavy", "especially", "both", "either", "all", "more"
    ]
    static let turns: Set<String> = ["but", "however", "though", "although", "whereas", "except", "unless", "yet", "so", "than"]
    static let unclearFamilies = ["lateral raise", "calf raise", "side raise", "leg raise", "row", "curl", "press",
                                  "pulldown", "fly", "shrug", "kickback", "extension", "pullover"]
    static let shorthand = ["db": "dumbbell", "bb": "barbell"]

    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { shorthand[String($0)] ?? String($0) }
    }

    /// Splits at commas and at words that turn the sentence.
    static func clauses(of sentence: String) -> [(tokens: [String], followsATurn: Bool)] {
        sentence.components(separatedBy: ",").flatMap { part -> [(tokens: [String], followsATurn: Bool)] in
            var clauses: [(tokens: [String], followsATurn: Bool)] = [([], false)]
            for token in tokens(part) {
                if turns.contains(token) {
                    clauses.append(([], true))
                } else {
                    clauses[clauses.count - 1].tokens.append(token)
                }
            }
            return clauses.filter { !$0.tokens.isEmpty }
        }
    }
}
