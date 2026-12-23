# Progress — Study Companion v2

Updated: 2026-12-23 (orchestrator log; newest first within sections)

## Critique-loop scores (pass bar: EVERY independent scorer > 9.5)

Blind panels, 3 scorers/domain (cycle 1 had 1/domain), frozen rubric, no
round knowledge. Domain order: Code / Android / iOS / Permissions /
Monetization / Product.

| Cycle | Snapshot | Scores | Panel avg |
|---|---|---|---|
| 1 | M0–M2 | 6.8 · 6.5 / 3 / 4 / 2 / 3 / — | — |
| 2 | post-fix r1 | 6·5·6 / 4·6·4 / 6·7·5 / 4·3·4 / 3·4·5 / 2·4·4 | 4.56 |
| 3 | M3 | 5·6·6 / 4·7·5 / 7·6·5 / 6·5·4 / 5·4·5 / 3·4·5 | 5.11 |
| 4 | M4 | 6·5·6 / 4·6·5 / 4·7·5 / 6·5·5 / 6·4·6 / 5·5·4 | 5.22 |
| 5 | M5a+M6 | 5·5·6 / 4·6·5 / 5·6.5·4 / 6·5·4 / 5·4·6 / 5·4·4 | 4.97 |
| 6 | hardening | 6·5·6 / 5·7·5 / 5·7·4 / 6·5·4 / 5·6·6 / 5·5·5 | 5.39 (18/18; shard 3 retry scored 5) |
| 7 | M5b+M7a+M8a | 7·7·6.5 / 5·5·6 / 7·6·4 / 5·5·5 / 5·6·8 / 6·5·5 | 5.75 (18/18; SubQ panel, muse quota exhausted) |
| 8 | wiring+migration | 7·7·6.5 / 6·5·5 / 6·6·5 / 6·6·5 / 6·6·6 / 6·5·6 | 5.86 (18/18; floor raised to 5) |
| 9 | M5b+M7a+M8a+web | 6.5·7·6 / 4·6·5 / 8·7·4 / 5·7·5 / 6·5·7 / 6·5·6 | 5.86 (18/18; iOS 6.33, Android 5.0) |
| 10 | gating+picker | 6.5·6·7 / 5·8·5 / 6·6·6 / 6.5·6·5 / 5·5·7 / 5·6·6 | 5.94 (18/18; floor 5) |
| 11 | design round | 7·6·6 / 6·6·5 / 5·7·5 / 6·5·5 / 5·6·7 / 5·5·6 | 5.72 (18/18) |
| 12 | ecb6de7 (design r17) | 5·6·6 / 4·7·5 / 5·7·5 / 6·6·6 / 5·4·5 / 4·5·6 | 5.39 (18/18; Muse panel - earlier 591564e attempt invalid/quota, see below) |
| 13 | 42e2719 (design r18) | 5·6·6 / 4·7·5 / 5·6·5 / 6·5·5 / 5·4·6 / 5·5·5 | 5.28 (18/18; single Muse run 48935255383, no retries) |
| 14 | 73c747a (design r19) | 5·6·6.5 / 5·7·4 / 5·6·4 / 6·6·6 / 6·5·6 / 5·4·5 | 5.42 (18/18; single Muse run 48937539045, no retries) |
| 15 | ec1905a (design r20 UX) | 6·6·6 / 4·7·5 / 5·7·5 / 5·6·5 / 5·5·6 / 5·5·5 | 5.44 (18/18; single Muse run 48938780961, no retries) |
| 16 | 0a21a30 (design r21) | 7·6·5 / 4·6·5 / 5·6.5·5 / 5·6·5 / 6·5·6 / 5·5·5 | 5.42 (18/18; single Muse run 48945038675, no retries) |
| 17 | bd2a313 (UX Stage 2 R1-R3) | 6·6·6 / 6·7·6 / 7·7·5 / 6·6·5 / 6·6·7 / 5·5·5 | 5.94 (18/18; single Muse run 48951131749, no retries; first cycle under pre-release scope note - test-ID/product deductions removed, privacy hosting credited) |
| 18 | 0f876f3 (design r24) | 6·5·6 / 6·6·6 / 7·8·6 / 6.5·7·6 / 6·5·6 / 6·5·6 | 6.08 (18/18; single Muse run 48952369387 - NEW BEST avg, iOS 7.0, one shard at 8) |
| 19 | 129bf99 tree (code 32f36d1) | 6.5·7·7 / 6·9.3·7 / 5·8·6 / 7·6·6 / 6·5·7 / 6·5·5 | 6.38 (18/18; Muse shards 0-17 minus quota-failed 2/8/9 retried on subq-savant; runs 49182636182 probe + 49183010027 + 49183455612 retry; temp mirror deleted after collection per owner instruction) |
| 20 | 8cf0aa9 tree (code 46ed5dd) | 6·7·6.5 / 6.5·7·6 / 6.5·7·6 / 7·7·6 / 6·6·6 / 7·5·6 | 6.36 (18/18 first-try Muse run 49203271598; temp mirror recreated under standing authorization, deleted after collection + verified) |
| 21 | 5a377ca tree | 7·7·6 / 7·8·8 / 6·7·6 / 6·7·6 / 7·6·7 / 5·7·7 | 6.61 (18/18 first-try Muse run 49240166553; mirror deleted after collection + verified; HIGH fix batches cfaedf6, 3d6bb28, 7ccc7ae, 2463d88) |
| 22 | 2463d88 tree | 6·7.5·6 / 7·6.5·7 / 6·6.5·6 / 7·6·7 / 6·7·5 / 8·6·6.5 | 6.50 (18/18 Muse run 49248719606; mirror deleted after collection + verified; billing shard 5 = weakest) |
| 23 | d555fc1 tree | 7·7·6 / 7·7·7 / 6·7·7 / 6·7·6 / 7·5·8 / 7·6·6 | 6.61 (18/18; Muse run 49347733934 + subq retry for shard 5 + Muse shard-4 retry 49432025529 after quota recovery; mirror deleted after collection + verified) |
| 24 | 135f3eb tree | 7·8·6.5 / 7·8·7 / 6.5·8·6.5 / 8·7·7 / 8.5·5·7.5 / 6·6·7 | 7.03 (18/18 first-try Muse run 49432796993; NEW BEST - +0.42 over cycle 23; mirror deleted after collection + verified) |
| 25 | bf83904 tree | 7·7.5·7.5 / 7·8·7 / 6·8·6 / 8·7·7 / 7·5·8 / 7·7·7 | 7.06 (18/18 first-try Muse run 49547324898; flat vs 7.03 - the layering/web slices did not move the average; monetization shard 5 = 5 again on owner-side holds; mirror deleted after collection + verified) |
| 26 | 389c8f5 tree | 7·8·7 / 8.5·8.4·8 / 6·8·7 / 8·8·6 / 7.5·6·8 / 6.5·6·7 | 7.27 (18/18; Muse run 49574404745 with shard 10 retried on subq-savant after quota, run 49575500712 scored 8; NEW BEST +0.21; mirror included the CI workflow and its push runs passed green; mirror deleted after collection + verified) |
| 27 | 8db9fbc tree | 7·7·6.5 / 6.5·8·7 / 6·7·6 / 8.5·8·7 / 7·6.5·7 / 6.8·7·7.5 | 7.02 (18/18 first-try Muse run 49584938796; -0.25 vs 26 - within critic variance (samples differ per cycle), so the recent batches did not measurably move the average; mirror deleted after collection + verified) |
| 29 | 8444758 tree | 7·8·6.5 / 7·8·7 / 6·7·7 / 6·7·7 / 7·7·6 / 8·6·6 | 6.86 (18/18 Muse run 49682155745; -0.16 vs 27 - within critic variance; cycle 28 was parked incomplete at 13/18 on quota and superseded by this full round; mirror deleted after collection + verified) |
| 30 | 035e7e6 tree | 7·8·6 / 8·7·8.4 / 6.5·7·7 / 8·7·7.5 / 7·7.7·8 / 7·6.5·7 | 7.26 (18/18 Muse run 49691290456; +0.40 vs 29 - the largest gain yet, after the purchase-state, policy and draft batches; mirror deleted after collection + verified) |
| 31 | 330b3dd tree | 7.5·8·6.5 / 8·7.5·7 / 6.5·7·6 / 7·7·8 / 7·6·7 / 7·6·7 | 7.00 (18/18 Muse run 49701462193; -0.26 vs 30 - within critic variance, same ~7 plateau; mirror deleted after collection + verified) |
| 32 | c109b2c tree | 7·8·7 / 7·7·8 / 6·8·7 / 7·7.5·7 / 7·7·7 / 7·7·7 | 7.14 (18/18 Muse run 49707423347; +0.14 vs 31, -0.12 vs 30 - the scores are a stable ~7.1 plateau, critics converge on 'competent with visible flaws'; mirror deleted after collection + verified) |
| 33 | ab0b6b0 tree | 7·7·7 / 8.1·8·7 / 6·5·6 / 7·8·8 / 7·5·8 / 8·6·6.5 | 6.92 (18/18 Muse run 49716013849; -0.22 vs 32 - the ~7.1 plateau holds within critic variance; two 5s, on iOS capability honesty and billing) |
| 34 (subagents) | 8384fed tree | 8·8·7 / 8.5·9·8 / 7·8·7 / 8·8·8 / 7·5·8 / 8·8·7 | 7.64 (18/18 subagent cycle r82 - the CI panel was quota-blocked, so critics ran as subagents per the owner; +0.72 vs 33, best shard 9 Android/Play, weakest 5 monetization cancel path) |
| 35 (subagents) | 5a87aae tree | 8·8·8.5 / 7·8·8 / 9·8·8 / 8·8·7 / 8·7·8 / 7·7.5·8 | 7.83 (18/18 subagent cycle r83 - CI quota still exhausted, critics ran as subagents per the owner; +0.19 vs 34, best shards 9 iOS and 8.5 architecture - the keep-alive and dedupe batches show; weakest 7 billing/startup-reconciliation, permissions re-ask, product retention control) |
| 36 (subagents) | bef5787 tree | 8·8·8 / 8·8·8 / 7·8·7 / 8·5·8 / 7·8·8 / 8·8·8 | 7.67 (18/18 subagent cycle r84 - CI quota still exhausted, critics ran as subagents; -0.16 vs 35, within critic variance; weakest 5 permissions (iOS gallery metadata request without a purpose string - fixed since in f088872); the cycle's HIGH/MEDIUM findings are being landed as gated batches) |
| 37 (subagents) | fdc680e tree | 7·7·7.5 / 8·9·7 / 8·9·7.5 / 8·8·8 / 8·7·8 / 7.5·8·7 | 7.75 (18/18 subagent cycle r85 - CI quota still exhausted; +0.08 vs 36; best 9 (android, ios); weakest 7 (code, security, monetization, permissions, product); already fixed since the snapshot: v3 erase/backup, capture user-file deletion, consent privacy options, practice insert guard) |
| 38 (subagents) | 8a189ec tree | 8·9·8 / 6.5·8.5·6.5 / 6·8·8 / 9·8.5·7 / 6.5·7·9 / 8.5·4·7.5 | 7.53 (18/18 subagent cycle r86 - quota recovered; shard set redefined this cycle so the average compares only roughly with 37; best 9 (backup-erase, permissions, ios); weakest 4 product-completeness (no teaching surface, no full exam-pattern mock from the bank, thin engagement), 6 question-bank (generated pack not loaded by the app, practice loads only 500 of 782, topicId free text, A-biased keys), 6.5 practice/revision-planner/performance; HIGH/MEDIUM findings being landed as gated batches) |
| 39 (subagents) | 59c4cb8 tree | 8.5·9.5·8 / 7·9·7 / 7.5·9·8 / 9.2·8.5·6.5 / 5·6.5·9 / 8.5·6·7 | 7.76 (18/18 subagent cycle r87 - all shards reported; best 9.5 backup-erase; weakest 5 performance (practice loaded the whole bank), 6 product-completeness (bank cannot fill a 180-question NEET mock; little teaching content), 6.5 code-structure (god file/duplication) and web-desktop (web CDN flag only documented at review time); findings being landed as gated batches) |
| 40 (subagents) | master tree (snap-r88) | 8·9·8.5 / 7·8.5·7 / 7.5·8.5·9 / 9·8·6.5 / 8·7.5·8.5 / 9·6.5·8 | 8.00 (18/18 subagent cycle r88 - +0.24 vs 39; best 9 (backup-erase, monetization, permissions, tests); weakest 6.5 code-structure (duplicated OMR/JEE attempt shells, BackupService god method) and product-completeness (bank far below the million floor, no teaching surface, no JEE Advanced test path); findings being landed as gated batches) |
| Loop B dark | v1 6.0 (1.05:1 elevation) → v3 6.0 (2.59:1 overshot, on-card text 1.31–3.07:1) | rebalance round launched |

No domain has passed yet (needs every scorer > 9.5). The table stops at
cycle 40; every later round is in the dated sections further down (r91 to
r106) - the latest full panel is r105, average 8.12. Panel infra:
20-way GitHub Actions matrix on `study-companion-ci-temp`, multi-session
per worker via chunks; muse-ember-1.1-free primary, SubQ Savant Free
fallback when muse quota binds. Retries only for infrastructure failure,
never for low scores; a round is invalid until all dispatched shards report.

## Feature-pipeline (spec) history

Research → synthesis → critic → validation loop passed at **4.00/5**
(2.6 → 3.55 → 3.75 → 4.00). Validation: 77/77 citations (75 verified,
2 strikes applied) + delta 19/19. `FEATURE_SET.md` ratified 2026-12-10,
then amended same day by owner override: AdMob + Google Billing on
Android/web, iOS monetization on standby.

## Milestones

- M0 scaffold: done (Android/web/Linux builds green)
- M1 FSRS-6 + 106 seed + iOS spike note: done, VM-gated
- M2 Drift data layer + backup + import validators/fixtures: done, VM-gated
- M3 Vault + capture + permission lifecycle: done, VM-gated (111 tests)
- M4 review queue + AdMob/Billing: done, VM-gated (142 tests)
- M5a NEET OMR + M6 syllabus/dashboard/nav: done, VM-gated (171 tests)
- Hardening (settings/premium/backup UI, leak fix, integration tests): done, VM-gated (192 tests)
- M5b JEE CBT numeric mode: done (JEE Main/CBT, drafts and key editing ship)
- M7a Android blocker attempt (FGS/overlay/usage-stats): in progress
- M8a reminders: done, VM-gated (hour-level inexact on Android by design -
  exact alarms are never requested; iOS rolling window)
- M3.5 real-user pilot, M8a signed release + reliability-budget measurement:
  pending (release build needs the Android release AOT that the VM lacks)

## VM hygiene (recorded 2026-12-11)

Freed ~2.4 GB of orchestrator-created build artifacts on the VM
(build/ 2.2 GB, .dart_tool, gate logs); disk back to ~33 GB free.
Shared AVDs, other agents' worktrees/logs, the Flutter SDK and the
shared Gradle cache were left untouched. Gradle daemons were stopped
with `./gradlew --stop` (in `android/`) before clearing the corrupted
transforms cache on 2026-12-11.

## Drive mirror

Drive progress log: `~/studycompanion-drive/STUDYCOMPANION_PROGRESS.md`
(Drive folder 1b6J5lcbaGX1dj-0qnNCLki9OuX9lfpz9, file
1f-_kECHD702VQc_ZTo7K59nvmAHTOkck, created 2026-12-11). Orchestrator
appends timestamped entries there and re-uploads via drive_api.py
(`update_file`); this repo file remains the canonical tracker.

## Panel round 12 (2026-12-12) - INVALID, quota

13/18 shards hit the model free-tier quota on GitHub Actions
(`Free usage limit reached`); a retry of exactly those chunks failed
identically. Not a score round: 5 valid shards only (ios 6·6,
permissions 5, monetization 5, product 5; avg 5.4 over 5 shards, no
quorum). Artifacts: /tmp/opencode/artifacts-r12 and
/tmp/opencode/artifacts-r12-retry. Retry when quota recovers.

## Panel round 91 (2026-12-19) - valid 18/18, bar not met

All 18 shard reports present (subagent critics, snapshot /tmp/opencode/panel-r91-snapshot).
Scores: data 8.5, backup 8.5, omr 8.5, practice 7, fsrs 9, planner 8.5, bank 8.5,
design 9, monetization 9, permissions 9, security 9.5, structure 7, performance 8,
web/desktop 7, apple 9, tests 9, product 7, focus 9. Average 8.39 (round 90: 8.33).
Pass bar is EVERY scorer > 9.5: not met; no shard is above 9.5 yet.

Fixed after the round (each gated in CI): mock papers no longer sample paragraph
children without their passage; review sessions no longer restart on a finished
plan-pinned sitting; the desktop capture-folder migration now rewrites stored
image paths before the sweep; NEET multi-key grading follows the NTA rule;
partial multi-correct credit reaches mastery and the result view; the bank sampler
got its (status, random_key, id) covering index (schema v8); imported profiles are
compacted after replace; CI now runs the merged-manifest permission check.

Known open items: code-structure duplication between the OMR and JEE shells
(shard 11), the web export gap (shard 13), engagement/coach/teaching depth
(shard 16), and content scale (uniform-fill and type-fill rounds continue).

## Panel round 100 (2026-12-21) - valid 18/18, bar not met

All 18 shard reports present (subagent critics, snapshot /tmp/opencode/panel-r100-snapshot).
Scores: data-model 8.5, backup-erase 9, omr-jee 9, practice-question 8, fsrs-review 9,
revision-planner 9, question-bank 8, design-ux 9, monetization 9, permissions-privacy 9.5,
security 9.5, code-structure 8, performance 8.5, web-desktop 8, ios-macos 9, tests 9,
product-completeness 7.5, focus-reminders 9. Average 8.69 (round 99: 8.28).
Pass bar is EVERY scorer > 9.5: not met; the max is 9.5 (permissions-privacy, security).

Fixed after the round (each gated in CI): mastery-band fills now meet the 3:1
non-text contrast with a guard test; malformed backup rows fail as named errors
(settings/entitlement included, before their first parse); the subject/type count
is cached per exam filter and cleared on every bank write; pack stamps carry a
parser version and the skip also requires the pack's ledger rows; deck/drill
buttons name their target; the pre-start coverage applies the sampler's
BIOLOGY->BOTANY/ZOOLOGY rule; a rejected privacy-options future no longer hangs
the tap; only card-referenced backup images are written; the attempt shells share
AttemptTicker, AttemptRun and one reattempt reset; the policy names exported
backups as the user's to delete. CI also fails on Drift codegen drift and when a
library is absent from lcov, and the coverage floor is 75 (measured 75.96;
raised since - the live floor is GLOBAL_FLOOR = 87.0 in tool/check_coverage.py).

Known open items: the attempt-shell controller's remaining members (timer
construction, draft apply, submit epilogue), FSRS-7/17/19-param *reading* compat
with a preset store, web backup (web runtime), macOS TEST_HOST (Apple build), the
native Android blocker service (device), and the owner-side content scale and
difficulty spread.

