# Transform Incident Log

Format per incident: symptom → root cause → fix → doctrine ("do not re-fight"). Entries cite commits and files. Narratives describe the past; verify against current code before acting on details.

## INC-1: Stale-local-`main` near-destruction of origin/main

- **Symptom**: A cloud/remote-execution container started work on a local `main` that was an UNRELATED history — no merge-base with `origin/main`, different layout, missing source files. Committing and force-pushing from it would have destroyed the real repo history. The owner describes this class of failure as "it gets my data lost."
- **Root cause**: Remote containers can materialize a stale snapshot as `main`; nothing forced agents to verify local `main` == `origin/main` before editing.
- **Fix**: Guardrails written into `CLAUDE.md` / `AGENTS.md` ("origin/main Is Source Of Truth" section) and agent docs (commit `04454bf`).
- **Doctrine**: Before any edit/commit: `git fetch --prune`, `git rev-list --left-right --count origin/main...main` must be `0 0`, `git merge-base main origin/main` must be non-empty, and `Transform/Transform/WorkoutGeneratorService.swift` must exist. Never force-push `origin/main`. If diverged: `git checkout -B main origin/main` and re-verify before editing.

## INC-2: Exercise progression data loss from canonical key stemming (fixed 2026-06, commit `d67f6d6`)

- **Symptom**: All logged exercise weights and reps silently disappeared for the owner.
- **Root cause**: `canonicalLookupKey()` (now at `Transform/Transform/WorkoutModels.swift:343`) used naive plural stripping (`hasSuffix("s")`), corrupting keys for words ending in "ss" ("press" → "pres") and mismatching singular/plural pairs ("presses" → "presse" vs "press" → "pres"). The canonical key is the single point of truth matching progression data across program regenerations — when keys drift, history orphans silently.
- **Fix**: Corrected stemming; added `normalizePerformanceLogs` (`WorkoutModels.swift:713`) as a startup re-keying pass for stale records after algorithm changes; added `DataIntegrityMonitor` (`TransformApp.swift:129`) and a backup data-drop guard in `DataBackupManager.swift` (commits `d67f6d6`, `83d4f43`).
- **Doctrine**: Never change canonical-key or exercise-name-normalization logic without (a) testing press/presses, raise/raises, crunch/crunches, fly/flies, and (b) a migration/normalization path for existing records. Do not weaken `DataIntegrityMonitor` or the backup data-drop guard. See `transform-data-safety`.
- **Addendum 2026-07-06**: A second stemming split survived the 2026-06 fix: singulars ending in 'e' never converged with their plural — "raises" → "rais" via the `-es` rule but "raise" stayed "raise" (also lunge/lunges, bridge/bridges, squeeze/squeezes; verified by running the algorithm off-device). Fixed by stripping a trailing 'e' from every stem (>3 chars) so both forms land on the same key; the startup normalizers (`normalizePerformanceLogs` + `normalizeAndConsolidate`, run every launch from `TransformApp`) re-derive stored keys from names, so existing data self-heals and previously split summaries consolidate on next launch. Doctrine unchanged, plus: when testing pairs, always include at least one e-ending word (raise/raises) and actually EXECUTE the algorithm — mental tracing missed this for three weeks.

## INC-3: Free-form AI exercise selection → menu-locked generation (arc `9071ef5` → `0a68ce9`)

- **Symptom**: AI-chosen exercise names drifted between generations (breaking weight-history continuity), duplicated exercises across days, and focus-exercise selection failed silently.
- **Root cause**: The AI prompt freely selected exercises; naming and selection were nondeterministic.
- **Fix arc** (in order): metadata-driven focus injection to fix silent selection failures (`f88b1ba`); deterministic exercise menus locked before the AI call (`9071ef5`); stale selection instructions stripped from prompts (`2544e70`); cross-day duplication, anchor eviction, and menu-locked validation fixes (`16fdd01`, `d07a67e`); fallback wired to the pre-selected menu instead of building its own (`cd22591`); menu-locked repair boosts sets without injecting or removing exercises (`55836f8`); `rebalanceDirectSets` overcounting and repair-overshoot fix (`edb99f1`).
- **Doctrine**: Do not reintroduce free-form AI exercise selection. In menu-locked mode, repair adjusts set counts on menu exercises — it must not inject or remove exercises. Fallback consumes the same pre-selected menu the AI got. Prompt text about exercise selection must stay consistent with the locked-menu reality.

