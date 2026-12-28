<!--
Thank you for the pull request. An automated staged review reads this
description, and maintainers decide from it, so clear facts here save rounds.
Remove HTML comments once filled in.
-->

## Summary

<!-- The concrete problem or need, and what this PR changes. Link the issue if there is one. -->

## Verification

<!--
What you ran (`make check`, `make harness`, etc.) and what you observed.
For runtime, daemon, packaging, or UI changes, state the iOS/macOS version,
bootstrap flavor (roothide/rootless) or Mac Catalyst / Simulator target, what
you did, and what happened. Attach before/after screenshots for UI changes.
State plainly what you could not test.
-->

## AI assistance

<!-- Harness and model, e.g. "Claude Code, Claude Opus"; "unknown" if your session does not tell you; "None" if no AI was used. -->

## Self Agent Review Report

<!--
Required for every pull request (enforced by the PR hygiene check).
Complete a staged self-review following .github/prompts/auto-code-review.md
before opening or updating the PR.
-->

### Stage 1: Requirement

<!-- Why this change is needed (fix vs addition), whether existing code already covers it, and why the scope is minimal. -->

### Stage 2: Implementation approach

<!-- Why this mechanism addresses the root cause, key Xrash invariants checked (iOS 15 floor, runtime backend resolution, on-demand xrashd, Mac Catalyst signing, packaging/localization rules), and what runtime/UI evidence is attached or pending. -->

### Stage 3: Code & Verification

<!-- Result of reviewing the full merge-base diff: edge cases, concurrency/memory/cleanup checks, tests/lints run, and known limitations or remaining risks. -->