## Panel round 101 (2026-12-21) - valid 18/18, bar not met

Scores: data-model 9, backup-erase 9.4, omr-jee 9, practice-question 8,
fsrs-review 9, revision-planner 9, question-bank 8, design-ux 9, monetization 9.5,
permissions-privacy 9.5, security 9.5 (second-pass review by the permissions
critic - the assigned shard's own report was lost to a mis-routed follow-up),
code-structure 8.5, performance 9, web-desktop 8.5, ios-macos 9.3, tests 9,
product-completeness 8.5, focus-reminders 9. Average 8.93 (round 100: 8.69).
Pass bar is EVERY scorer > 9.5: not met; the max is 9.5.

Fixed after the round (each gated in CI): an MCQ with a fractional key is
keyless instead of ungradeable; positive partial awards are not counted as
wrong; the quick-log cause tag re-clamps when Wrong drops; formatCode reaches
the parsed question; the practice stopwatch pauses in the background; the
revision drill requires a scheduled due card; untimed quick-test drafts never
expire; backup post-commit cleanups cannot report a committed import/export as
failed; the Vault-add completion is keyed to its question; pack retirement
reads DISTINCT pack ids; the progress report and digest share one history
read; input error text uses the text-safe ink; a hot -journal sidecar is
quarantined too; card photos carry text alternatives; the layering guard
catches any new plugin in core; the privacy policy's section cross-reference
is fixed; a database from a newer build is refused; ad consent is re-checked
on resume; the revision budget persists; the weak-chapter ranking gets the
real exam weightage; the holdout sort is deterministic; backup apply resolves
both image forms; the revision model needs a real margin before claiming a
learned pattern. The attempt controller now owns run state, clock, ticker,
draft restore and submit/reattempt for both shells.

Known open items: the remaining attempt-shell state split, FSRS-7/17/19-param
*reading* compat with a preset store, web backup and browser runtime, macOS
TEST_HOST (Apple build), desktop file-permission hardening, CHECK constraints,
per-area coverage floors, engagement/teaching depth, and the owner-side
content scale and difficulty spread.

## Panel round 104 (2026-12-22) - valid 18/18, bar not met

18 shard reports (subagent critics on a frozen snapshot; S9 stalled once and
was respawned as an infrastructure retry). Average 8.10: weakest 6.5
(question-bank content - owner-side), best 9.0 (database). Pass bar is EVERY
scorer > 9.5: not met, so the cycle is parked and never retried to raise a
score. Its findings fed the fix queue; the fixed ones landed in the gated
batches of the day (numeric keypad, Advanced shape marks, exam-scoped
syllabus progress, capture-migration strictness, backup barrier, Again-card
rejoin, per-module coverage floors, matrix-match in the attempt shells).

## Panel round 105 (2026-12-22) - valid 18/18, bar not met

All 18 reports present. Scores: S1 8.0, S2 8.0, S3 8.5, S4 7.8, S5 8.2,
S6 8.0, S7 7.0, S8 7.5, S9 9.0, S10 8.7, S11 8.8, S12 7.5, S13 8.0, S14 8.0,
S15 8.5, S16 8.0, S17 8.2, S18 8.4 - average 8.12, best 9.0, weakest 7.0.
Pass bar is EVERY scorer > 9.5: not met, parked, no retry. Its HIGH/MED
findings were fixed in the gated batch dede6b1 and the follow-ups; the
matrix-match attempt family, the a11y/resilience slice and the blocker
session clock were part of it.