## INC-4: Fallback silently under-delivering blueprint targets (documented in `docs/3_TRANSFORM_CLEAN_HANDOFF.md`; superseded in part by INC-3)

- **Symptom**: "Procedural fallback generated an invalid Week 1 program" — fallback could not meet frequency/direct-set targets for under-served priority muscles.
- **Root cause**: The repair loop (`repairedProceduralDays` in `WorkoutGeneratorService+FallbackCore.swift`) could only bump sets on exercises already present on a day; it could not spread work to days lacking coverage.
- **Fix**: `isHeuristicValidationIssue` (ParsingValidation) expanded so only structural failures hard-fail; `injectAccessoryExercise` and expanded candidate days added to the repair loop.
- **Doctrine**: Distinguish structural failures (invalid shape, empty fields, bad day counts) from heuristic quality issues (warnings). NOTE: menu-locked mode (INC-3) later constrained injection — check current `FallbackCore` behavior before assuming injection is allowed.

## INC-5: Retry loop burning API credits on heuristic-only issues (arc `ec09e64`, `723dd03`, `4ab06f3`)

- **Symptom**: Regeneration retries spent Anthropic API calls on issues that were quality nits, not structural failures.
- **Root cause**: Validator severity tiering didn't separate "retry-worthy" from "warn-and-accept."
- **Fix**: Heuristic issue tiering with correction-loop acceptance; generic session-note validator plus a polishing safety net for AI output.
- **Doctrine**: A retry must be justified by a structural failure. Heuristic-quality issues get fixed in sanitization, validator policy, or accepted with warnings — not by re-billing the API. Do not dumb down output to satisfy a rigid validator; if the validator is wrong, fix the validator.

## INC-6: Program deletion vs archiving policy (arc `5a24463` → `0a68ce9`)

- **Symptom / evolution**: Programs were first deleted on re-generation (losing skip/pain history), then archived to preserve that history (`5a24463`), then refined: *empty* programs (no logged data) are deleted instead of archived (`0a68ce9`).
- **Doctrine**: Archiving exists to feed skip/pain/substitution history into future programming (`3446560`, `a9564e6`). Do not "simplify" to always-delete (loses history) or always-archive (accumulates empty junk). The empty/non-empty distinction is intentional.

## INC-7: Design-token and haptics centralization (arc `867d1fd` → `1653482`, completed 2026-06-14)

- **Symptom**: Hardcoded colors, fonts, and scattered haptics made the UI inconsistent and unauditable.
- **Fix arc**: Design system introduced (`867d1fd`), token migration across view files (`1dbcea3`, `e3e6cf0`, `2368200`), haptics centralized into `TFHaptics` and color tokens unified (`02ccb86`), VoiceOver chart summaries and radius-drift fixes (`1653482`). 526+ token uses; tokens live in `Transform/Transform/DesignSystem.swift`.
- **Doctrine**: New UI code uses `TFColor` / `TFTypography` / `TFHaptics` tokens, not raw `Color(...)`, system fonts, or ad hoc `UIImpactFeedbackGenerator` calls.

## INC-8: Maintenance ceilings added after dosage instead of before it (2026-07-14)

- **Symptom**: A recovery-tight Week 1 reported five maintenance-volume violations (Back,
  Triceps, Quads, Hamstrings, and Glutes). Procedural fallback reproduced the same totals.
