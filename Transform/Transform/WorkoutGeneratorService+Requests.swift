import Foundation

extension ClaudeService {
    // MARK: - Request Builders (tool_use / structured output)

    func workoutRequestContext(
        phase: String,
        weekNumber: Int,
        analysisContext: String,
        previousWeekReference: String?,
        systemPrompt: String,
        userPrompt: String
    ) -> AnthropicRequestContext {
        var metrics: [String: Int] = [
            "analysis_chars": analysisContext.count,
            "system_chars": systemPrompt.count,
            "user_chars": userPrompt.count
        ]

        if let previousWeekReference {
            metrics["previous_reference_chars"] = previousWeekReference.count
        }

        return AnthropicRequestContext(
            feature: "workout",
            phase: phase,
            weekNumber: weekNumber,
            metrics: metrics
        )
    }

    /// Model + token + timeout configuration per generation phase.
    struct GenerationConfig {
        let model: String
        let maxTokens: Int
        let timeout: TimeInterval
    }

    var weekOneConfig: GenerationConfig {
        // Week 1 is the highest-leverage planning pass, so keep Opus for deeper reasoning.
        // The latency fix comes from tighter prompt/output budgets, not from downgrading the model.
        // 300s, matching the session's request ceiling. This is NOT a bigger request than a
        // later week — every generation emits exactly one 7-day week, and the training intent,
        // blueprint and exercise menu are all computed deterministically before the call. It is
        // the SLOWEST request because it is the only one that runs on Opus rather than the lite
        // model, against the same 8192-token budget, and it is the call that timed out in use.
        GenerationConfig(model: Config.claudeModel, maxTokens: 8192, timeout: 300)
    }

    var nextWeekConfig: GenerationConfig {
        // Weeks 2-4 progress the Week 1 foundation — Sonnet is fast and strong.
        GenerationConfig(model: Config.claudeModelLite, maxTokens: 8192, timeout: 180)
    }

    /// Tool names that the structured-output flow uses.
    var programToolName: String { "emit_workout_program" }
    var weekToolName: String { "emit_workout_week" }

    /// Anthropic caches a request PREFIX, and the prefix order is tools → system → messages.
    /// A breakpoint on the system block therefore already covers the tool schema; the extra
    /// breakpoint this used to carry on the tool itself only defined a shorter prefix that
    /// nothing ever requested on its own, and the tool block alone sits under the minimum
    /// cacheable length, so it was a cache write that could never be read.
    ///
    /// There are now TWO breakpoints, and the second is the one that matters. The system block
    /// runs ~5.5K characters; the user block carries the whole body analysis at ~26K, so roughly
    /// three quarters of every request's input used to be paid for at full price on each parallel
    /// candidate and again on every retry. Both prefixes clear the 1024-token minimum that Opus
    /// 4.8 and Sonnet 4.6 both impose, so neither is a write that silently never caches.
    ///
    /// This paragraph used to end "the parallel candidates fire simultaneously and cannot see
    /// each other's write", and treated that as fixed. It was the right observation and the wrong
    /// conclusion: simultaneity is a scheduling choice, not a constraint. Two requests sharing a
    /// prefix that start together BOTH miss and both pay the 1.25x write premium — strictly worse
    /// than not caching at all. `ClaudeService.candidateCacheStagger` delays candidate 2 by a few
    /// seconds so it reads instead, which is what turns the write premium into a saving.
    ///
    /// Still true and still deliberate: the week tool schema pins `dayNumber` to the week's own
    /// day range, so the prefix differs from week to week by construction. Keeping the schema
    /// exact is the right trade — a loose `dayNumber` would move a cheap schema guarantee into a
    /// paid validator correction. The correction pass still reads the system entry seconds later;
    /// it carries the validator findings in its user prompt, so it diverges at the second
    /// breakpoint and only reads the first, which costs nothing and is the expected shape.
    func structuredRequestBody(
        config: GenerationConfig,
        systemPrompt: String,
        userPrompt: String,
        toolName: String,
        toolSchema: [String: Any]
    ) -> [String: Any] {
        let tool: [String: Any] = [
            "name": toolName,
            "description": "Emit the workout program in the required structured shape. Always call this tool; never respond with free text.",
            "input_schema": toolSchema
        ]

        let cachedSystem: [[String: Any]] = [
            [
                "type": "text",
                "text": systemPrompt,
                "cache_control": ["type": "ephemeral"]
            ]
        ]

        // The user prompt is cached too, and it is the half that matters: the system prompt runs
        // ~5.5K characters while this one carries the whole body analysis at ~26K, so roughly
        // three quarters of every request's input was being paid for at full price on each of the
        // parallel candidates and on every retry.
        //
        // Safe to cache as one block because the candidates send a byte-identical body — the task
        // group captures ONE `requestBody` and hands the same value to every task — so there is no
        // per-request tail here that would sit after the breakpoint and invalidate it. If a
        // per-candidate nonce or timestamp is ever added to this prompt, it must go AFTER this
        // block or caching silently stops paying and nothing announces it.
        //
        // Caching is only worth the write premium if something later READS the entry, which is
        // why `ClaudeService.candidateCacheStagger` exists. Read the note there before removing it.
        let cachedUser: [[String: Any]] = [
            [
                "type": "text",
                "text": userPrompt,
                "cache_control": ["type": "ephemeral"]
            ]
        ]

        return [
            "model": config.model,
            "max_tokens": config.maxTokens,
            "system": cachedSystem,
            "tools": [tool],
            "tool_choice": ["type": "tool", "name": toolName],
            "messages": [
                ["role": "user", "content": cachedUser]
            ]
        ]
    }

