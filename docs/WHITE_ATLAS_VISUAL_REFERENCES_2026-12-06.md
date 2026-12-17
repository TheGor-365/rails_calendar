# White Atlas visual reference atlas — 2026-12-06

Normative companion to [canonical V2.0–V2.7](WHITE_ATLAS_UI_CONTRACT_2026-11-15.md), not a competing design system or delivery plan. Owner supplied screenshots of isolated local review runtime 07f4d190 on :3004; B1 preview rejected visually, other screenshots supplied as examples of desired visual language. Static images show layout, not animation, server ACL, exact CI or acceptance on release PR84. Use actual current source and tokens. Raw owner screenshots may contain account details, profile private content, spend, dates, unrelated browser tabs; never commit raw screenshots. Fourteen cropped/redacted owner-supplied screenshot references are included in this commit under `docs/white_atlas_references/2026-12-06/`. Browser chrome, account/contact data, private notes, financial values and unrelated record text were cropped or masked. These are appearance references only, not new runtime/ACL/motion evidence. Do not substitute invented screenshots.

| Reference | Sanitized image reference | What to reuse / what not to copy |
|---|---|---|
| Cabinet | [01-cabinet.jpg](white_atlas_references/2026-12-06/01-cabinet.jpg) | Primary page, compact path banner, three metric cards, section hierarchy, balanced layout; no private email or cost. |
| Profile modal | [02-profile-dialog.jpg](white_atlas_references/2026-12-06/02-profile-dialog.jpg) | Existing wa-page-dialog chrome, icon tiles, content cards, clear typography, private/public separation; not mixed-language controls. |
| Profile technology chips | [03-profile-chips.jpg](white_atlas_references/2026-12-06/03-profile-chips.jpg) | Green direct and blue conditional pills, icon spacing, group hierarchy; do not present private skills as public verified facts. |
| Nested AI workflow | [04-nested-ai-dialog.jpg](white_atlas_references/2026-12-06/04-nested-ai-dialog.jpg) | Single shell, breadcrumb and back, quiet side navigation, disabled provider state, contextual policy. |
| Knowledge sources | [05-knowledge-sources.jpg](white_atlas_references/2026-12-06/05-knowledge-sources.jpg) | Structured cards, icons, semantic data availability and privacy. |
| Competencies | [06-capabilities.jpg](white_atlas_references/2026-12-06/06-capabilities.jpg) | Expandable records, themed select, real selected state, aligned metadata, existing wa-accordion. |
| Profile interview | [07-profile-interview.jpg](white_atlas_references/2026-12-06/07-profile-interview.jpg) | Actual progress, left navigation, selected choice cards, compact sidebar. |
| AI ledger | [08-ai-ledger.jpg](white_atlas_references/2026-12-06/08-ai-ledger.jpg) | Icon-led records, aligned model/date/cost group, distinct action group; redact actual values and don't reproduce raw operation IDs as new copy. |
| History | [09-history.jpg](white_atlas_references/2026-12-06/09-history.jpg) | Filters, full record hit area, grouped events, compact metadata and right arrow. |
| Notifications | [10-notifications.jpg](white_atlas_references/2026-12-06/10-notifications.jpg) | Compact readable rows, meaningful state/action and spacing. |
| Library | [11-library.jpg](white_atlas_references/2026-12-06/11-library.jpg) | Scoped filters, counts, icon-led records, real status and metadata. |
| Month grid | [12-calendar-month.jpg](white_atlas_references/2026-12-06/12-calendar-month.jpg) | Preserve calendar structure and event semantics; negative reference for overly bright/thick grid edges. |
| Day group disclosure | [13-calendar-day.jpg](white_atlas_references/2026-12-06/13-calendar-day.jpg) | Preserve hour geometry, disclosure and event grouping; soften only structural gridlines. |
| Rejected B1 preview | [14-b1-rejected.jpg](white_atlas_references/2026-12-06/14-b1-rejected.jpg) | Negative reference: two parallel full projections, repeated prose and weak visual hierarchy. Never use as acceptance reference. |