- **Root cause**: The locked menu carried exercise identity and role but no weekly set
  prescription. Fallback assigned every slot the full role default (four anchor sets, three
  sets otherwise), while the AI independently invented the same dosage. Multi-primary lower-body
  movements debited several muscle groups at once. The validator's ceiling existed only after
  this invalid weekly dosage had already been created.
- **Failed containment**: `b60d294` ran the output trimmer on fallback. It could reduce some
  totals, but two-set/anchor floors and priority protections meant some locked menus were
  mathematically impossible to trim under the ceiling. It did not correct planning ownership.
- **Fix**: `PreSelectedExercise.prescribedSets` and
  `allocateWeeklySetPrescription` in
  `Transform/Transform/WorkoutGeneratorService+ExerciseSelection.swift` allocate priority
  targets first, then spend shared maintenance budgets before the AI call. Menu construction
  also caps maintenance exercise identities at the number that can receive meaningful two-set
  doses. The prompt, response projection, validator, and fallback consume that same prescription.
  The maintenance-only output trimmer and fallback trim were removed.
- **Doctrine**: The deterministic plan owns weekly dosage. Locked-menu consumers must not create
  or repair their own independent set budgets. Post-generation trimming is observability or
  containment, never the primary fix for an infeasible plan.

## INC-9: Duplicate-handle gate destabilized whole-week selection (2026-09-15)

- **Symptom**: `b97254f` prevented Rope/V-Bar Pressdown duplication, but CI run
  `34960426158` showed lost lateral-delt day-6 focus, four fragmented triceps
  movements, and nine below-role-floor press prescriptions across three lumbar
  persona loading weeks. The app compiled; the new classifier tests passed.
- **Cause boundary**: Adding a rejection to `dayPatternCapAllows` changed greedy
  catalog selection before complete-week feasibility. The lumbar artifacts report
  infeasible Chest maintenance/residue reservation and legacy allocation. The exact
  intermediate pass inserting each replacement still needs instrumented tracing.
- **Containment**: Withdrew the experiment and restored the prior source/tests;
  kept its commit, sandbox and raw evidence. Did not weaken assertions or refresh
  the snapshot to accept these regressions. The original duplicate remains open.
- **Doctrine**: A locally correct selection predicate is not a safe whole-week fix.
  Compare complete candidate plans for focus, role floors, coverage and budgets
  before accepting hygiene improvements. Aggregate priority totals and absence of
  one-set prescriptions can both pass while focus days and role floors regress.
  See `docs/GENERATOR_PLANNER_REFACTOR.md`, rejected pressdown experiment.

## INC-10: Week generation cut off by the phone locking (arc `2d8fc6a` → `f8206c2`, 2026-12-03)

- **Symptom**: week 2 failed after a long wait with "The network connection dropped before
  Anthropic returned a complete structured response ... No recovery-engine week was applied".