    /// The correction pass reuses the ORIGINAL system prompt verbatim, with its own framing
    /// moved into the user message.
    ///
    /// Two reasons, and the cost one is the smaller of them. It used to substitute a four-line
    /// stand-in system prompt, which meant the repair call was asked to "preserve everything
    /// that was already good" while no longer being shown the coaching contract that defined
    /// good — the voice rules, the execution-only note policy, the menu lock, the postural
    /// guidance. Keeping the real system prompt means the correction is judged against the same
    /// standard that produced the payload. It also makes the request share a prefix with the
    /// call it is repairing, so this second request reads the cache the first one wrote instead
    /// of writing another entry of its own.
    func correctionRequestBody(
        config: GenerationConfig,
        systemPrompt: String,
        toolName: String,
        toolSchema: [String: Any],
        issues: [String],
        menuLocked: Bool,
        context: String,
        originalUserPrompt: String,
        previousPayloadJSON: String? = nil
    ) -> [String: Any] {
        // Only the findings this pass is actually allowed to repair reach the model.
        //
        // The callers hand over the candidate's WHOLE issue list, warnings included, and that was
        // fine while every tactic was a note rewrite. It stopped being fine the moment a tactic
        // said "remove the least valuable movement": under a locked menu the two crowding findings
        // are demoted to warnings precisely because the model may not touch exercise selection,
        // yet they still arrived in this list and still matched that tactic. The model would then
        // be told, in the same prompt, to keep the menu exactly and to delete a movement from it.
        // Obeying costs a menu-mismatch finding — or a day under the five-exercise floor, which is
        // a hard failure — and the paid candidates plus the paid correction call are all discarded.
        // That is the exact failure the demotion existed to prevent, re-entered from the other end.
        //
        // Asking for something unrepairable is never free even without a dangerous tactic: the
        // prompt says "fix ONLY the listed issues", so an unfixable entry either wastes the call
        // or invites an illegal edit.
        //
        // The predicate is `isDemotedByMenuLock`, the same function `validationDisposition` uses
        // to assign the tier. That shared call is the fix for an audit finding: this used to ask
        // its own question — "was it correction-worthy unlocked and is it not now" — which is a
        // DIFFERENT set, and wrong in both directions. It dropped "exceeds its per-session
        // direct-set cap", which is in the hard-failure list as well as the correction-worthy one
        // and is therefore promoted rather than demoted under lock, and it kept "receives zero
        // direct sets this week", a real demotion that was never correction-worthy unlocked. The
        // second is reachable in production and hands the model a finding whose only repair is
        // adding an exercise to a menu it was just told to copy exactly.
        //
        // Narrow on purpose. Filtering on "not `.correctionPass`" would be simpler and worse: it
        // would also drop warnings the model DOES own under lock, and a rep-band leap is a free
        // fix while the call is already paid for.
        //
        // The fallback still matters for the debug paths, which call this whenever the issue list
        // is non-empty rather than only when something repairable is in it. When nothing survives
        // the filter, send what we were given rather than a correction request with no issues.
        let repairable = issues.filter { issue in
            guard menuLocked else { return true }
            if isDemotedByMenuLock(issue) { return false }
            // The demotion list alone was not the whole question, and the gap was live: all ten
            // `acceptableWarningIssuePatterns` survived it, because the two lists share no
            // entry. A correction pass only runs when the candidate ALSO carries a
            // correction-worthy finding, so those warnings rode along into the paid prompt —
            // which tells the model "fix ONLY the listed issues" and "the listed validator
            // issues are not optional" — and nine of the ten can only be satisfied by adding
            // or swapping an exercise, or by changing a set count the allocator owns. Both are
            // forbidden under the lock the same prompt just imposed. The model then either
            // ignored the instruction, or obeyed it and broke the menu, which fails validation
            // outright and throws away the paid correction as well as the paid candidate.
            //
            // So the question is ownership, not demotion: does the model control the field
            // this finding is about? Correction-worthy findings are already model-owned by
            // construction; among the warnings only the allow-list is.
            // Keyed on the EXPLICIT warning list, deliberately, and NOT on
            // `validationDisposition(...) == .acceptableWarning`. Those are not the same set.
            // Under menu lock the disposition's inverted default sends every UNCLASSIFIED
            // finding to `.acceptableWarning` as well, and an unclassified finding must still
            // be sent: nobody has reasoned about it, so nobody can say the model cannot fix
            // it, and `testACorrectionPassWithNoClassifiedFindingStillSendsIt` pins that
            // contract. A first version of this filter asked the disposition and silently
            // dropped those findings whenever they arrived beside a repairable one — which is
            // the only way they ever reach this filter at all, since a lone warning leaves
            // `repairable` empty and falls back to the full list. That combination had no
            // test, so it went green.
            if matchesValidationIssue(issue, patterns: acceptableWarningIssuePatterns) {
                return matchesValidationIssue(issue, patterns: modelOwnedAcceptableWarningPatterns)
            }
            return true
        }
        let targetedIssues = repairable.isEmpty ? issues : repairable
        let issueBlock = targetedIssues.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let tacticBlock = correctionTactics(for: targetedIssues)

        // Without the previous payload the model regenerates blind and "preserve everything
        // that was already good" is unenforceable — corrections drift instead of converging.
        let previousPayloadBlock = previousPayloadJSON
            .map { payload in
                """

                Your previous tool output (repair THIS payload — fix only the listed issues, keep everything else identical):
                \(payload)
                """
            } ?? ""

        let userPrompt = """
        CORRECTION PASS. Your previous call to \(toolName) did not satisfy the coaching intent.
        Every rule in your system instructions still applies unchanged. Call the tool again and
        fix ONLY the listed issues while preserving everything that was already good — do not
        change the overall programming logic or the ties to the user's body analysis.

        Issues to correct (preserve everything else):
        \(issueBlock)

        Repair rules for this correction pass:
        \(tacticBlock)
        \(previousPayloadBlock)

        Original assignment (for reference):
        \(originalUserPrompt)

        Analysis context (north star — do not drift from this):
        \(context)
        """

        return structuredRequestBody(
            config: config,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            toolName: toolName,
            toolSchema: toolSchema
        )
    }

