# Rails Calendar — living delivery checklist
Updated 2026-11-29. NEXT = CF0.1 (finish existing lifecycle test/claim audit, then implement CF0.2/CF0.3); RELEASE_NEXT = REL.0 (read-only production baseline and scoped catch-up inventory, parallel). This tracker is the mutable checklist; detailed scope remains in Commercial Funnel Master Plan. [Continuous delivery protocol](RAILS_CALENDAR_CONTINUOUS_DELIVERY_MASTER_2026-11-29.md). Checkboxes are local acceptance only; separate production checkboxes below. Do not repeat checked scope. Evidence before checkmark.
 
## Functional acceptance
- [x] **BASE.1** — Local exact bc2dc85 launch; build and isolated DB guard. Local: PASS; production: N/A local baseline.
- [ ] **BASE.2** — Confirmation Adapter 9/9 + Scroll Recovery automated gate. Local: CI PASS; manual partial; production: NOT VERIFIED.
- [x] **BASE.3** — Workspace/Cabinet/Profile desktop/400 visual smoke. Local: PASS (limited scope); production: NOT VERIFIED.
- [x] **BASE.4** — Branded discard warning renders. Local: PASS (display only); production: NOT VERIFIED.
- [ ] **CF0.1** — Audit lifecycle, source, tests and actual missing claim. Local: PARTIAL source inspected; targeted tests/claim evidence pending; production: OPEN.
- [ ] **CF0.2** — Expiry/revoke/claim/reissue history and safe recipient binding if needed. Local: TODO; production: OPEN.
- [ ] **CF0.3** — Invite → verified claim → persisted draft → submit → owner inbox. Local: TODO; production: OPEN.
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
- [ ] REL.0 — verify actual deployed SHA/service/branch/health, PR82, delta and release prerequisites; safe catch-up candidate. No current live verification in this planning turn.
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
 
## Per-item evidence template (append/update, not reset)
ID | state (TODO/CODE/CI_PASS/LOCAL_PASS/RELEASE_READY/PROD_PASS/BLOCKED) | code SHA | CI URLs | local operator evidence | AI evidence or N/A | release SHA/URL/deployment/smoke or N/A | blockers | next action.
