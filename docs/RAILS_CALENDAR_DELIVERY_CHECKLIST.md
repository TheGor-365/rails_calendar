# Rails Calendar — living delivery checklist
Updated 2026-11-30. NEXT = AI1.3 CI/recovery → AI2 (commercial AI-first invitation; then AI3–AI4 and CF0.2a/2b/3 combined acceptance); RELEASE_NEXT = REL.0 (read-only production baseline and scoped catch-up inventory, parallel). This tracker is the mutable checklist; detailed scope remains in Commercial Funnel Master Plan. [Continuous delivery protocol](RAILS_CALENDAR_CONTINUOUS_DELIVERY_MASTER_2026-11-29.md). Checkboxes are local acceptance only; separate production checkboxes below. Do not repeat checked scope. Evidence before checkmark.
 
## AI-first invitation priority (owner directive 2026-11-30)
[AI-first master and prompt contract](RAILS_CALENDAR_AI_FIRST_INVITATION_MASTER_2026-11-30.md). This overrides the old execution order; CF0 privacy and REL.0 remain mandatory.
- [ ] AI0 — owner commercial entry, compact banners/actions, language, scoped quiz ACL; CODE commits 53d7703, 37853df, e939e04, 8cabb83, 4447afd, 637c383; old browser expectation corrected; CI PASS at 9862a83, local acceptance OPEN.
- [ ] AI1 — approved capability/history projector, adaptive questions, bounded AI operation. Protocol 9bf72ce, context ad8da0c, initial bounded provider operation f98fb89; CI PASS at 9862a83. Session/API 5769490 and integration tests 0db6c29; fresh CI, recovery/follow-up rounds, UI and real-provider validation OPEN.
- [ ] AI2 — canonical immutable package, dual persisted/exportable artifacts, localization, revision/ACL.
- [ ] AI3 — single-screen live AI composer, autosave, preview and edit.
- [ ] AI4 — explicit addressed send, role-safe downstream projections, end-to-end CF0 acceptance.