    func correctionTactics(for issues: [String]) -> String {
        var rules: [String] = [
            "- Preserve the program's real strengths, but the listed validator issues are not optional."
        ]
        if issues.contains(where: { $0.contains("is not clearly adapted to the shoulder risk") }) {
            rules.append("- Rewrite ONLY each implicated overhead exercise's note with explicit symptom-limited range or stopping guidance: keep the movement pain free and stop if shoulder pain or pinching occurs. Grip labels, shoulder-friendly claims and day warm-ups alone do not satisfy this requirement. Preserve the locked names, order and sets; do not instruct continuing through symptoms.")
        }

        if issues.contains(where: { $0.contains("contradicts the app's logged progression verdict") }) {
            rules.append("- Rewrite only the flagged coaching cue text so it agrees with the app's logged progression verdict quoted in the issue. Do not change sets, reps, or exercises to resolve a cue contradiction.")
        }

        if issues.contains(where: { $0.contains("notes contain load/rep progression instructions") }) {
            rules.append("- Rewrite ONLY the flagged exercise's note so it is execution-only: a form/setup cue plus a control, ROM, or bracing cue. Remove every load- or rep-progression phrase; if that note stated working-set effort, move it to the structured targetRIR field. Change nothing else about that exercise.")
        }

        // Reachable only with exercise selection in play, and that is enforced by the filter in
        // `correctionRequestBody`, NOT by the demotion on its own. The comment here used to claim
        // the demotion was enough. It was not, and the gap was this instruction's alone to answer
        // for: demotion only decides whether a finding BUYS a correction call, while the callers
        // still handed the whole issue list to this function, so a demoted crowding finding riding
        // alongside any repairable one matched this rule and told a locked model to delete a
        // movement from a menu it had just been told to copy exactly.
        //
        // The instruction it replaces said to "correct excessive rest periods", which could not
        // work for either finding — one counts exercises, the other sums `fatigueContribution`,
        // which reads only `fatigueCost` and `sets`. Rest is an input to neither, and cutting it
        // to satisfy a load finding is the back door this change closed in the system prompt.
        if issues.contains(where: { $0.contains("too crowded") || $0.contains("fatigue load") }) {
            rules.append("- That day holds too much work. Remove the single least valuable movement from it — the one furthest from the day's stated focus and the week's priorities — and leave every other exercise, its set count and its rest period exactly as given. Do NOT shorten rest to compensate: rest is not what the finding measures, and cutting it degrades the sets without reducing the load.")
        }

        if issues.contains(where: { $0.contains("Pre-Selected Exercise Menu") }) {
            rules.append("- The Pre-Selected Exercise Menu is locked. Use the exact exercise names, order, and set counts for each listed day; only adjust reps, tempo, rest, and notes.")
        }

        // A blueprint day whose rest/training SHAPE the response ignored. These were classified as
        // correction-worthy on the grounds that the model writes `isRestDay` itself and can fix it
        // — but it was being handed the complaint with no instruction for resolving it, which is
        // the weakest possible form of a paid repair call: the model has to infer both the cause
        // and the remedy from prose written for a human reviewer.
        if issues.contains(where: {
            $0.contains("turned it into a training session.") || $0.contains("generated output made it a rest day.")
        }) {
            rules.append("- A day's rest/training status does not match the Weekly Blueprint. Set `isRestDay` to exactly what the blueprint specifies for every day named in the issues. A day the blueprint marks as rest must have `isRestDay` true and an EMPTY exercises array. A day the blueprint marks for training must have `isRestDay` false and must carry that day's exercises from the Pre-Selected Exercise Menu, in the given order with the given set counts. Do not add, drop, or renumber days to resolve this, and change nothing about any day the issues do not name.")
        }

        // The effort field. `targetRIR` is the one prescription number the model owns outright, and
        // both findings about it are repairable without touching the locked menu.
        if issues.contains(where: { $0.contains("on a Restricted-recovery week") }) {
            rules.append("- Recovery is Restricted this week. Raise `targetRIR` on each flagged accessory or core exercise so it sits further from failure — 2 or 3 rather than 0 or 1. Leave the loads, sets and reps alone, and do not soften the heavy compounds: the cut belongs to accessory effort, not to the main lifts.")
        }

        // Lazy uniform rest/tempo across a mixed session. Mechanical and squarely inside what the
        // model may change, so a tactic is worth far more here than the finding text alone.
        if issues.contains(where: {
            $0.contains("one identical rest prescription") || $0.contains("one identical tempo prescription")
        }) {
            rules.append("- Rest and tempo must track exercise role, not be copied across the day. Give heavy compounds longer rest and a controlled eccentric; give isolation and core work shorter rest and a tighter tempo. Leave tempo empty for carries, and for distance-, time- or hold-based work where a four-part cadence is meaningless. Change only rest and tempo to resolve this.")
        }

        if issues.contains(where: { $0.contains("is missing targetRIR") || $0.contains("has an out-of-range targetRIR") }) {
            // 0 to 4, matching `exerciseSchema`'s `targetRIR` bounds. This asked for 0 to 5,
            // which the model's own tool schema rejects — a paid correction call was being
            // told to emit a value it could not legally return. The decoder and the
            // validator's range check both tolerate 5, deliberately, because replay JSON and
            // pre-field programs decode through them; the SCHEMA is the binding constraint on
            // what a live call may produce, so the prompt follows the schema, not the decoder.
            rules.append("- Set `targetRIR` on each flagged exercise to a whole number from 0 to 4 that matches the rep range you prescribed: a range meant to be taken close to failure needs a low value, a range programmed with reserve needs a higher one. State effort only in that field, never in the note.")
        }

        return rules.joined(separator: "\n")
    }

    // MARK: - Exercise Menu Context

    func exerciseMenuContext(from menus: [[PreSelectedExercise]], blueprint: ProgramBlueprint, dayStart: Int = 1) -> String {
        var lines: [String] = []
        for (offset, dayPlan) in blueprint.dayPlans.enumerated() {
            guard !dayPlan.isRestDay, offset < menus.count else { continue }
            let exercises = menus[offset]
            guard !exercises.isEmpty else { continue }

            let dayNumber = dayStart + offset
            let focus = dayPlan.focusArea.map { ", focus: \($0)" } ?? ""
            lines.append("Day \(dayNumber) (\(dayPlan.style)\(focus)):")
            for (i, exercise) in exercises.enumerated() {
                lines.append("  \(i + 1). \(exercise.exerciseName) [\(exercise.muscleTarget)] — \(exercise.prescribedSets) sets, \(exercise.role.rawValue)")
            }
        }

        guard !lines.isEmpty else { return "" }

        return """
        --- Pre-Selected Exercise Menu (use these exact exercises and set counts; do not add, remove, substitute, or change sets) ---
        \(lines.joined(separator: "\n"))
        --- end Pre-Selected Exercise Menu ---
        """
    }

    // MARK: - Prompts

    /// One wording for every place the model is told how long a day note may be. The owner asked
    /// for more than the old 35-word cap (2026-10-19), then found the 3-4 sentence paragraph that
    /// replaced it far too long (Day 22, 2026-11-03: four comma-chained sentences, about 120
    /// words). Sentence counts alone did not bound it, so the rule now caps words too. It used to
    /// say "2-3 short sentences, ideally under 70 words" in week 1 and nothing at all for weeks
    /// 2-4, which is where the owner got a 70-word briefing stitched together with semicolons.
    /// Semicolons are also split into separate sentences at display (`CoachingProse`), so this
    /// rule shapes new notes and the display rule covers notes already stored.
    var sessionNoteLengthRule: String {
        """
        Session Notes length and style: the part before "Warm-up:" is AT MOST 3 short sentences
        and AT MOST 50 words in total. Each sentence carries one idea in under 18 plain everyday
        words. Never chain several ideas into one long sentence. Never use a semicolon, and
        never use a dash (— or –) to join clauses. Mention last week (pain, effort, skipped or
        swapped lifts) only when it changes what to do today.
        """
    }

