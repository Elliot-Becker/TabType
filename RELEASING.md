# Releasing TabType

A source push alone does not publish a Mac update. Keep the signing identity on the release Mac. Test the versioned build and publish its verified disk image on this fork’s GitHub Releases page.

## Local review builds

Use an existing stable signing identity. Do not generate a replacement identity for each build, because macOS permissions are tied to code identity.

Set `CONFIG=Release`, `SIGN_IDENTITY=<existing-identity-hash>`, `TABTYPE_REQUIRE_STABLE_SIGNING=1`, `TABTYPE_ARCHIVE_ONLY=1`, and `TABTYPE_FORK_BUILD=<build-id>` when running `bash Scripts/build.sh app`.

The helper stages outside synced folders, signs the app with hardened runtime, verifies the signature, and produces `dist/TabType.zip`. Unpack the ZIP into temporary staging and verify the extracted app before replacing the installed copy. Record source revision, archive/binary SHA-256, signing certificate and runtime flags. Permission refresh and a live launch remain separate checks.

Fork-labelled apps disable release checks and installation unless they also carry an update feed (below). An ad-hoc build cannot authorize in-app updates either. Stable local signing is not Developer ID signing or notarization. Apple Developer Program enrollment, payment and public distribution require an owner decision; none is implied by a local build.

## In-app updates from this fork

### Confirm the update notification

The installed app controls how an update appears. Version 2.2.2 predates the status dot. Version 2.3.0 includes the dot but can take most of a day to discover a release. To check immediately in either version, use **Settings → About → Check Now**.

On the new build, use **Check for Updates…** in the status menu. Automatic checks are due hourly and a network failure can retry after ten minutes. Test with a simulated newer release and confirm that the command changes in place to **Update Available · [version]…** and the closed icon gains a dot. Opening the command must leave installation to **Download & Install** in About. Verify the two indicators clear after installing the same version and that turning off automatic checks preserves manual checks.

### Eligibility

Builds made with `TABTYPE_UPDATE_REPO=<owner>/<name>` carry a signed `TabTypeUpdateRepo` key and check that repository's GitHub releases instead of upstream. Only the bundle `app.tabtype.TabType` ever updates itself; test copies with other identifiers never do. An update is installed only when all of these hold:

- the release is not a draft or pre-release, its tag is a plain version (`v2.3.0`), and it is newer than the running copy;
- it has exactly one asset named `TabType-<version>.dmg`, served from that repository on github.com, no larger than 300 MB, and the download matches the asset's declared size;
- the notes contain exactly one `**SHA-256** \`…\`` line and the DMG matches it;
- the app inside has the installed copy's signing certificate and identifier (all architectures), the release's version, the production bundle identifier and the same `TabTypeUpdateRepo`.

The previous app is kept as a hidden backup until the new one verifies in place, and restored if it doesn't.

To publish: `./Scripts/publish-update.sh <version>`. It refuses ad-hoc signing and any certificate other than the one on `/Applications/TabType.app`, builds with the feed baked in, checks the app inside the finished DMG with the updater's own rule, writes the release notes, and prints the `gh release create --draft` command. It publishes nothing itself.

Copies installed before this change (or built without `TABTYPE_UPDATE_REPO`) still follow upstream or have updates off. They need one manual install of a feed-carrying build; after that, updates arrive in-app.

The current signing certificate is an Apple Development certificate that expires on 2027-10-23. A renewed certificate is a different leaf, so installed copies will refuse updates signed with it, and macOS may ask for Accessibility and Screen Recording again. Before it expires, plan one more manual install (ideally of a Developer ID–signed, notarized build).

`Scripts/test-update-install.sh` runs the installer end to end against throwaway signed apps and DMGs in a temporary folder: an older copy updates to a newer one, while a different certificate, a replayed older build, a build for another feed, a wrong bundle identifier and a bad checksum or size are refused.

## Upstream release script

`Scripts/release.sh <version>` builds an app and packages a DMG. It rejects ad-hoc app signatures, but does not compare the signing certificate against a prior release and does not sign or notarize the DMG itself. A maintainer must separately verify the expected app certificate, identifier, all architectures, checksum and packaging before publishing.

Never describe the output as a signed or notarized DMG unless those additional steps actually ran and were verified. The updater checks candidate app identity against its installed certificate; changing that certificate breaks update eligibility and may reset macOS permissions.

Do not publish until source/tests and the final extracted artifact pass review. Preserve upstream authorship and licensing. Do not remove quarantine as an installation shortcut; review macOS's displayed security decision and use an authorized local installation route.