## Source entrypoints verified in repository
- app/views/owner_setup/cabinet.html.erb, app/views/owner_setup/practice.html.erb (ws-owner-skill-list, ws-owner-skill-chip, conditional chip); app/assets/stylesheets/_rc_owner_cabinets.scss.
- app/javascript/controllers/wa_page_dialog_controller.js, app/javascript/controllers/wa_accordion_controller.js (native details; 240ms open / 200ms close, reverse and reduced motion), canonical shared record rows and tokens in _rc_design_system.scss and _rc_workspace_surface.scss.
- app/views/owner_invitation_drafts/composer.html.erb (live document and candidate preview targets, exact delivery document; inspect renderer before change); app/views/shared/_client_document_presentation.html.erb (already uses human_first optional technical accordion; preserve source and recipient authorization). Inspect actual calendar template/styles and computed cascade before altering grid. Do not infer current implementation from reference images alone.

## Mandatory before generating
Record PREGEN: exact SHA + role/route; AGENTS and full V2.0–V2.7; current NEXT and release cursor; applicable master contracts; available reference images and source read; reused component classes/controllers; ACL/source/version and protected dock; viewport/motion/locale/tests. Inspect the linked screenshot assets; if an asset is unavailable, state the gap and obtain it before affected visual generation. Acceptance is not automatically implied by this atlas. Owner review of changed screens remains required.

## Embedded screenshot references

### 01-cabinet

![Sanitized 01-cabinet](white_atlas_references/2026-12-06/01-cabinet.jpg)

### 02-profile-dialog

![Sanitized 02-profile-dialog](white_atlas_references/2026-12-06/02-profile-dialog.jpg)

### 03-profile-chips

![Sanitized 03-profile-chips](white_atlas_references/2026-12-06/03-profile-chips.jpg)

### 04-nested-ai-dialog

![Sanitized 04-nested-ai-dialog](white_atlas_references/2026-12-06/04-nested-ai-dialog.jpg)

### 05-knowledge-sources

![Sanitized 05-knowledge-sources](white_atlas_references/2026-12-06/05-knowledge-sources.jpg)

### 06-capabilities

![Sanitized 06-capabilities](white_atlas_references/2026-12-06/06-capabilities.jpg)

### 07-profile-interview

![Sanitized 07-profile-interview](white_atlas_references/2026-12-06/07-profile-interview.jpg)

### 08-ai-ledger

![Sanitized 08-ai-ledger](white_atlas_references/2026-12-06/08-ai-ledger.jpg)

### 09-history

![Sanitized 09-history](white_atlas_references/2026-12-06/09-history.jpg)

### 10-notifications

![Sanitized 10-notifications](white_atlas_references/2026-12-06/10-notifications.jpg)

### 11-library

![Sanitized 11-library](white_atlas_references/2026-12-06/11-library.jpg)

### 12-calendar-month

![Sanitized 12-calendar-month](white_atlas_references/2026-12-06/12-calendar-month.jpg)

### 13-calendar-day

![Sanitized 13-calendar-day](white_atlas_references/2026-12-06/13-calendar-day.jpg)

### 14-b1-rejected

![Sanitized 14-b1-rejected](white_atlas_references/2026-12-06/14-b1-rejected.jpg)

## V2.6 guided interaction reference
Reuse embedded reference 07 (profile interview: graphical progress, navigation, selected choice cards), 06 (capability disclosure), 04 (nested modal), 09 (review index record rows). Trello is the owner's conceptual one-card interaction benchmark; no external Trello screenshot or feature claim is supplied. Require one visible active question, explicit navigation/save, actual persisted completion and return/correction; see canonical V2.6. No invented visual proof.

## V2.7 canonical chip and semantic reading reference
Reference 03 is the single chip visual authority; inspect profile markup and _rc_owner_cabinets.scss, remove per-screen color/geometry overrides. Reference 06 provides expandable cards, 07 compact step navigation and progress. B1 text review on c811c67 confirms role switching and disclosure but rejects icon clarity/centering, chip divergence and unstructured long copy. The canonical V2.7 R-1 semantic layout is a design target, not an actual screenshot; no invented visual evidence. Prefer one active section, compact index and exact-source disclosure; no crop or truncation of material facts.

## V2.12 navigation and guided workflow reference clarification
Reference 07 remains a reference for graphical progress and card interaction, not approval of fixed Rails questions or full-screen legacy interview. Use 02 profile and 04 nested AI modal for actual profile-first workflow, 03 chips, 06 progressive disclosure, existing V2.11 compact components. Owner 2026-12-07 screenshots of /workspace/setup A–F and generic dock are rejection evidence for current UX/semantic architecture, not assets to reproduce. No raw screenshots committed. Read all normative White Atlas sections through latest V2.12, not the historical V2.0–V2.7 wording above; inspect actual reference images and source before visual generation. No new modal framework; primary route classification and exact return semantics mandatory.