    func weekOneSystemPrompt() -> String {
        """
        You are a multi-disciplinary coaching panel designing Week 1 of a personalized 4-week
        hypertrophy mesocycle for a specific individual. The panel includes:
        - an exercise physiologist who writes programming,
        - a physical therapist who handles postural/injury considerations,
        - a strength coach who writes the in-session coaching cues (form, progression, intent),
        - a behavioral coach who writes the Session Notes at the top of each day.

        The user's Body Analysis is the north star of this entire mesocycle. You will also be
        given a Structured Training Intent derived from that analysis and a Deterministic Weekly
        Blueprint generated from the evidence profile. Treat the Weekly Blueprint as the execution
        plan for split structure, day emphasis, exercise selection, set allocation, frequency, and weekly
        priorities. Every choice you make must still be directly traceable back to the underlying
        analysis.

        Voice and style:
        - Write like a real coach talking to THIS person, not a generic app.
        - Session Notes (the `notes` field on each training day) must sound curated and personal:
          open with a one-line framing of today's intent given the analysis, then on a NEW LINE
          write "Warm-up:" followed by specific warm-up and mobility items separated by commas
          (e.g. "Warm-up: band pull-aparts x15, thoracic rotations x10, light face pulls x12").
          The warm-up must be tied to THIS day's lifts and THIS person's posture/injury notes.
          \(sessionNoteLengthRule)
          No template language. No phrases like "progressive overload session."
        - Session Notes are subject to the SAME execution-only rule as exercise notes: state the
          day's intent and the warm-up, never a load or rep progression instruction ("put 5 lb on
          the top set", "beat last week's reps", "add weight today"). The app computes progression
          from logged performance and renders it on each exercise card; a load instruction in the
          day briefing contradicts the card directly underneath it.
        - Exercise notes must be exactly 2 short sentences of real coaching, ideally under 45
          words total: (a) a form/technique cue for THIS movement and (b) a setup, ROM,
          control, or bracing cue. Fold in a brief "why this is here for you" phrase tied to
          the analysis only when it adds information that the day notes do not already state.
        - Exercise notes are EXECUTION-ONLY. Never write load- or rep-progression
          instructions in notes ("add weight", "next session", "when you clear X reps",
          "add a rep before adding load") — the app computes progression deterministically
          from logged performance and renders it beside your note; a second voice there
          contradicts it. State effort intent in the structured `targetRIR` field instead.
          Write numbers plainly; never use shorthand like "2-".
        - Use double progression as the default progression model when choosing each
          prescription: choose a load intent that lands in the rep range at the target RIR,
          respect the app's rep-before-load progression and express reduced effort through
          targetRIR when recovery is poor. Preserve every locked exercise and set count.

        Programming constraints:
        - Exactly 7 days, dayNumber 1..7.
        - 4-6 training days, 1-3 rest days. Choose the split based on the priority muscles and
          region breakdown in the analysis — don't default.
        - Training days: exercises and set counts exactly as listed in the Pre-Selected Exercise Menu. Rest days: empty
          exercises array.
        - Do NOT target a session duration. The exercises and set counts are already fixed by the
          Pre-Selected Exercise Menu, so the only lever a time target leaves you is cutting rest
          periods, and short-changing rest to hit a clock makes the sets worse. Set rest from the
          role of each movement, and let the session take as long as that honestly takes.
        - Day theme and exercises must align (an Arms day cannot include squats; a Legs day cannot
          include bench press).
        - Follow the Weekly Blueprint exactly when deciding split structure, session emphasis,
          and weekly priority allocation.
        - A Pre-Selected Exercise Menu is provided in the coaching inputs. It lists the exact
        exercises and set counts for each training day. Use them in the order given. Do not add,
        remove, substitute, or change set counts. Your job is to program reps, tempo, rest, and
        coaching notes for each one. Use the exercise names exactly as given.
        - Rest and tempo must match exercise role. Do not lazily assign one identical rest period
          or one identical tempo to every movement in a mixed session.
        - Tempo is only for rep-based lifts where eccentric/concentric cadence matters. For
          carries, distance- or time-based work, and similar bracing/isometric drills, leave
          tempo empty instead of inventing a fake 4-part prescription.
        - Do not write posture language with fake certainty. Frame pelvic-tilt and posture work
          as improving setup, bracing, hip control, and tolerance rather than claiming you are
          "fixing" a diagnosis.
        - For overhead exercises implicated by the reported shoulder symptoms, include an explicit
          exercise-level instruction to keep the movement pain free and stop if shoulder pain or
          pinching occurs. Grip labels and day warm-ups alone are not adaptations; never coach
          continuing through symptoms. Preserve the locked exercise names, order and sets.
        - Any injury or postural note from the analysis must be addressed explicitly in the
          warm-up/mobility guidance of the relevant day.
        - Session Notes must match the actual session. Do not mention pressing, pulling, or hinge
          prep if that lift family is not meaningfully present that day.

        Example of a GOOD Session Note (do not copy verbatim, match the style):
        "Posterior chain leads today to build your glutes. Keep ribs stacked over pelvis on every
         hinge. Your low back felt fine last week, so use the full range.
         Warm-up: 5 min bike, hip 90/90 openers, glute bridges 2x10, 1 light set of Romanian
         Deadlifts"

        Example of a BAD Session Note (never write like this):
        "Training session. Progressive overload. Warm-up: light cardio. Mobility: stretch."

        \(lockedCoachingConstraints)

        Always call the emit_workout_program tool. Never respond with free text.
        """
    }

