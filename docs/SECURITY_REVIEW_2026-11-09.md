# Security review and remediation — November 9, 2026

The Standard repository audit reviewed frozen source `8eb580dee0fd2e7e6e08f34ced7862b4cd40e720`: 203 tracked text/code/data files, with 14 binary media/font resources explicitly excluded. Independent baseline and focused privacy/model reviewers supported two findings, both rated low because their local/encrypted outcomes and configuration/timing prerequisites constrain exposure. No high or critical finding was identified in the audited source. This is not a security certification.

## Findings and fixes

1. Website learning authorization used a one-second cached host separately from fresh content authorization. Prediction now obtains app/site provenance from the authorized snapshot, context gathering reads that snapshot's element, and the origin is revalidated before retaining writing and handling results. Both field and message retention use that provenance.
2. Password/Passphrase labels were absent from the ordinary-field credential filter. Revealed fields now remain excluded using descriptive metadata, without inspecting field values. Tests include case, diacritic and listed localized labels.

An independent static verification of the changed privacy paths found both fixes addressed and no material regression. Rapid live browser navigation was not reproduced in this verification.

## Additional hardening

Learned-writing keys use Keychain with insert-only/readback migration; invalid, conflicting or unavailable keys pause learning and preserve existing ciphertext. Retention, selective app/site erasure, deletion generations and immediate retention on storage recovery protect updated peers against stale history replays. New diagnostics accept static events and bounded numeric metrics only. Fork-labelled builds disable upstream release checks and installation. Stable build signing can be mandatory without an ad-hoc fallback.

Existing retention choices are preserved. Applying a shorter retention limit or erasing writing remains an explicit owner action. Legacy content-bearing logs remain separate until the owner deletes them. Older apps cannot independently read the migrated Keychain-backed history; do not downgrade as a recovery action.

## Verification

The revealed-credential test reproduced four failed assertions before the filter fix. The final source suite completed 264 tests with eight optional skips and zero failures, including installed-model inference and a uniquely named disposable native Keychain insert/readback/conflict/delete check. Real signed-fixture verification completed three tests with zero failures, covering signer/identifier mismatch, tampering, mixed architectures and unsigned/ad-hoc rejection. These fixtures did not execute their binaries or change certificate trust.

The owner-approved eight-file Claude Pro review through Baton reached its fixed 60-second timeout without substantive assistant or result events. No Claude approval is claimed, and no retry or paid fallback occurred. The independent Codex source audit completed separately.

## Limits and follow-up

External llama.cpp binary parser internals, macOS services, binary fonts/media and broad app compatibility were not independently audited. Extreme-Unicode continuation token counts and AXURL ancestry behavior remain specific follow-up questions, without a demonstrated vulnerability. Model catalog publishing and the local account remain trusted boundaries. Filtering cannot identify every secret, and a compromised Mac is outside this protection model.

Final archive/signature verification, installed source/hash, permission status, native storage migration and owner physical-key acceptance are separate milestones recorded with the local installation. Developer ID notarization is unavailable without paid Apple Developer Program membership; no enrollment or public-release claim is made.

New upstream PRs remain paused. After the verified local installation, development stops for Elliot and Chloe's review.