- **Evidence** (owner's Generator Lab Network Log, pasted 2026-12-04): both candidates started
  13:35:42 / 13:35:46 with `lifecycle_start=active`; attempt 1 of each failed at 13:43:06 with
  `error=The network connection was lost`, `category=app_lifecycle_interruption`,
  `lifecycle_changed=true`. Earlier next-week calls in the same log took 98-119 s, so these two
  sat 7+ minutes because the app had left the foreground. Attempts 2 and 3 of each also failed
  (`lifecycle_end=inactive`), ending at 13:43:39 and 13:44:30: four extra requests that could
  not succeed.
- **Cause**: nothing held the screen on during a week generation (`ScreenAwakePolicy` covered
  only an active workout day), so auto-lock backgrounded the app mid-stream; and
  `.networkConnectionLost` was retried up to 3 times per request regardless of app state. The
  2026-11-18 mitigation (`BackgroundWorkGrace`, ~30 s, plus "Keep Transform open" text) did not
  cover auto-lock.
- **Fix**: `BackgroundWorkGrace` holds the screen on until the call ends (`ScreenAwakeClaims`);
  `AnthropicClient.shouldRetry(error:isFreeToRetry:appLeftForeground:)` retries an attempt that
  started off screen or saw any app-state change only with proof nothing was sent; the lifecycle
  snapshot is per attempt; plain `ClaudeError.interrupted` text. Tests: ScreenAwakePolicyTests,
  ConnectivityRetryTests, GeneratorTroubleshootingTests (red at `2d8fc6a`, green at `f8206c2`,
  run `47123532060`: 1112 testcases, 0 failures).
- **Doctrine**: a minutes-long paid call on iOS needs the screen held on; a background grace
  period is seconds, not minutes. Do not retry a dropped stream after the app left the
  foreground. Read the Network Log's `category` and `lifecycle_changed` before theorising about
  "network drops".

## INC-11: Week generation hung 10+ minutes on pings (red `71c527e`, 2026-12-23)

- **Symptom**: "Generating Week 3..." sat 9+ minutes with nothing appearing (owner screenshot,
  1:43 local, still generating).
- **Evidence** (owner's Network Log, pasted 2026-12-23): both candidates started 18:33:55 and
  18:34:00 (`lifecycle_start=active`, `timeout_s=180`); both failed at 18:44:40, attempt 1,
  `category=app_lifecycle_interruption`, `error=The network connection was lost`,
  `duration_ms` 640608 / 644683, `lifecycle_end=inactive`. The 22 logged successes took 77-119 s.
  The 180 s per-request timeout never fired in 640 s, so bytes kept arriving at least every 180 s.
  The log cannot say whether those were pings only or slow content, and cannot say whether the app
  stayed on screen: `AppLifecycleMonitor` sets `.inactive` on BOTH leaving and returning and keeps
  only the latest transition time.
- **Cause (partly reasoned)**: the per-request timeout is an inactivity timer and Anthropic's
  `ping` events reset it, so only URLSession's 900 s resource cap could end a stream that pinged
  without content; and `generateNextWeek` waited for every candidate, so one stuck request held
  a finished sibling (not the deciding factor here: both were stuck).
- **Fix**: `StreamStallWatch` ends an attempt that has no non-ping event 120 s after the headers,
  or runs 300 s in total (`stream_stall`, not retried). A "no content for 60 s" rule in the first
  draft would have ended EVERY normal generation: the week is one tool parameter and the API
  buffers parameter values unless `eager_input_streaming` is set, so a healthy stream is pings,
  then a burst (review finding, Anthropic fine-grained tool streaming docs). `CandidateRace` stops
  waiting 60 s after the first candidate succeeds. The Network Log gains a `headers` line and, on
  failure, `server_request_id`, ping and progress counts and `lifecycle_transitions`.
  `ContinuedProcessingClaim` (BGContinuedProcessingTask, iOS 26) asks iOS to keep a user-started
  generation running after a lock or app switch. Device test (sideload 16, f078357, owner's Network
  Log 2026-12-23): `[ContinuedProcessing] submitted` 23:01:46, `granted` 23:01:47; both candidates
  succeeded in 85.3 s and 96.0 s; `completed success=true` 23:03:33. The owner says he locked the
  phone a couple of seconds in (the success line did not yet record lifecycle; it does now).
  Force-quit still ends it, per Apple; not tested. Tests: StreamStallAndCandidateRaceTests, ContinuedProcessingPlanTests.
- **Doctrine**: an inactivity timeout is not a progress timeout on a stream with keep-alives, and
  a buffered tool parameter is not progress either: bound a paid call by its start and its total,
  never by gaps, until a real event timeline has been measured. Log enough mid-call to place a hang.

## Candidate entries (unverified details — confirm before citing)

- Uniform prescription cleanup in sanitization and prompt-caching/model-ID changes in the Anthropic request path are mentioned in `transform-generator-audit` references as recent-change risks, but no incident narrative is recorded for them.