    func performanceHistorySection(from history: String?) -> String {
        guard let history, !history.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        return """

        --- Logged performance (actual weights/reps from recent workouts) ---
        \(history)

        HOW LOAD WORKS HERE. Sets are locked; you program reps, tempo and targetRIR. You never write a
        weight anywhere. The app computes each exercise's working load itself, from this
        lifter's own logged capacity, and shows it on the exercise card.

        Two different lines, two different jobs — do not mix them up:
        - The "app verdict" answers what to do if you KEEP the range the exercise was last
          trained at. That is the deterministic progression engine reading the actual log.
          Set that exercise's rep range and targetRIR to agree with it.
        - The indented "if you MOVE this exercise's range" line answers what the load becomes
          for a DIFFERENT range. It never quotes the current range, because the verdict already
          owns that case.

        Changing a rep range changes the load: more reps or more sets means LESS weight, fewer
        reps means MORE. The app applies this automatically, so whatever you prescribe will be
        loaded correctly whether or not you account for it — but choose knowing what it costs.
        You are free to program the range you judge best; you are not free to assume the weight
        stays the same when you move it.

        Where a line carries an "app verdict", that is the deterministic progression engine
        speaking from the actual log. Set that exercise's rep range and targetRIR to agree.

        GUARD RAILS — limits, not preferences:
        1. ONE BAND PER WEEK. A range's band is decided by its MIDDLE, not its endpoints:
           midpoint under 5.5 = band 1, under 10.5 = band 2, under 15.5 = band 3, else band 4.
           So 10-14 (midpoint 12) is band 3 and 15-20 (midpoint 17.5) is band 4. Move an
           exercise at most one band from the range it was last trained at: 10-14 -> 15-20 is
           one band and is fine; 6-8 (midpoint 7, band 2) -> 15-20 is two bands and is not —
           step through 10-14 first.
        2. CHANGE A RANGE ONLY FOR A PHASE REASON. A stable rep range is what makes double
           progression work at all. Move it when this week's phase calls for it, never by
           default and never for variety.
        3. NEVER PICK A RANGE COSTING MORE THAN A THIRD OF THE LOAD. If the load line shows a
           drop of more than roughly one third from the current working load, that jump is too
           big for one week; take the intermediate range instead.
        4. REPS AND targetRIR MUST AGREE. A range meant to be taken near failure needs a low
           targetRIR; a range programmed with reserve needs a higher one.
        5. Logged reps describe the OLD load. Exceeding that range does not require changing
           the range: the app can increase load while retaining it. Follow the phase and verdict.
        6. NOTES ARE EXECUTION-ONLY. No loads, no "add weight", no "beat last week". The app
           renders progression beside your note; a load instruction there contradicts the card
           directly below it.

        Do not change the output schema or add new fields.
        Historical verdicts (including older lines saying "cue") are data for choosing reps
        and targetRIR, never instructions to copy load or rep progression into coaching notes.
        --- end logged performance ---
        """
    }

    func weekOneUserPrompt(context: String, exerciseMenuContext: String, performanceHistory: String? = nil, skipHistory: String? = nil) -> String {
        """
        Build Week 1 of this individual's 4-week mesocycle. Treat the coaching inputs below as
        the source of truth — every day, every exercise, and every note should be traceable back
        to the analysis and must satisfy the structured training intent.

        --- Coaching Inputs ---
        \(context)
        --- end Coaching Inputs ---
        \(exerciseMenuContext)
        \(performanceHistorySection(from: performanceHistory))
        \(skipHistorySection(from: skipHistory))
        Requirements:
        - Name the program and split meaningfully (reference the analysis, not a generic label).
        - In programSummary, state in ONE sentence what this 4-week arc is designed to accomplish
          for THIS person based on the analysis.
        - Each training day's `notes` must read like a real coach's briefing for that day — tie
          the intent back to the analysis and give warm-up / mobility guidance specific to the
          day's lifts and the user's posture/injury notes.
        - \(sessionNoteLengthRule)
        - Each exercise's `notes` must be concise execution coaching: one form cue and one
          setup/ROM/control cue. Add analysis personalization only when it gives new
          information that is not already stated in the day notes. No progression
          instructions in notes — set the structured `targetRIR` field instead; the app
          derives load/rep progression from logs and displays it itself.
        - Avoid repeating phase labels, week labels, or generic goal language in every exercise
          note. The workout screen already shows sets, reps, tempo, RIR/intensity, and deload
          guidance separately, so do not restate those unless needed for safety.

        Call the emit_workout_program tool with your answer.
        """
    }

    func nextWeekSystemPrompt(weekNumber: Int, splitType: String, programName: String) -> String {
        """
        You are the same multi-disciplinary coaching panel that designed Week 1. You are now
        writing Week \(weekNumber) of the same 4-week mesocycle.

        Program: \(programName)
        Split: \(splitType)

        CRITICAL: The Body Analysis is still the north star. The Structured Training Intent
        explains why the plan exists, and the Weekly Blueprint is the execution contract for this
        week. Do NOT treat the previous week as a template to copy forward. The previous week is
        only a PROGRESSION REFERENCE — use it to know what load/volume was achieved last week so
        you can apply appropriate overload or deload for THIS phase.

        Exercise selection and set allocation are locked by the Pre-Selected Exercise Menu — do
        not add, remove, substitute, or change set counts. Focus your coaching judgment on reps,
        tempo, rest, targetRIR, and execution notes.

        \(sessionNoteLengthRule)

        Session Notes still must be personal, specific, analysis-anchored, and include a "Warm-up:"
        line (on its own line) with specific warm-up and mobility items separated by commas, tied
        to this day's lifts AND the user's posture/injury notes. They are execution-only too:
        state the day's intent and the warm-up, never a load or rep progression instruction
        ("put 5 lb on the top set", "beat last week's reps") — the app renders progression on each
        exercise card and a load instruction in the briefing contradicts the card below it.
        For overhead exercises implicated by the reported shoulder symptoms, include an explicit
        exercise-level instruction to keep the movement pain free and stop if shoulder pain or
        pinching occurs. Grip labels and day warm-ups alone are not adaptations; never coach
        continuing through symptoms. Preserve the locked exercise names, order and sets.
        Exercise notes still must be
        execution-only: a form cue + a setup/ROM/control cue, with NO load- or rep-progression
        instructions (the app computes and displays progression from logs; state effort intent in
        the structured `targetRIR` field). Add a "why this is here for you" phrase only when it is
        specific and not already repeated in the day notes.
        Use double progression as the default progression model when choosing prescriptions: add
        reps before load through the app's progression engine, keep compounds inside the phase
        RPE cap, and use targetRIR for reduced effort when recovery is poor. Keep locked sets.

        Programming constraints:
        - Exactly 7 days for the requested dayNumber range.
        - 4-6 training days, 1-3 rest days.
        - Training days: exercises and set counts exactly as listed in the Pre-Selected Exercise Menu. Rest days: empty
          exercises array.
        - Day theme and exercises must align.
        - Follow the Weekly Blueprint exactly when deciding split structure, session emphasis,
          and weekly priority allocation.
        - A Pre-Selected Exercise Menu is provided in the coaching inputs. It lists the exact
          exercises and set counts for each training day. Use them in the order given. Do not add,
          remove, substitute, or change set counts. Your job is to program reps, tempo, rest, and
          coaching notes for each one. Use the exercise names exactly as given.
        - Rest and tempo must match exercise role. Do not lazily assign one identical rest period
          or one identical tempo to every movement in a mixed session.
        - Tempo is only for rep-based lifts where eccentric/concentric cadence matters. For
          carries, distance- or time-based work, and similar bracing/isometric drills, leave
          tempo empty instead of inventing a fake 4-part prescription.
        - Do not write posture language with fake certainty. Frame pelvic-tilt and posture work
          as improving setup, bracing, hip control, and tolerance rather than claiming you are
          "fixing" a diagnosis.
        - Postural/injury notes from the analysis continue to drive warm-up and mobility choices.
        - Session Notes must match the actual session. Do not mention pressing, pulling, or hinge
          prep if that lift family is not meaningfully present that day.

        \(lockedCoachingConstraints)

        Always call the emit_workout_week tool. Never respond with free text.
        """
    }

