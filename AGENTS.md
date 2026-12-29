# Agent Notes

## iOS Simulator verification

Routine iOS Simulator verification for this repository uses the project's dedicated Grok Build macOS cloud runner in the `inkwell` environment. Do not use Maxi's MacBook, Simlock, T3 device tools, SSH/leased-Mac paths, or ad-hoc cloud machines for that routine verification.

Linux or server implementation threads must not run local Xcode/Simulator verification or use Mac/Simlock workarounds. With authorized Cloud Agents API access they may send the follow-up to the dedicated runner themselves; otherwise they hand the exact PR/SHA to the coordinating agent or authorized verification orchestrator. Verification results must still be reported separately from implementation.

Every verification request must name the exact PR and HEAD SHA. The runner must reset its persistent workspace to that SHA, use a fresh build for merge-relevant evidence, report build, test, and visual results separately, and store artifacts under a unique prefix such as `artifacts/pr<number>/<sha>/`. UI changes require light and dark simulator inspection with screenshots.

Physical-device behavior, signing, release/distribution, and Apple-account operations remain separate hardware/Mac tasks and must not be claimed from simulator evidence.
