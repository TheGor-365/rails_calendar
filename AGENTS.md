# Rails Calendar — mandatory contributor / coding-agent instructions

Applies repository-wide, including nested UI, tests, localization and generated code.

## Before starting any task
1. Read `docs/RAILS_CALENDAR_EXECUTION_STATUS.md` (current continuation at top + latest checkpoint at end) and `docs/RAILS_CALENDAR_DELIVERY_CHECKLIST.md` (active NEXT and completed gates).
2. Work from exact branch/SHA, preserve existing local/prod boundaries, don't repeat checked gates. Update both living documents when evidence changes.
3. For **any UI/UX work**, including a small copy/icon/style adjustment, first read **[White Atlas design system v2](docs/WHITE_ATLAS_UI_CONTRACT_2026-11-15.md)** in full, then current target ERB/SCSS/Stimulus, existing shared components and reference screens (cabinet/profile, capabilities, setup, calendar as appropriate). State reference, reuse, interaction/geometry and scope before implementation. Do not use historical screenshots or plans as current implementation proof.
4. No parallel design system, arbitrary global overrides, glued icons, metadata outside its clickable row, empty action wrappers, missing responsive/reduced-motion behavior, raw unlocalized UI copy, unguarded private data or invented states. Use existing tokens, semantic controls, shared record pattern, branded confirmation and dialog system. Check real geometry and all supported UI locales.
5. Code, CI, local install, manual evidence and release are distinct. Add relevant regression tests, run JS/CSS build and exact CI, report visual/functional evidence, limitations and NEXT. No schema/production/provider/send change unless explicitly in approved scope. Never commit secrets or raw owner screenshots.

These are required project instructions, not a guarantee that an external chat automatically reads this repository. Future operators must read and enforce them before creating pages.