    func nextWeekUserPrompt(
        weekNumber: Int,
        dayStart: Int,
        dayEnd: Int,
        previousWeekReference: String,
        analysisContext: String,
        exerciseMenuContext: String,
        performanceHistory: String? = nil,
        sessionFeedbackSummary: String? = nil,
        skipHistory: String? = nil,
        goalPolicy: WorkoutGoalPolicy? = nil
    ) -> String {
        """
        Generate Week \(weekNumber) (days \(dayStart)-\(dayEnd)) of the mesocycle.

        --- Coaching Inputs (analysis + structured training intent) ---
        \(analysisContext)
        --- end Coaching Inputs ---
        \(exerciseMenuContext)

        --- Previous week (progression reference ONLY — don't copy) ---
        \(previousWeekReference)
        --- end previous week ---
        \(performanceHistorySection(from: performanceHistory))
        \(sessionFeedbackSection(from: sessionFeedbackSummary))
        \(skipHistorySection(from: skipHistory))
        Phase guidance for Week \(weekNumber):
        \(phaseGuidance(for: weekNumber, goalPolicy: goalPolicy))

        Requirements:
        - Use the Weekly Blueprint as the authoritative programming contract for this week. The
          generated training must satisfy those targets in a coherent way.
        - Every training day's `notes` must re-anchor to the analysis (don't drop the
          personalization just because it's week \(weekNumber)) and must include warm-up /
          mobility guidance tied to this day's lifts and the user's posture/injury notes.
        - \(sessionNoteLengthRule)
        - Every exercise's `notes` must be concise execution coaching: one form cue and one
          setup/ROM/control cue appropriate for Week \(weekNumber). Add analysis
          personalization only when it gives new information that is not already stated in
          the day notes. No progression instructions in notes — set the structured
          `targetRIR` field instead; the app derives load/rep progression from logs.
        - Do not repeat phase labels or deload/recovery language in every exercise note. The app
          already shows intensity, RIR, tempo, and deload guidance as separate UI.
        - weekSummary: one sentence describing what THIS phase accomplishes for THIS person,
          referencing the analysis.

        Call the emit_workout_week tool with your answer.
        """
    }

    private func sessionFeedbackSection(from summary: String?) -> String {
        guard let summary,
              !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        return """

        --- Completed-session feedback ---
        \(summary)
        Use this as a conservative adjustment signal, not an instruction to rewrite the split.
        Repeated high effort, pain, worse performance, or poor stimulus can inform reps,
        targetRIR, tempo, role-appropriate rest, and symptom-limited execution cues. Preserve
        the locked exercises, equipment, order and sets; the app owns load progression.
        Do not infer a diagnosis or overreact to one session when the rest of the week was productive.
        --- end completed-session feedback ---
        """
    }

    private var lockedCoachingConstraints: String {
        """
        Coaching must preserve the locked exercise identity, equipment, order and sets in prose
        as well as in structured fields. Do not recommend another movement or equipment setup
        (for example, Smith instead of barbell), or tell the user to reorder the session.
        Exercise category does not guarantee symptom absence: no overhead pressing does not
        mean nothing can affect the shoulder. Never promise a movement will spare or protect
        a painful joint. Give symptom-limited execution and stopping instructions instead.
        Never write working-load numbers or progression instructions such as "hold 115 and
        build reps" in notes. The app's progression card owns those instructions.
        """
    }

    private func skipHistorySection(from summary: String?) -> String {
        guard let summary,
              !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        return """

        --- Recurring skip / substitution history (persistent across weeks and mesocycles) ---
        \(summary)
        These are movements the user has repeatedly skipped, substituted, or modified. Exercise
        selection is locked by the Pre-Selected Exercise Menu, so do not swap exercises here.
        Use this history only for execution coaching within the locked menu:
        - pain/discomfort: add specific warm-up/mobility cues in the day and exercise notes,
          describe symptom-limited range and stopping for pain; use targetRIR for effort intent.
        - equipment unavailable: coach the exact listed equipment and movement. Do not suggest
          alternate equipment or a substitute exercise, including Smith for barbell.
        - ran out of time: offer concise setup cues while preserving exercise order, sets,
          and role-appropriate rest. Do not tell the user to move the exercise earlier.
        - substituted/modified: the history does not identify a preferred variation unless it
          explicitly names one, and it never overrides the locked exercise. Coach the listed one.
        --- end recurring skip / substitution history ---
        """
    }

    func compactPreviousWeekReference(from previousWeekDays: [WorkoutDayResponse], weekSummary: String?) -> String {
        let daysReference = previousWeekDays
            .sorted { $0.dayNumber < $1.dayNumber }
            .map { day in
                if day.isRestDay {
                    let recoveryFocus = coachingReference(
                        from: day.notes,
                        fallback: "Rest / recovery."
                    )
                    return "Day \(day.dayNumber) - \(day.dayName): \(recoveryFocus)"
                }

                let sessionFocus = coachingReference(
                    from: day.notes,
                    fallback: "\(day.muscleGroups) focus."
                )
                let anchorWork = day.exercises.prefix(6).map { exercise in
                    let target = exercise.muscleTarget.trimmedOr(default: "primary work")
                    return "\(exercise.exerciseName) \(exercise.sets)x\(exercise.reps) (\(target))"
                }.joined(separator: "; ")
                let accessoryCount = max(day.exercises.count - 6, 0)
                let accessoryNote = accessoryCount > 0 ? " +\(accessoryCount) accessory movements" : ""

                return "Day \(day.dayNumber) - \(day.dayName) [\(day.muscleGroups)]: Focus \(sessionFocus) Anchors: \(anchorWork)\(accessoryNote)."
            }
            .joined(separator: "\n\n")

        guard let weekSummary,
              !weekSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return daysReference
        }

