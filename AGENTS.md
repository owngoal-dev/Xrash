# Xrash

Crash reporter and symbolicator for iOS 15+ (roothide/rootless) and Mac Catalyst, with an on-demand `xrashd` helper.

Run `make check` and `make harness` to validate changes.

## PR Review & Hygiene

- Every pull request must include `## AI assistance` and `## Self Agent Review Report` covering Stage 1 (Requirement), Stage 2 (Implementation approach), and Stage 3 (Code & Verification) per `.github/pull_request_template.md`, enforced by the `PR hygiene` workflow.
- Automated staged PR reviews (`PR Review` workflow, rules in `.github/prompts/auto-code-review.md`) run read-only against PR diffs and publish advisory verdicts signed `*Xrash Bot*` with `auto-code-review:*` labels.

