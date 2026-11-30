# CF0 — Invitation draft submission privacy, event projections and outbox metadata

Audit date: 2026-11-29. Repository: `TheGor-365/rails_calendar`. Draft PR #81. This is a branch-only engineering checkpoint, **not** a production release or manual two-account acceptance.

## Invariant
Before a verified client explicitly submits an invitation-derived `ProjectIntake`, the owner may see their original proposal and the fact that it was claimed, **not** the client's edited title, goal, questionnaire/scope revisions, requirements, AI outputs linked to that intake, event-derived timestamps/titles, direct intake URLs or exportable draft IDs. On submission the normal workspace/role authorization applies. Existing immutable events and outbox records must not be purged.

## Exact commits and automated evidence
- `ebb0767b095634466eeda21dbfe14b2ccfbf8f02`: `ProjectIntake.submitted_for_owner` and owner route/list/library/AI gating. `fc399c10759ea29ea3225b76e066476ebff19c14`: first before/after test. `e2112fae2fa193dc7793b477be4508427e3afe2a`: original checkpoint. Initial Rails CI **failed** with three older tests expecting pre-submit owner visibility and one unhandled `RecordNotFound`, not a green release.
- `9bda4376a9ed35003fe7383c2f12558a21bf796e`: direct hidden owner spec lookup returns HTTP 404; older owner-phase tests now explicitly submit first. **All four workflows SUCCESS** (Rails push 46302251101, PR 46302256129; Security push 46302251075, PR 46302256107).
- `c92b43ce2306687ae33cbc3883105691d9a720ac`: owner-visible `ActivityEvent` SQL scope; journal/list/export, unread and read endpoints, notification all/live, calendar canonical and fallback sources, outgoing intake links and invitation linked-ID export gated until submit. Adds synthetic before/after controller regression. **All four workflows SUCCESS** (Rails push 46302516483, PR 46302521436; Security push 46302516510, PR 46302521423), including PG18 schema/upgrade jobs.
- `6c3cad75eab3513da36a95d81a16179fcda0b800`: `DomainOutboxEvent.visible_for_owner` applied only to read-only `DomainOutbox::Health` metrics/preview; owner cabinet open-intake count now workspace scoped and excludes unsubmitted drafts. Replayer still sees the full queue; no replay or deletion performed.
- `24d908099b19381a68fcbe34804af45c45272f5f`: corrected test assertion block precedence in outbox privacy regression. **All four exact-SHA workflows SUCCESS**, including Chrome/system stage, PG18 schema and deployed-baseline upgrade: Rails push [46302702301](https://github.com/TheGor-365/rails_calendar/actions/runs/46302702301) and PR [46302707814](https://github.com/TheGor-365/rails_calendar/actions/runs/46302707814); Security push [46302702299](https://github.com/TheGor-365/rails_calendar/actions/runs/46302702299) and PR [46302707803](https://github.com/TheGor-365/rails_calendar/actions/runs/46302707803). This is CI acceptance only, not manual or production acceptance.

## Read-only source review
- `OwnerArtifactsController` intake-linked AI entries and requirement exports already use `submitted_for_owner`; invitations retain only owner-authored seed and preliminary preview. Linked intake ID is withheld until explicit submission.
- `OwnerAiAssistantController` uses owner professional-profile entries; `OwnerAiConversationsController` scopes conversations/files to signed-in owner's workspace; `OwnerAi::Navigator` dynamically searches owner service offerings, not draft intake titles. No provider calls made by this audit.
- Outbox envelopes have identifiers/types/versions, not client answer bodies. Their owner-facing health view nevertheless disclosed early activity types, counts and timing, so it now redacts hidden draft rows. **Operator health totals are intentionally privacy-filtered and may differ from the raw replay backlog.** Do not use them as global queue reconciliation.
- `ClientRequestInvitation` issued/claimed records remain owner-visible because they describe the owner's proposal and accepted invitation state. The client's `ProjectIntake` contents and revisions stay hidden.

## Open acceptance / risks
1. Automated four-workflow gate for `24d9080` is confirmed PASS; keep a fresh full manual role/route acceptance gate before release.
2. Fresh synthetic two-role Chrome test: owner and client across reissue/claim/draft edits/reload/submit; all direct links, JSON/TXT, unread counts, journal, month/day/hour calendar, Outbox, AI/library. Include other-owner and anonymous negative cases. The automated tests are not equivalent to operator acceptance.
3. Review other cross-surface query paths (e.g. future project/calendar/AI source renderers), stale cache/history, and export content before a release. No migration, no historical event purge, no local review DB changes, no Railway/production changes.

Next after privacy CI: dynamic calendar and library projection scoped by role; REL.0 backup/restore, production SHA and explicit release authorization remain independent hard gates.

## Local review preparation — operator evidence 2026-11-29
- Exact branch HEAD `8c6ce88e76d2d7e2eb89766dc0c051e3b1951a21`: all four CI workflows SUCCESS (Rails push 46303078198, PR 46303085447; Security push 46303078189, PR 46303085414).
- Operator terminal: clean detached `c1909bd63a1b37a56fd78b1a7a5fbf6708eac906`, fetched target, 42 commits ahead, ancestor check PASS; running review Puma Ruby 3.4.13, development, local client pilot enabled, loopback port 3003.
- Local review database archive created in restricted directory; SHA256 and pg_restore read checks PASS (203 KiB, 2026-11-29T20:13:27Z). Not a restore rehearsal. Version comparison found exactly one pending additive migration `20261129120000` (two nullable invitation pause timestamps), no applied versions absent from target. Checkout, migration, restart and browser acceptance remain OPEN. Production backup/restore and release authorization remain OPEN; no production changes.

## 2026-11-30 — CF0 local migration checkpoint (operator terminal)
- Functional checkout `8c6ce88e76d2d7e2eb89766dc0c051e3b1951a21` verified; exact SHA CI 4/4 PASS previously recorded.
- ActiveRecord local development review database guard PASS via Unix socket. PostgreSQL server major 16; explicit matching pg_dump/pg_restore 16.11 resolved incompatible archive-header error from previous mixed toolchain. Fresh restricted backup at UTC 17:44:49; archive read and SHA256 PASS; full restore rehearsal NOT performed.
- Old review Puma stopped; additive migration `20261129120000` applied and version row verified (two nullable invitation pause timestamps). No need to repeat migration.
- New Puma launch attempted; `/up` HTTP 200 not obtained within script health window. Runtime/HTTP cause and current listener not yet established. Worktree became dirty; inspect diff, do not assume or discard changes. Status: DB_MIGRATION_PASS / LOCAL_START_BLOCKED / browser acceptance OPEN. Next: read-only listener, HTTP status, sanitized Puma startup log and git diff diagnostics; then targeted recovery. CF0.2a/2b/3 remain unchecked. No production deployment, provider call or production backup/restore evidence.

## 2026-11-30 — CF0 local HTTP smoke PASS (operator terminal)
- Supersedes LOCAL_START_BLOCKED immediately above: exact checkout `8c6ce88e76d2d7e2eb89766dc0c051e3b1951a21`, review Puma listener loopback 127.0.0.1:3003 PID 3135429; GET `/`, `/sign_in`, `/services` all HTTP 200, with Rails completion logs. `/up` returns 404 and is not defined in exact target routes; previous health failure was a probe error, not an application startup failure.
- Review DB migration `20261129120000` confirmed again. `git status --short` reports only ` M db/schema.rb`; unstaged diff output empty, exact reason not established, preserve until inspected (no reset or commit of generated schema).
- Status LOCAL_START_PASS (public routes only), CF0.2a/2b/3 manual acceptance OPEN. Next: owner addressed composer at `/workspace/invitations`, verified synthetic client in separate browser context, recipient-only preview and claim, draft privacy until explicit submit. No paid AI, real client delivery or production deployment in this checkpoint. REL.0 remains open.

## 2026-11-30 — new dependency security release blocker
- Documentation HEAD `7b25879b54d8d2693302567f1cf36007dffe6454`: Security Audit push 46477459347 and PR 46477473884 FAIL only ruby-gem-audit; static and JavaScript audit PASS. Rails CI was in progress at inspection. Exact earlier functional SHA green on historical advisory database does not satisfy current security gate.
- Ruby audit log: advisory DB c31890ba65ef0ee6d07c6606fba3ffe83a676cf3, updated 2026-11-30; GHSA-pf93-24xc-xgxc, websocket-driver 0.8.2, scanner severity Critical, patched >=0.9.0. ActionCable locked requirement >=0.6.1 permits patched candidate. No ignore/disable. Generate targeted Bundler lock in isolated temp directory from exact base, review diff, commit fix and require fresh full CI before release. No dependency change applied yet. Local synthetic acceptance remains independent, not completed. Production exposure not assessed in this checkpoint.
