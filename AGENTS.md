# Vision-XR engineering rules

## Scope and roles
- Preserve the accepted application structure and behavior. Avoid unrelated UI changes.
- Analyze the exact baseline before editing. Work in isolated branches; never overwrite a verified build.
- Split independent work into research, implementation, and independent review when appropriate. Only one editor owns each overlapping file.
- Record the causal evidence, observable expected behavior, and regressions for each fix.

## Verification gates
- Demonstrate the failure first with a reproducible test or trace whenever possible.
- Run focused tests, then full static analysis, unit tests, Android lint, and the release build when source is available.
- Distinguish pre-existing failures from newly introduced failures; never hide warnings or weaken assertions simply to pass.
- Validate dependency compatibility, lifecycle, threading, frame ownership, memory, battery and heat.
- Test rendering, motion, input, and performance on physical hardware before claiming those issues are fixed.
- Verify APK signing, architecture, package identifier, version, and integrity before handoff.
- Never claim successful actions or tests that were not actually run.

## Source and security
- No signing keystores, tokens, credentials, local configuration, crash recordings, or personal data in Git.
- Do not publish third-party code, derivative builds, models, or assets until applicable rights are established. Keep attribution and license notices.
- No force-pushes, automatic merges, or public releases without the required review and authorization.
