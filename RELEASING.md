# Releasing TabType

A source push alone does not publish a Mac update. Keep the signing identity on the release Mac. Test the versioned build and publish its verified disk image on this fork’s GitHub Releases page.

## Automated releases for Elliot-Becker/TabType

The two workflows separate release testing from signing. **Mac release checks** tests every push to `main` and `release/**` on GitHub-hosted macOS 15 and 26 machines. **TabType release** runs the publisher tests and verifies the current GitHub download on a hosted Mac. Both are read-only on pushes. No runner is installed on the signing Mac. GitHub does not receive a signing key.

### Verify the current update

Open [TabType release](https://github.com/Elliot-Becker/TabType/actions/workflows/tabtype-release.yml), choose **Run workflow** on main, and leave the mode set to **verify**. The draft fields stay empty. This downloads the live image, checks the feed and checksum, mounts it read-only, checks the app signature and resources, and detaches the volume. It never launches or replaces the app.

On the signing Mac, run `python3 Scripts/release_update.py verify` from a checkout. This also checks the installed app against the current release. The portable copy of the same script can run outside a checkout.

### Ship a reviewed update

1. Commit the intended three-part version and an increased build number in `Resources/Info.plist`. Include release notes in `docs/releases/<version>.md` without a checksum. Merge the reviewed changes to `main`. Keep unrelated work on separate branches. Resolve any failed Mac checks first.
2. Use the usual signing account on Apple silicon with the latest stable app at `/Applications/TabType.app`, Xcode with SDK 26 or later, Python 3.9+, and GitHub CLI signed in with release and workflow dispatch access. From a trusted checkout of main run the following command, replacing VERSION with the approved version. A connected Desktop Commander session can run it for you.

   ```sh
   python3 Scripts/release_update.py ship VERSION
   ```

   For a local rehearsal, use `rehearse VERSION` instead. A rehearsal signs and verifies the next version, discards the temporary copy, and makes no changes on GitHub. Both commands use an isolated checkout, verify the current signed app and wait for the exact main commit to pass Mac checks. They refuse a version or build that has already shipped. If the launcher has changed, review it and refresh the local copy from main before running it.

3. Follow the [release run](https://github.com/Elliot-Becker/TabType/actions/workflows/tabtype-release.yml). The Mac uploads one draft disk image and dispatches the publish job with that draft ID and the locally approved SHA-256. Dispatch alone does not mean the update is live. A separate GitHub Mac checks the draft, signatures, signed source revision, notes, current main, latest stable version and check results. It publishes only that draft, then downloads and verifies the public release. The publish job alone has write permission. It only runs on explicit publish dispatches on main.
4. After the run succeeds, use **Check for Updates…** in TabType, then **Download & Install**. Confirm the version in About.

### If a run stops

- Before publication, a failed upload or dispatch may leave a private draft. Inspect the draft and run logs. The publisher never overwrites a draft or an existing tag. If the same draft is approved and the source is unchanged, the **publish** mode of **Run workflow** on main accepts the original draft ID and SHA-256 from the Mac. Use the digest printed by the Mac. Never take it from a replacement upload.
- If the main commit changed, review it and build a new candidate. If a run stopped after the visibility change, inspect [the live release](https://github.com/Elliot-Becker/TabType/releases/latest) and use **verify** first. Keep already published tags and files intact. Fix unexpected production behavior in a newer release.
- The app certificate is pinned to the public leaf used by 2.4.0. Only the exact original 2.4.0 download predates signed source metadata. The current Apple Development identity cannot notarize public releases. Before changing to Developer ID Application, plan a compatible transition for existing installations, notarization and stapling. Keep all signing and notarization credentials in the release Mac keychain.

The offline publisher tests run with `python3 -B -m unittest discover -s Scripts -p test_release_update.py`. They exercise publication with simulated data and do not call GitHub or the keychain.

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

For package-only review use `./Scripts/publish-update.sh <version>`. It refuses ad-hoc signing and any certificate other than the one on `/Applications/TabType.app`, builds with the feed baked in, checks the app inside the finished DMG with the updater's own rule, writes the release notes, and prints the `gh release create --draft` command. It publishes nothing itself. Use the automated command above for stable releases.

Copies installed before this change (or built without `TABTYPE_UPDATE_REPO`) still follow upstream or have updates off. They need one manual install of a feed-carrying build; after that, updates arrive in-app.

The current signing certificate is an Apple Development certificate that expires on 2027-10-23. A renewed certificate is a different leaf, so installed copies will refuse updates signed with it, and macOS may ask for Accessibility and Screen Recording again. Before it expires, plan one more manual install (ideally of a Developer ID–signed, notarized build).

`Scripts/test-update-install.sh` runs the installer end to end against throwaway signed apps and DMGs in a temporary folder: an older copy updates to a newer one, while a different certificate, a replayed older build, a build for another feed, a wrong bundle identifier and a bad checksum or size are refused.

## Upstream release script

`Scripts/release.sh <version>` builds an app and packages a DMG. It rejects ad-hoc app signatures, but does not compare the signing certificate against a prior release and does not sign or notarize the DMG itself. A maintainer must separately verify the expected app certificate, identifier, all architectures, checksum and packaging before publishing.

Never describe the output as a signed or notarized DMG unless those additional steps actually ran and were verified. The updater checks candidate app identity against its installed certificate; changing that certificate breaks update eligibility and may reset macOS permissions.

Do not publish until source/tests and the final extracted artifact pass review. Preserve upstream authorship and licensing. Do not remove quarantine as an installation shortcut; review macOS's displayed security decision and use an authorized local installation route.
