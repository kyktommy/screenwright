---
name: sync-docs
description: Update SPEC.md and CLAUDE.md from the work done in the current session. Manual only — run when the user explicitly asks to sync/update the docs (e.g. "/sync-docs", "update the docs", "update SPEC and CLAUDE"). Do NOT run automatically after edits.
---

# Sync Docs (SPEC.md + CLAUDE.md)

Reconcile the two project docs with what actually changed in **this session**. Run only when explicitly invoked.

## The two docs have different jobs

- **[CLAUDE.md](../../../CLAUDE.md)** — the *working brief*: what exists, what bites, the design direction. Terse. Four areas to touch:
  - **Stack** — only if a new framework/dependency entered (this project is "Apple frameworks only" — note when something stays within that).
  - **Features** — one dense bullet per user-facing capability.
  - **Pitfalls** — *scars*. Each bullet is a non-obvious rule that, if broken, causes a real bug. Lead with the rule in bold, then the consequence. Only add something you actually hit or designed around this session.
  - **UX Direction** — only if a new interaction principle was established (e.g. "share is one gesture").
- **[SPEC.md](../../../SPEC.md)** — the *full behavioral spec*: intent and patterns, **not** code or color values. Structure to preserve:
  - Most sections are **Rules** (bulleted behavior) + **Why** (the reasoning / the gotcha that earns the rule its keep).
  - Update or add the relevant feature section; keep the voice ("patterns and intent, not values").
  - Also update, when affected: **Launcher**, **Settings**, **Architecture Summary**, **Key decisions (the load-bearing ones)**, **Sandbox & entitlements**.

## Procedure

1. **Gather the diff of the session.** Review what was added/changed: new files, new entitlements, new pitfalls discovered, UX decisions made. Use the conversation + `git diff` / `git status` if unsure. Do not document speculative or half-finished work.
2. **Classify each change** by where it belongs (Feature? Pitfall/scar? UX principle? Architecture? Entitlement?). A single change often touches several places (e.g. a new feature → CLAUDE Features + SPEC section + SPEC Architecture + entitlement).
3. **Edit surgically.** Match the surrounding density, voice, and formatting exactly. CLAUDE pitfalls are bold-rule-then-consequence; SPEC sections are Rules/Why. Don't restructure existing prose — insert alongside it.
4. **Prefer the load-bearing detail.** Record the thing that was *non-obvious* (the signature scheme, the entitlement, the singleton-because-no-environment reason), not boilerplate a reader could infer from the code.
5. **Cross-link.** SPEC sections reference each other with anchors; CLAUDE links to SPEC. Keep those intact.
6. **Verify.** Build (`xcodebuild -scheme screenwright -configuration Debug build`) if code also changed, and re-read the edited sections to confirm they're accurate and not duplicated elsewhere.

## Guardrails

- **Manual only.** Never trigger this from a generic "update docs after editing" instinct — only on an explicit request.
- **No invention.** If a behavior isn't actually implemented this session, don't write it. When unsure whether something landed, check the code.
- **Don't bloat.** These docs stay scannable. Tighten or merge a bullet rather than appending a near-duplicate.
- **Project scope only** (global rule): never write outside the project root.