## Functional acceptance
- [x] **BASE.1** — Local exact bc2dc85 launch; build and isolated DB guard. Local: PASS; production: N/A local baseline.
- [ ] **BASE.2** — Confirmation Adapter 9/9 + Scroll Recovery automated gate. Local: CI PASS; manual partial; production: NOT VERIFIED.
- [x] **BASE.3** — Workspace/Cabinet/Profile desktop/400 visual smoke. Local: PASS (limited scope); production: NOT VERIFIED.
- [x] **BASE.4** — Branded discard warning renders. Local: PASS (display only); production: NOT VERIFIED.
- [x] **CF0.1** — Audit of source/claim/ACL/routes/tests finished; exact feature SHA 71652ddd Rails/Chrome + PG18 schema and deployed-baseline upgrade + Security Audit SUCCESS (push and PR). Code audit accepted; manual reissue browser acceptance remains CF0.2; production OPEN.
- [ ] **CF0.2** — CODE SHA 71652ddd: nullable self-FK reissue ancestry, fresh token, owner-only history and RU/EN action, owner-scoped source and two synthetic integration tests. CI_PASS exact code SHA 71652ddd (push and PR); local owner issue/reissue browser PASS (new #3 from #2, calendar/library/notification); client claim and old token rejection manually open. No arbitrary client inbox assignment. Production: OPEN.
- [ ] **CF0.2a** — Owner-directed priority: select exact verified recipient through authorized contact or exact address (no global account enumeration); explicit single send action after review, persist recipient and issued/read state, recipient-only inbox with unread count and safe preview/claim without bearer link; anonymous link fallback remains separate. Local synthetic pilot, negative ACL and replay tests required.
- [ ] **CF0.2b** — Client requests navigation and role-scoped month/day activity, unread badge, open/read and continuation links. No owner private events, hours or draft material; distinguish invitation from submitted request. Owner receives claim/submit events. Test both roles and duplicate guards.
- [ ] **CF0 privacy boundary** — Read-only Activity/Outbox/journal/live/calendar/export masking implemented at `c92b43c` + `24d9080`; `c92b43c` all four CI PASS, exact `24d9080` all four workflows PASS; manual two-account negative path still OPEN. [Detailed checkpoint](CF0_SUBMISSION_PRIVACY_PROJECTIONS_2026-11-29.md). No prod release.
- [ ] **CF0.3** — Existing invite claim/edit/submit and owner inbox tests audited; 71652ddd adds fresh reissue to verified-client claim and cabinet draft test. Full combined flow and browser acceptance still TODO; production: OPEN.
- [ ] **CF1.1** — Approved capability readiness and targeted missing-data questions. Local: TODO; production: OPEN.
- [ ] **CF1.2** — Private availability/capacity and context projector. Local: TODO; production: OPEN.
- [ ] **CF1.3** — Versioned operation schemas/prompts/consent/budget tests. Local: TODO; production: OPEN.
- [ ] **CF2.1** — Structured capability-grounded preliminary proposal. Local: TODO; production: OPEN.
- [ ] **CF2.2** — Role-specific dual preview and ACL. Local: TODO; production: OPEN.
- [ ] **CF2.3** — Versioned owner edits/share approval/invite/email composer. Local: TODO; production: OPEN.
- [ ] **CF2.4** — Client preview/claim/auth resume and persistence. Local: TODO; production: OPEN.
- [ ] **CF3.1** — Capability-derived client builder/catalogue/free entry. Local: TODO; production: OPEN.
- [ ] **CF3.2** — Shared draft/autosave/refinement/submit lifecycle. Local: TODO; production: OPEN.
- [ ] **CF4.1** — Adaptive discovery and unknown resolution. Local: TODO; production: OPEN.
- [ ] **CF4.2** — 12-section spec/R-ID/provenance/versioning. Local: TODO; production: OPEN.
- [ ] **CF4.3** — Professional technical package and dual projections/export. Local: TODO; production: OPEN.
- [ ] **CF5.1** — Targeted AI patch/diff/impact/conflict handling. Local: TODO; production: OPEN.
- [ ] **CF5.2** — Client change review and exact-version approvals. Local: TODO; production: OPEN.
- [ ] **CF5.3** — Shared commercial package and contract readiness. Local: TODO; production: OPEN.
- [ ] **CF6.1** — Two-party exact agreement and amendments. Local: TODO; production: OPEN.
- [ ] **CF6.2** — Atomic project/task/milestone activation. Local: TODO; production: OPEN.
- [ ] **CF6.3** — Role-specific month/day calendars/status/comments/notifications. Local: TODO; production: OPEN.
- [ ] **CF7.1** — Deliverables/evidence/review/change orders/handoff. Local: TODO; production: OPEN.
- [ ] **CF7.2** — Both full journeys and remaining relevant QA. Local: TODO; production: OPEN.
- [ ] **CF8.1** — Final cumulative production readiness and release reconciliation. Local: TODO; production: OPEN.
- [ ] **CF8.2** — Authorized real-client pilot and commercial metrics. Local: TODO; production: OPEN.
 
## Production release queue
- [ ] REL.0 — Read-only Railway VERIFIED 2026-11-29: web deployed 90d7a817 (branch feat/client-owner-pilot-2026-11-13), SLEEPING, Postgres online with volume, no staged change, no recent warning/failure. R1A PR82 SHA 558cf80b: 13 commits ahead, one additive AI ledger migration, historical six CI/security/upgrade checks green. NOT RELEASE_READY: no verified production backup/restore, browser baseline, targeted approval or smoke. Production not touched.
- [ ] REL.1 — earliest accepted shell/CF0 slice available in production.
- [ ] REL.2 — CF1 readiness/capacity/owner AI accepted slices available.
- [ ] REL.3 — CF2/CF3 both entry slices available.
- [ ] REL.4 — CF4/CF5 spec/revision slices available.
- [ ] REL.5 — CF6 agreement/project/calendar slices available.
- [ ] REL.6 — CF7 delivery slices available.
- [ ] REL.7 — CF8 cumulative production validation. 
Expand each release group into per-slice IDs as features are accepted; record exact release SHA and smoke. Do not defer all releases to CF8. If a slice is blocked, add reason/dependency and continue independent work; no blanket release claim.
 
## Evidence / unresolved
BASE.1–4: local bc2dc85755e00524cd36a487da73ec9ebeb09593; CI 46194139753 (521 Rails + 74 Chrome; 9279 assertions, no errors/failures/skips; both PG18 jobs), Security 46194139773; operator Nov29 launch and screenshots, docs 36165c4,69df2f2,ecbc198. BASE.2 automated accepted only; manual Back/cancel/discard/other confirmations open; exact 390/320 pending; client avatar broken, owner placeholder, Edit Link and console messages outstanding. BASE.4 only warning display, not outcome. Keep these scoped and address on relevant slices. Existing production reported running but deployed SHA/health not reverified; no production checkboxes earned. Grok connected per operator, actual new real test not evidenced. No code/deploy in this documentation revision.
 
**2026-11-29 CF0 + REL.0 evidence:**
- Feature commit: https://github.com/TheGor-365/rails_calendar/commit/71652dddf3c9a8bfcd4204a63ae3d7c225c06c92 (8 files, 2 new integration tests, additive migration 20261129090000).
- Security audit PASS: https://github.com/TheGor-365/rails_calendar/actions/runs/46256711040
- Exact code-SHA Rails CI: https://github.com/TheGor-365/rails_calendar/actions/runs/46256710967 (PG18 schema+upgrade PASS, model/controller stage passed, Chrome Rails system and PG18 checks SUCCESS).
- NEXT CF0.2a then CF0.2b and CF0.3; owner-side reissue accepted, recipient delivery outstanding. RELEASE_NEXT REL.0 until scope/backup/baseline/authorization. No local review DB mutation, paid AI or production deployment.

## Per-item evidence template (append/update, not reset)
ID | state (TODO/CODE/CI_PASS/LOCAL_PASS/RELEASE_READY/PROD_PASS/BLOCKED) | code SHA | CI URLs | local operator evidence | AI evidence or N/A | release SHA/URL/deployment/smoke or N/A | blockers | next action.

## 2026-11-30 — CF0 local migration checkpoint (operator terminal)
- Functional checkout `8c6ce88e76d2d7e2eb89766dc0c051e3b1951a21` verified; exact SHA CI 4/4 PASS previously recorded.
- ActiveRecord local development review database guard PASS via Unix socket. PostgreSQL server major 16; explicit matching pg_dump/pg_restore 16.11 resolved incompatible archive-header error from previous mixed toolchain. Fresh restricted backup at UTC 17:44:49; archive read and SHA256 PASS; full restore rehearsal NOT performed.
- Old review Puma stopped; additive migration `20261129120000` applied and version row verified (two nullable invitation pause timestamps). No need to repeat migration.
- New Puma launch attempted; `/up` HTTP 200 not obtained within script health window. Runtime/HTTP cause and current listener not yet established. Worktree became dirty; inspect diff, do not assume or discard changes. Status: DB_MIGRATION_PASS / LOCAL_START_BLOCKED / browser acceptance OPEN. Next: read-only listener, HTTP status, sanitized Puma startup log and git diff diagnostics; then targeted recovery. CF0.2a/2b/3 remain unchecked. No production deployment, provider call or production backup/restore evidence.

## 2026-11-30 — CF0 local HTTP smoke PASS (operator terminal)
- Supersedes LOCAL_START_BLOCKED immediately above: exact checkout `8c6ce88e76d2d7e2eb89766dc0c051e3b1951a21`, review Puma listener loopback 127.0.0.1:3003 PID 3135429; GET `/`, `/sign_in`, `/services` all HTTP 200, with Rails completion logs. `/up` returns 404 and is not defined in exact target routes; previous health failure was a probe error, not an application startup failure.
- Review DB migration `20261129120000` confirmed again. `git status --short` reports only ` M db/schema.rb`; unstaged diff output empty, exact reason not established, preserve until inspected (no reset or commit of generated schema).
- Status LOCAL_START_PASS (public routes only), CF0.2a/2b/3 manual acceptance OPEN. Next: owner addressed composer at `/workspace/invitations`, verified synthetic client in separate browser context, recipient-only preview and claim, draft privacy until explicit submit. No paid AI, real client delivery or production deployment in this checkpoint. REL.0 remains open.

## 2026-11-30 — CF0 dependency security remediation CI PASS
- Exact security code SHA `0307d924888bf41518c522959734a6f5a63ffa3c`: operator Ruby 3.4.13 / Bundler 2.6.9 conservative resolution reproduced in GitHub; only Gemfile.lock changed: websocket-driver 0.8.2 → 0.9.1, required websocket-extensions 0.1.5 → 0.3.0. GHSA-pf93-24xc-xgxc; no scanner ignores or unrelated dependency changes.
- All four exact-SHA workflows SUCCESS: Rails push [46478530598](https://github.com/TheGor-365/rails_calendar/actions/runs/46478530598), PR [46478541552](https://github.com/TheGor-365/rails_calendar/actions/runs/46478541552); Security push [46478530450](https://github.com/TheGor-365/rails_calendar/actions/runs/46478530450), PR [46478542546](https://github.com/TheGor-365/rails_calendar/actions/runs/46478542546). The previously recorded advisory-specific CI blocker is resolved at this code SHA; documentation HEAD has its own CI.
- Local review still last proven at `8c6ce88`, DB migration 20261129120000 applied, HTTP smoke PASS, generated schema status unresolved. Patched local runtime not yet confirmed; next: verify exact lock, prepare dependency installation without altering DB/schema, restart only scoped review Puma, verify loaded versions and real HTTP routes. Then CF0.2a/2b/3 synthetic operator acceptance; no checkbox advanced for manual tests. REL.0 production backup/restore and exact release approval remain OPEN. No production changes or paid provider calls.

## 2026-11-30 — CF0 patched local runtime PASS (operator terminal)
- Exact local security SHA `0307d924888bf41518c522959734a6f5a63ffa3c`; all four exact code workflows previously confirmed SUCCESS. Prior documentation HEAD `fcda5db04c45ea4171a3b9c9839e1e7cd921022e` independently CI 4/4 SUCCESS (Rails push 46479360310, PR 46479373840; Security push 46479360309, PR 46479373660).
- Clean RubyGems Bundler 2.6.9 launcher installed the locked websocket-driver 0.9.1 and websocket-extensions 0.3.0, resolving the local inherited Bundler launch blocker. Preflight loaded-spec versions and ActiveRecord review database identity PASS; old Puma stopped and scoped replacement PID 3165944 launched on 127.0.0.1:3003. Boot version marker SECURITY_RUNTIME=PASS; `/`, `/sign_in`, `/services` HTTP 200. LOCAL_REVIEW_START=PASS. No new migration or database mutation in this restart script; lockfile and pre-existing local schema content preserved. ` M db/schema.rb` remains unresolved; do not commit or discard without investigation.
- NEXT CF0.2a: operator Chrome owner `/workspace/invitations` and separate verified synthetic client browser `/client/invitations`; inspect before issuing one fictional addressed proposal, then recipient-only preview/read/claim, CF0.2b projections and CF0.3 draft persistence/privacy/explicit submit. No manual functional acceptance yet, no checkbox advanced. REL.0 backup/restore rehearsal and exact production authorization remain open; no Railway changes or paid AI calls.

## 2026-11-30 — owner-directed AI-first commercial invitation pivot
Screenshots on local 0307d92: operator created legacy internal intake #3 and used static two-question quiz; not addressed invitation delivery or CF0.2a acceptance. Preserve record. Owner requires AI-first single-screen generation/refinement, no redundant banners/consent checkbox on entry, neutral commercial language, identical shared facts in human-first and technical-first files. [Current master](RAILS_CALENDAR_AI_FIRST_INVITATION_MASTER_2026-11-30.md). CODE 53d7703 owner entry redirect/local pilot + scoped quiz; 37853df compact banners/actions; e939e04 terminology RU/EN/ES/HY targeted; 8cabb83 fixes compatibility for sole-owner unassigned legacy requests and test workspace setup; 9bf72ce structured prompt/question/package protocol and deterministic paired Markdown renderers. Earlier 53d7703/37853df Rails push failed (missing workspace legacy test assumption; 37853df 11 failures/1 error); corrective code published, fresh cumulative CI not yet accepted. No provider orchestration, persistent pair files, live single-screen composer or local visual validation yet. NEXT AI0 CI then AI1; no checkboxes earned; no production or paid AI calls. Old admin consent gate and local pilot safeguards retained.

## 2026-11-30 — AI0 regression alignment and AI1 context/discovery code
- Baseline 4447afd exact CI: both Security workflows PASS; Rails push and PR FAIL at browser stage. Rails push models/controllers 535 tests / 8704 assertions, zero failures/errors/skips; PG18 fresh and upgrade PASS; browser 80 tests / 1269 assertions, one failure: StickyRequestSideNavigationTest expected intentionally removed legacy creation link. 637c383 updates that expectation to assert one canonical entry; responsive/navigation and no-spend checks retained.
- AI1 context code ad8da0c: InvitationDraft::Context authorizes owner/workspace, requires current approved profile and policy, projects canonical capability classifications (private classifications only with explicit authorization), excludes private free-text summary/conditions/policy notes and foreign records, reuses approved current published catalogue, accepts up to three explicitly approved owner-supplied prior-work summaries with self-reported status. No persisted portfolio/history import exists; no query of client history or raw private files. Stable context digest and allowed CAP/HIST evidence IDs. Context tests added.
- AI1 discovery code f98fb89: InvitationDraft::Discovery initial one-round provider operation, explicit paid authorization, dev/test only, existing Grok model/config, strict question schema and envelope, always allows unknown/custom via Protocol, bounded output, no tools/store, existing AiSpendLedger + daily quota, input/prompt/schema fingerprint, settled replay cache, uncertain billing blocked. Mocked provider tests added: no consent/no spend, one call cached, invalid envelope/uncertain no retry. Actual provider call, authenticated POST/controller integration, answer persistence, follow-up rounds, session budget and UI not implemented. No claim of semantic safety or actual live model compatibility; raw supplied summaries/task must be reviewed before provider transfer.
- Latest code SHA f98fb89 CI started; Rails/Security not yet complete. AI0/AI1 checkboxes remain OPEN. Next exact cumulative CI, fix any regressions, then draft session/answer lifecycle and authenticated bounded POST, followed by AI2 canonical package and dual artifacts. No migration, local restart, paid Grok, production deploy or manual acceptance in this turn.

## 2026-11-30 — AI1.3 persistent discovery session and private JSON API
- Prior exact documentation HEAD 9862a835ea86188efa5382de592b0c0b99af2fb5 CI 4/4 SUCCESS: Rails push 46495678754 / PR 46495688906; Security push 46495678758 / PR 46495689043. Context/discovery code included; real provider and UI not tested.
- 5769490 adds additive migration 20261130190000_create_invitation_draft_sessions (new table only, workspace and ledger foreign keys, workspace-scoped creation key unique, checked state, lock_version); model and owner-only JSON endpoints under /workspace/invitation-drafts. Existing deployed baseline 90d7a817 is the CI PG18 upgrade fixture; candidate still needs CI. No change to checked-in older schema snapshot, per existing migration-first branch convention; no local/production migration run.
- Draft create is idempotent for same key + task; index/show read-only, no-store; local pilot and authenticated owner workspace mandatory. Discovery claims draft under row lock before network, requires explicit JSON boolean paid authorization, one initial attempt per draft, existing global quota/ledger and settled-result dedup; stores validated question cards and linked spend entry. No auto sending. Save per-question selected options/custom/unknown with optimistic revision conflict (409); unknown exclusive; ready means all current cards answered, not a generated invitation or accepted scope. Filter answer/history/title/key from parameter logs.
- 0db6c29 adds integration tests for no GET spend, creation idempotency, cross-owner/client/anonymous restrictions, mocked discovery, duplicate start, stale/invalid answer, reload persistence and provider failure without auto retry. No live Grok use. CI fresh/upgrade required table checks extended in this checkpoint.
- Limitations: only first discovery round; no session-wide multi-call budget, recovery of interrupted generating state/settled-but-unattached ledger result, answer-driven follow-up, authorized stored portfolio references, document package or UI yet. Existing global spend reservations are not an absolute provider invoice guarantee. Failed draft inputs are preserved; explicit recovery path still needed. No new local runtime or manual acceptance; local remains 0307d92. NEXT exact cumulative CI, then safe discovery recovery and AI2 canonical revision/package; no acceptance checkboxes advanced. REL.0 and production approval remain open.
