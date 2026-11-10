# Releasing TabType

This fork is currently prepared as a verified local build. New upstream PRs and public releases are paused for owner review.

## Local review builds

Use an existing stable signing identity. Do not generate a replacement identity for each build, because macOS permissions are tied to code identity.

Set `CONFIG=Release`, `SIGN_IDENTITY=<existing-identity-hash>`, `TABTYPE_REQUIRE_STABLE_SIGNING=1`, `TABTYPE_ARCHIVE_ONLY=1`, and `TABTYPE_FORK_BUILD=<build-id>` when running `bash Scripts/build.sh app`.

The helper stages outside synced folders, signs the app with hardened runtime, verifies the signature, and produces `dist/TabType.zip`. Unpack the ZIP into temporary staging and verify the extracted app before replacing the installed copy. Record source revision, archive/binary SHA-256, signing certificate and runtime flags. Permission refresh and a live launch remain separate checks.

Fork-labelled apps disable release checks and installation. An ad-hoc build cannot authorize in-app updates either. Stable local signing is not Developer ID signing or notarization. Apple Developer Program enrollment, payment and public distribution require an owner decision; none is implied by a local build.

## Upstream release script

`Scripts/release.sh <version>` builds an app and packages a DMG. It rejects ad-hoc app signatures, but does not compare the signing certificate against a prior release and does not sign or notarize the DMG itself. A maintainer must separately verify the expected app certificate, identifier, all architectures, checksum and packaging before publishing.

Never describe the output as a signed or notarized DMG unless those additional steps actually ran and were verified. The updater checks candidate app identity against its installed certificate; changing that certificate breaks update eligibility and may reset macOS permissions.

Do not publish until source/tests and the final extracted artifact pass review. Preserve upstream authorship and licensing. Do not remove quarantine as an installation shortcut; review macOS's displayed security decision and use an authorized local installation route.
