# Repository Contribution Guide

**Scope:** the entire repository.

**Guiding principle:** Make the product fast, accurate, and a joy to use. Treat this as the default decision filter for architecture, UX, copy, testing, and documentation; when tradeoffs arise, protect all three qualities and make the tradeoff explicit.

Keep this file durable and repo-wide. User and developer instructions take precedence; a more-specific `AGENTS.md` governs its subtree. Documentation work must also follow [`docs/AGENTS.md`](docs/AGENTS.md).

## Repository shape

- SwiftUI/SwiftData iOS and iPadOS app in `TradingCardScanner/`.
- App and test targets are `TradingCardScanner` and `TradingCardScannerTests` in `TradingCardScanner.xcodeproj`.
- Use [`README.md`](README.md), [`docs/README.md`](docs/README.md), and the current audit/plan documents for product and release status. Source, tests, builds, and current evidence outrank stale plans.

## Where to start

Read the guide for the directory you are changing; when a change crosses a boundary, read both sides.

| Area | Guide |
| --- | --- |
| App-wide rules (storage session, ownership writes, concurrency) | [`TradingCardScanner/AGENTS.md`](TradingCardScanner/AGENTS.md) |
| Ownership, pricing, storage, history, scanner pipeline | [`TradingCardScanner/Services/AGENTS.md`](TradingCardScanner/Services/AGENTS.md) |
| Persisted identity, schema compatibility, money, provenance | [`TradingCardScanner/Models/AGENTS.md`](TradingCardScanner/Models/AGENTS.md) |
| UI lifecycle, navigation, async results, centering interaction | [`TradingCardScanner/Views/AGENTS.md`](TradingCardScanner/Views/AGENTS.md) |
| Game adapters, capabilities, recognition, activation | [`TradingCardScanner/Games/AGENTS.md`](TradingCardScanner/Games/AGENTS.md) |
| Choosing and interpreting app tests | [`TradingCardScannerTests/AGENTS.md`](TradingCardScannerTests/AGENTS.md) |
| Catalog generators, capture, replay, hosting scripts | [`scripts/AGENTS.md`](scripts/AGENTS.md) |
| Centering research, evidence, ground truth | [`review/AGENTS.md`](review/AGENTS.md) |
| Documentation | [`docs/AGENTS.md`](docs/AGENTS.md) |

## Working rules

- Inspect `git status --short` and relevant diffs before editing; preserve existing user changes and untracked files.
- Make the smallest focused change. Use `apply_patch`; do not rewrite unrelated files.
- Use an external SSD as the preferred/default location for build artifacts, derived data, dependency caches, compiler caches, and similar temporary or generated build data whenever one is available; use internal storage only as a fallback when no external SSD is available.
- Use the existing `TradingCardScanner-ProfileLocal` scheme for local builds and tests.
- Reuse DerivedData; a clean build costs about 90 s and an incremental one about 20 s. Give each workstream (worktree or branch) and configuration one persistent folder, for example `<SSD>/TradingCardScannerDerivedData/<workstream>/DebugRemoteLocal` and `<SSD>/TradingCardScannerDerivedData/<workstream>/ReleaseLocal-device`. Pass the same folder on every run. Do not create a new folder per run, delete it, or run `clean` unless you are diagnosing a build-system fault.
- Keep configurations apart. `xcodebuild test` and `build-for-testing` on ProfileLocal use DebugRemoteLocal, but a plain `xcodebuild build` on ProfileLocal builds ReleaseLocal (whole-module `-O`, about 5 minutes). For a compile check, pass `-configuration DebugRemoteLocal`. Build ReleaseLocal only for device installs and profiling, in its own folder.
- For tests, run `build-for-testing` once, then `test-without-building` with `-only-testing:` as often as needed against the same folder.
- The project sets `EAGER_COMPILATION_ALLOW_SCRIPTS` and `FUSE_BUILD_SCRIPT_PHASES`, so Run Script phases can run in parallel with each other and with test compilation. A script phase must declare every input and output. It must not read another script phase's output, and no compile step may depend on a script's output.
- Run the narrowest verification that exercises the changed behavior, then expand when risk warrants it: app code → `xcodebuild` with `-only-testing` for the affected classes; a catalog package → `swift test --package-path <Package>`; scripts → the focused `python3 -m unittest discover -s scripts/tests -p <test_file>.py`. A change that crosses one of those boundaries verifies both sides. Report failures accurately.
- Local verification comes first and is the gate. GitHub CI still runs, but as a second signal:
  - When the local checks above pass, move on: merge once approved, or dispatch. Don't wait for CI to finish.
  - A CI result needs action only if it is a real defect: a test assertion, build error or script failure that reproduces locally. Fix that as usual.
  - Runner cancellations, queue or job timeouts, and simulator or infrastructure errors are not defects. Note them on the PR with the local evidence, and don't block on reruns.
- For documentation-only changes, validate links and run `git diff --check`.
- Do not claim physical-device, provider, CloudKit, archive, or release readiness from source inspection or simulator-only evidence.
- Do not commit, push, reset, broadly clean, or delete user work unless explicitly requested.
- Never commit credentials, API keys, private identifiers, unredacted logs, screenshots, or collection exports.

## Keep this file focused

Put current status, dated evidence, detailed design decisions, and historical findings in the appropriate current documents. Archive stale documentation under `docs/legacy/` with its required pointer/banner; do not silently delete it. Reconcile contradictory plans in the documentation audit instead of duplicating competing instructions here.
