# White Atlas visual reference atlas — 2026-12-06

Normative companion to [canonical V2.0–V2.5](WHITE_ATLAS_UI_CONTRACT_2026-11-15.md), not a competing design system or delivery plan. Owner supplied screenshots of isolated local review runtime 07f4d190 on :3004; B1 preview rejected visually, other screenshots supplied as examples of desired visual language. Static images show layout, not animation, server ACL, exact CI or acceptance on release PR84. Use actual current source and tokens. Raw owner screenshots may contain account details, profile private content, spend, dates, unrelated browser tabs; never commit raw screenshots. Sanitized screenshot assets are pending transfer; the filenames below designate the expected repository paths, not currently verified files. Do not substitute invented screenshots.

| Reference | Expected image in docs/white_atlas_references/2026-12-06/ | What to reuse / what not to copy |
|---|---|---|
| Cabinet | 01-cabinet.jpg | Primary page, compact path banner, three metric cards, section hierarchy, balanced layout; no private email or cost. |
| Profile modal | 02-profile-dialog.jpg | Existing wa-page-dialog chrome, icon tiles, content cards, clear typography, private/public separation; not mixed-language controls. |
| Profile technology chips | 03-profile-chips.jpg | Green direct and blue conditional pills, icon spacing, group hierarchy; do not present private skills as public verified facts. |
| Nested AI workflow | 04-nested-ai-dialog.jpg | Single shell, breadcrumb and back, quiet side navigation, disabled provider state, contextual policy. |
| Knowledge sources | 05-knowledge-sources.jpg | Structured cards, icons, semantic data availability and privacy. |
| Competencies | 06-capabilities.jpg | Expandable records, themed select, real selected state, aligned metadata, existing wa-accordion. |
| Profile interview | 07-profile-interview.jpg | Actual progress, left navigation, selected choice cards, compact sidebar. |
| AI ledger | 08-ai-ledger.jpg | Icon-led records, aligned model/date/cost group, distinct action group; redact actual values and don't reproduce raw operation IDs as new copy. |
| History | 09-history.jpg | Filters, full record hit area, grouped events, compact metadata and right arrow. |
| Notifications | 10-notifications.jpg | Compact readable rows, meaningful state/action and spacing. |
| Library | 11-library.jpg | Scoped filters, counts, icon-led records, real status and metadata. |
| Month grid | 12-calendar-month.jpg | Preserve calendar structure and event semantics; negative reference for overly bright/thick grid edges. |
| Day group disclosure | 13-calendar-day.jpg | Preserve hour geometry, disclosure and event grouping; soften only structural gridlines. |
| Rejected B1 preview | 14-b1-rejected.jpg | Negative reference: two parallel full projections, repeated prose and weak visual hierarchy. Never use as acceptance reference. |

## Source entrypoints verified in repository
- app/views/owner_setup/cabinet.html.erb, app/views/owner_setup/practice.html.erb (ws-owner-skill-list, ws-owner-skill-chip, conditional chip); app/assets/stylesheets/_rc_owner_cabinets.scss.
- app/javascript/controllers/wa_page_dialog_controller.js, app/javascript/controllers/wa_accordion_controller.js (native details; 240ms open / 200ms close, reverse and reduced motion), canonical shared record rows and tokens in _rc_design_system.scss and _rc_workspace_surface.scss.
- app/views/owner_invitation_drafts/composer.html.erb (live document and candidate preview targets, exact delivery document; inspect renderer before change); app/views/shared/_client_document_presentation.html.erb (already uses human_first optional technical accordion; preserve source and recipient authorization). Inspect actual calendar template/styles and computed cascade before altering grid. Do not infer current implementation from reference images alone.

## Mandatory before generating
Record PREGEN: exact SHA + role/route; AGENTS and full V2.0–V2.5; current NEXT and release cursor; applicable master contracts; available reference images and source read; reused component classes/controllers; ACL/source/version and protected dock; viewport/motion/locale/tests. If screenshot assets are not yet transferred, state that gap and obtain them before affected visual generation. Acceptance is not automatically implied by this atlas. Owner review of changed screens remains required.