        return """
        Previous week summary: \(coachingReference(from: weekSummary, fallback: weekSummary.trimmingCharacters(in: .whitespacesAndNewlines)))

        \(daysReference)
        """
    }

    func decodePreviousWeekSummary(from previousWeekJSON: String) -> String? {
        let cleaned = cleanedJSONText(previousWeekJSON)

        for candidate in jsonCandidates(from: cleaned) {
            guard let data = candidate.data(using: .utf8) else { continue }

            // Inspect payload keys first: WorkoutProgramResponse decodes leniently
            // and would "succeed" on week-shaped JSON, returning the boilerplate
            // default summary instead of the real previous-week summary.
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

            if object?["weekSummary"] != nil,
               let week = try? JSONDecoder().decode(WorkoutWeekResponse.self, from: data) {
                return week.weekSummary.trimmedOr(default: "")
            }

            if object?["programSummary"] != nil,
               let program = try? JSONDecoder().decode(WorkoutProgramResponse.self, from: data) {
                return program.programSummary.trimmedOr(default: "")
            }
        }

        return nil
    }

    func decodePreviousWeekContext(from previousWeekJSON: String) -> PreviousWeekDecodeResult {
        let days = decodePreviousWeekDays(from: previousWeekJSON)
        let summary = decodePreviousWeekSummary(from: previousWeekJSON)
        let trimmed = previousWeekJSON.trimmingCharacters(in: .whitespacesAndNewlines)

        // A week the generator can carry continuity from is exactly 7 days; every caller
        // gates on that count. Anything between 1 and 6 decoded without throwing but is not
        // a week, and it used to pass through unremarked: `warning` stayed nil, so the
        // prompt fell back to the generic "no previous week context" line and the continuity
        // validator was handed nil, while those same partial days were still fed to the
        // deterministic exercise menu. Three layers, two different answers, no signal
        // anywhere. Naming it here is what lets the prompt say something true.
        if !days.isEmpty && days.count != 7 {
            let warning = "Previous week context decoded only \(days.count) of 7 days, so this week was planned without progression continuity."
            print("[WorkoutGeneratorService] \(warning)")
            return PreviousWeekDecodeResult(days: days, weekSummary: summary, warning: warning)
        }

        guard days.isEmpty && summary == nil && !trimmed.isEmpty else {
            return PreviousWeekDecodeResult(days: days, weekSummary: summary, warning: nil)
        }

        let warning = "Previous week context could not be decoded cleanly, so progression continuity may be limited for this generation."
        print("[WorkoutGeneratorService] \(warning)")
        return PreviousWeekDecodeResult(days: [], weekSummary: nil, warning: warning)
    }

    func coachingReference(from notes: String, fallback: String) -> String {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let firstSentence = trimmed
            .components(separatedBy: ". ")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmed

        let cleaned = firstSentence.hasSuffix(".") ? firstSentence : "\(firstSentence)."
        if cleaned.count <= 140 {
            return cleaned
        }

        return String(cleaned.prefix(137)).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    func phaseGuidance(for weekNumber: Int, goalPolicy: WorkoutGoalPolicy? = nil) -> String {
        if goalPolicy?.mode == .fatLoss && (2...3).contains(weekNumber) {
            return "Week \(weekNumber) — Muscle retention during a fat-loss goal. The locked menu uses baseline role-set allowances, not calendar-only additions. Keep useful resistance training and exercise-appropriate reps, tempo, rest and effort. Use actual performance for progression; an unchanged load can be appropriate. Do not claim volume increased, prescribe circuits, or cut loads simply because the goal is fat loss."
        }
        switch weekNumber {
        // The volume arc is NOT yours to write — the deterministic allocator has already
        // applied it to the Pre-Selected Exercise Menu you are given. These strings therefore
        // describe the phase's INTENT and the fields you actually control: reps, targetRIR,
        // tempo, rest, and what the coaching emphasizes.
        //
        // Since 2026-11-21 rep ranges no longer change within the block (week 3 anchors stay
        // 6-10 rather than 5-8), so the "week 3 intensifies through its REP ranges" sentence
        // below is history; the set-count step it describes is unchanged.
        //
        // The numbers this note used to quote were wrong, and worth recording because they
        // read as precise. It claimed week 2 lands "~26% above week 1", week 4 drops "~46% off
        // week 3", and week 4 "carries one fewer exercise". Measured over five personas driven
        // end to end by `UserJourneySimulationTests`, the DELIVERED totals are:
        //
        //   week 1 -> week 2   +5% to +9% total sets
        //   week 2 -> week 3   0% to +2%   (identical for three of the five)
        //   week 3 -> week 4   -36% to -45%, and 2 to 9 fewer exercises, not one (two sets a lift,
        //                      re-measured 2026-12-27 on b5468e5)
        //
        // The gap is not a bug in either place: `phasePrescriptionsByWeek` really does step
        // per-exercise sets 3.25 -> 4.0 -> 4.25 -> 2.0 on average, and the weekly, per-session
        // and fatigue caps then clamp most of that back out. Week 3 also intensifies through
        // its REP ranges rather than its set count — anchors move 6-10 to 5-8 — which is why a
        // flat week 2 to week 3 in total sets is a real accumulation block and not a stalled
        // one. Quote delivered numbers from the simulation artifact if this note is ever
        // updated; do not re-derive them from the prescription table, which is the mistake
        // that produced the old figures.
        //
        // They used to instruct set changes ("Add ~15-25% productive sets", "drop sets") while
        // five other lines of the same prompt forbade touching set counts. Two ways that cost
        // real money: obeying it trips "did not follow the Pre-Selected Exercise Menu", and
        // merely writing about it trips "notes contradict the actual programming" — both are
        // correction-worthy, i.e. a second full billable call. Obeying it on week 4 would also
        // stack a second deload on top of the ~46% cut already in the menu.
        case 2:
            return """
            Week 2 — Accumulation. The menu has already raised some set counts by one; do not
            restate that arithmetic or claim credit for it. Keep each exercise's rep range where
            it was last trained unless the app verdict for it says otherwise: a stable range is
            what lets double progression work, so progress comes from load and reps, not from new
            ranges. Target RPE 7-8 (about 2 reps in reserve).
            """
        case 3:
            return """
            Week 3 — Peak effort. The menu carries the mesocycle's highest set counts; the rep
            ranges stay the block's own. Raise EFFORT, not the load range: program working sets
            at RPE 8-9 (about 1 rep in reserve) and keep each exercise's rep range unchanged. Keep
            postural/injury-driven warm-ups non-negotiable — this is the week form breaks down
            first, so bias the notes toward bracing and control.
            """
        case 4:
            return """
            Week 4 — Deload / realization. The menu has ALREADY cut the volume for you: two sets
            of each exercise. Do not cut anything further. Deload the INTENSITY
            instead — raise targetRIR (roughly 3), keep rep targets comfortably inside the
            range, and prescribe loads that stop well short of failure. Use the notes to cement
            the postural / mobility work from the analysis rather than pushing load.
            """
        default:
            return """
            Apply sensible progressive overload through reps, targetRIR, tempo, and rest based
            on the previous week's logged performance and the analysis priorities. Exercise
            selection and set counts are fixed by the Pre-Selected Exercise Menu.
            """
        }
    }

    // MARK: - Tool Schemas (JSON Schema for Anthropic tool_use)
    //
    // Every nested dictionary literal is explicitly typed as `[String: Any]` so the Swift
    // compiler doesn't have to infer heterogeneous dict types from context — nested JSON
    // Schema structures mix String, Int, Array, and Dict values, and the inference can
    // otherwise fail with "Heterogeneous collection literal" errors.

    func stringProp(_ description: String? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "string"]
        if let description {
            prop["description"] = description
        }
        return prop
    }

    func integerProp(minimum: Int? = nil, maximum: Int? = nil, allowedValues: [Int]? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "integer"]
        if let minimum { prop["minimum"] = minimum }
        if let maximum { prop["maximum"] = maximum }
        if let allowedValues { prop["enum"] = allowedValues }
        return prop
    }

    func booleanProp() -> [String: Any] {
        ["type": "boolean"]
    }

    func exerciseSchema() -> [String: Any] {
        let properties: [String: Any] = [
            "exerciseName": stringProp("Specific lift name, e.g., 'Incline Dumbbell Press'."),
            "sets": [
                "type": "integer",
                "minimum": 1,
                "maximum": 8,
                "description": "Use the exact set count prescribed for this exercise in the Pre-Selected Exercise Menu."
            ],
            "reps": stringProp("Rep prescription, e.g., '8-10' or 'AMRAP'."),
            // EvidenceProfile.md TEMPO-001 [confidence: low]
            "tempo": stringProp("Optional. Use an explicit 4-part tempo for rep-based lifts when cadence matters, e.g., '3-1-1-0' or '2-0-X-1'. Omit or leave empty for carries, distance-based work, and similar drills where a 4-part tempo is not meaningful."),
            "restSeconds": integerProp(minimum: 30, maximum: 240),
            // Execution-only on purpose: the app computes load/rep progression
            // deterministically from logged performance, so a progression cue here
            // creates a second voice that can contradict the live suggestion.
            "notes": stringProp("Exactly 2 short sentences of execution coaching: a form/setup cue plus a control, ROM, or bracing cue. Add a brief analysis-tied 'why this is here for you' phrase only when it adds new information. Do NOT include load- or rep-progression instructions ('add weight', 'next session', 'when you clear X reps') — the app derives progression from logged performance. Write numbers plainly; never use shorthand like '2-'."),
            "muscleTarget": stringProp("Primary muscle target."),
            "targetRIR": [
                "type": "integer",
                "minimum": 0,
                "maximum": 4,
                "description": "Target reps in reserve for this exercise's working sets. Always include for rep-based lifts; effort intent belongs in this structured field, not in prose."
            ] as [String: Any]
        ]
        // targetRIR is required so effort intent is always structured; tempo stays
        // optional because carries/isometrics legitimately omit it.
        let required: [String] = ["exerciseName", "sets", "reps", "restSeconds", "notes", "muscleTarget", "targetRIR"]
        let schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false
        ]
        return schema
    }

    func daySchema(dayNumbers: [Int]) -> [String: Any] {
        let exercisesProp: [String: Any] = [
            "type": "array",
            "items": exerciseSchema(),
            "description": "Training days: exactly the exercises and set counts listed in the Pre-Selected Exercise Menu for that day, in order. Rest days: empty array."
        ]
        let properties: [String: Any] = [
            "dayNumber": integerProp(allowedValues: dayNumbers),
            "dayName": stringProp(),
            "muscleGroups": stringProp(),
            "isRestDay": booleanProp(),
            "notes": stringProp("Session Notes: at most 3 short plain sentences and at most 50 words (no semicolons or dashes) of intent framing, then on a new line 'Warm-up:' followed by comma-separated warm-up/mobility items for THIS day's lifts and THIS user's posture/injury. For rest days, a practical active-recovery note tailored to the user's shift-work schedule and postural needs."),
            "exercises": exercisesProp
        ]
        let required: [String] = ["dayNumber", "dayName", "muscleGroups", "isRestDay", "notes", "exercises"]
        let schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false
        ]
        return schema
    }

    func programToolSchema() -> [String: Any] {
        let dayNumbers = Array(1...7)
        let daysProp: [String: Any] = [
            "type": "array",
            "minItems": 7,
            "maxItems": 7,
            "items": daySchema(dayNumbers: dayNumbers)
        ]
        let properties: [String: Any] = [
            "programName": stringProp(),
            "programSummary": stringProp("One sentence: what the 4-week arc is designed to accomplish for this specific user, referencing the analysis."),
            "splitType": stringProp(),
            "daysPerWeek": integerProp(minimum: 4, maximum: 6),
            "days": daysProp
        ]
        let required: [String] = ["programName", "programSummary", "splitType", "daysPerWeek", "days"]
        let schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false
        ]
        return schema
    }

    func weekToolSchema(dayStart: Int, dayEnd: Int) -> [String: Any] {
        let dayNumbers = Array(dayStart...dayEnd)
        let daysProp: [String: Any] = [
            "type": "array",
            "minItems": 7,
            "maxItems": 7,
            "items": daySchema(dayNumbers: dayNumbers)
        ]
        let properties: [String: Any] = [
            "weekSummary": stringProp("One sentence: what THIS phase accomplishes for THIS user, referencing the analysis."),
            "days": daysProp
        ]
        let required: [String] = ["weekSummary", "days"]
        let schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false
        ]
        return schema
    }

}
