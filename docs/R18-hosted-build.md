# Hosted CI migration (R18)

The public repository may be read by anyone. Actions artifacts inherit that access,
so do **not** upload the release APK or restore the 35 withheld inputs in public CI.
The existing R18 signed APK and signer remain on the authorized build host.
The new public job runs the complete Flutter test suite against the exact R17
baseline with the same pinned Flutter SDK. It rejects failed non-golden tests,
new golden differences, missing tests, incomplete runs and insufficient pass
counts; it does not pretend to qualify the full Android APK.

For a complete hosted build, use an owner-only **private** build repository,
reviewed workflow, manual dispatch, read-only checkout token, verified public
source commit, and only a rights-authorized copy of the 35 manifest inputs.
The restore script checks every byte size and hash; no public artifact is emitted.
Use a separate signing step: first verify an ephemeral-key candidate on the hosted
runner, then sign with the existing authorized signer. Do not store the permanent
key in Git or place the user's broad PAT in workflow secrets. Cloud signing
requires separate owner approval of the credential transfer and restricted
private workflow access. Do not disable the current host until the new pipeline
produces an installable upgrade with the correct signature and passes all gates.

References:
- https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts
- https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets
