#!/usr/bin/env python3
"""Rehearse, stage and publish TabType. See RELEASING.md for the trust boundary."""

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass

REPO = "Elliot-Becker/TabType"
WEB = f"https://github.com/{REPO}"
IDENTIFIER = "app.tabtype.TabType"
INSTALLED = Path("/Applications/TabType.app")
# Public certificate embedded in the apps shipped in 2.3.1 and 2.4.0.
# Existing installations require this exact certificate, even on renewal.
LEAF_SHA256 = "f68110b30b664accda31bd4baee7592649d181736404954a33962024159faf4a"
# 2.4.0 predates the signed source revision. Only this exact release is exempt.
LEGACY = ("2.4.0", "fe9810fc8e66cdf22365b8dd38fd6c2302a28d6e",
          "e34abfe90460905f22c39511c58df2cb0dc6f7c9a1fbea5a7e586ce55b36edb9")
WORKFLOW = "tabtype-release.yml"
MAX_SIZE = 300 * 1024 * 1024
CHECKSUM = re.compile(r"SHA-256\**\s*\x60([a-fA-F0-9]{64})\x60")


class Stop(Exception):
    pass


def require(condition, message):
    if not condition:
        raise Stop(message)


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def output(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def api(path, *args):
    return json.loads(output("gh", "api", f"repos/{REPO}/{path}", *args))


def version_parts(value):
    require(isinstance(value, str) and re.fullmatch(r"(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}", value),
            "Use a version such as 2.4.1 without a v prefix or leading zeros.")
    return tuple(map(int, value.split(".")))


def sha256(path):
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


@dataclass(frozen=True)
class Build:
    version: str
    number: int
    commit: str

    @property
    def tag(self):
        return "v" + self.version

    @property
    def filename(self):
        return f"TabType-{self.version}.dmg"


def build_at(commit, *, remote=False):
    require(re.fullmatch("[0-9a-f]{40}", commit), "A full Git commit is required.")
    if remote:
        # The Mac launcher can run outside a checkout.
        raw = base64.b64decode(api(f"contents/Resources/Info.plist?ref={commit}")["content"])
    else:
        raw = subprocess.check_output(["git", "show", f"{commit}:Resources/Info.plist"])
    info = plistlib.loads(raw)
    require(info["CFBundleIdentifier"] == IDENTIFIER, "Unexpected bundle identifier.")
    version = info["CFBundleShortVersionString"]
    version_parts(version)
    number = info["CFBundleVersion"]
    require(re.fullmatch("[1-9][0-9]{0,9}", number), "Invalid build number.")
    return Build(version, int(number), commit)


def current_release():
    release = api("releases/latest")
    tag = release["tag_name"]
    require(tag.startswith("v"), "Unexpected stable tag.")
    version_parts(tag[1:])
    build = build_at(api(f"commits/{tag}")["sha"], remote=True)
    require(build.tag == tag and release["target_commitish"] == build.commit,
            "The stable tag, source version and release commit disagree.")
    return build, release


def candidate(version, stable, revision):
    version_parts(version)
    build = build_at(revision)
    require(build.version == version, "The version must already be committed on main.")
    require(version_parts(version) > version_parts(stable.version) and build.number > stable.number,
            "Both the version and build number must increase over the latest release.")
    run("git", "merge-base", "--is-ancestor", stable.commit, revision)
    notes = Path(f"docs/releases/{version}.md")
    require(notes.is_file() and notes.read_text().strip() and not CHECKSUM.search(notes.read_text()),
            f"Commit nonempty {notes} without a checksum. Packaging adds it.")
    return build


def check_asset(release, build, draft, expected=None):
    require(release["tag_name"] == build.tag and release["target_commitish"] == build.commit
            and release["draft"] is draft and release["prerelease"] is False,
            "Unexpected tag, revision or release state.")
    require(len(release["assets"]) == 1, "Exactly one release asset is required.")
    item = release["assets"][0]
    require(item["name"] == build.filename and item["state"] == "uploaded"
            and 0 < item["size"] <= MAX_SIZE, "Invalid disk image name, state or size.")
    if not draft:
        require(item["browser_download_url"] == f"{WEB}/releases/download/{build.tag}/{build.filename}",
                "The public URL does not match the in-app feed.")
    body = release["body"].replace("\r\n", "\n")
    checksums = CHECKSUM.findall(body)
    require(len(checksums) == 1 and item["digest"] == f"sha256:{checksums[0]}",
            "The release notes and GitHub asset must have one matching SHA-256.")
    if expected is not None:
        require(checksums[0] == expected, "The signing Mac approved a different disk image.")
    if draft:
        notes = Path(f"docs/releases/{build.version}.md").read_text()
        require(body.strip() == release_notes(notes, checksums[0]).strip(),
                "The draft notes differ from the reviewed notes.")
    return item, checksums[0]


def release_notes(notes, digest):
    return (notes.rstrip() + "\n\n**SHA-256** \x60" + digest + "\x60\n\n"
            "Already using TabType from this project? Choose **Check for Updates…** in the\n"
            "TabType menu, then **Download & Install**.\n")


def check_info(info, build, legacy=False):
    required = {
        "CFBundleIdentifier": IDENTIFIER,
        "CFBundleShortVersionString": build.version,
        "CFBundleVersion": str(build.number),
        "TabTypeUpdateRepo": REPO,
    }
    if not legacy:
        required["TabTypeSourceRevision"] = build.commit
    require(all(info.get(k) == value for k, value in required.items()) and "TabTypeForkBuild" not in info,
            "The signed app has the wrong identity, version, build, feed or source revision.")


def verify_app(app, build, legacy=False):
    require(not app.is_symlink() and app.is_dir(), "Missing or linked TabType.app.")
    with tempfile.TemporaryDirectory() as tmp:
        run("codesign", "--display", f"--extract-certificates={tmp}/cert", app, stderr=subprocess.DEVNULL)
        cert = Path(tmp) / "cert0"
        require(cert.is_file() and sha256(cert) == LEAF_SHA256, "Wrong update signing certificate.")
        # Match the installed updater's SecRequirement on every architecture.
        leaf = hashlib.sha1(cert.read_bytes()).hexdigest()
        rule = f'identifier "{IDENTIFIER}" and certificate leaf = H"{leaf}"'
        run("codesign", "--verify", "--deep", "--strict", "--all-architectures", f"-R={rule}", app)
    contents = app / "Contents"
    check_info(plistlib.loads((contents / "Info.plist").read_bytes()), build, legacy)
    for name in ("MacOS/TabType", "Frameworks/llama.framework/llama",
                 "Resources/TabType_TabType.bundle/Contents/Info.plist",
                 "Resources/TabType_TabTypeKit.bundle/Contents/Info.plist"):
        require((contents / name).is_file(), f"Missing {name}.")


def verify_download(release, build, draft=False, expected=None):
    item, digest = check_asset(release, build, draft, expected)
    with tempfile.TemporaryDirectory() as tmp:
        image = Path(tmp) / build.filename
        with image.open("wb") as stream:
            run("gh", "api", "-H", "Accept: application/octet-stream",
                f"repos/{REPO}/releases/assets/{int(item['id'])}", stdout=stream)
        require(image.stat().st_size == item["size"] and sha256(image) == digest,
                "The downloaded disk image differs from the release.")
        run("hdiutil", "verify", "-quiet", image)
        mount = Path(tmp) / "mount"
        run("hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen",
            "-mountpoint", mount, image)
        try:
            legacy = not draft and (build.version, build.commit, digest) == LEGACY
            verify_app(mount / "TabType.app", build, legacy)
        finally:
            run("hdiutil", "detach", "-quiet", mount)
    print(f"Verified {build.tag} build {build.number} at {build.commit} • SHA-256 {digest}", flush=True)
    return digest


def check_main(build, wait=False):
    require(api("commits/main")["sha"] == build.commit, "main changed. Review the new commit first.")
    require(not output("git", "ls-remote", "--refs", WEB + ".git", "refs/tags/" + build.tag),
            "The tag already exists. Check Releases before retrying.")
    path = f"actions/workflows/tabtype-mac.yml/runs?branch=main&head_sha={build.commit}&per_page=1"
    deadline = time.monotonic() + (40 * 60 if wait else 0)
    while True:
        runs = api(path)["workflow_runs"]
        if runs:
            latest = runs[0]
            require(latest["head_sha"] == build.commit and latest["head_branch"] == "main"
                    and latest["event"] in ("push", "workflow_dispatch")
                    and latest["head_repository"]["full_name"] == REPO, "Unexpected CI source.")
            if latest["status"] == "completed":
                require(latest["conclusion"] == "success", f"Mac checks did not pass. {latest['html_url']}")
                return
        require(runs and time.monotonic() < deadline, "This main commit needs passing Mac release checks.")
        print(f"Waiting for {latest['html_url']}", flush=True)
        time.sleep(20)


def verify_baseline(stable, build):
    require(current_release()[0] == stable, "The current release changed. Review the new baseline.")
    check_main(build)


def approved_draft(draft_id, build, digest):
    release = api(f"releases/{draft_id}")
    require(str(release["id"]) == draft_id, "Unexpected draft ID.")
    check_asset(release, build, True, digest)
    return release


def promote(draft_id, digest, revision):
    """Only the explicit publish job can reach the single visibility change."""
    require(os.getenv("GITHUB_REPOSITORY") == REPO
            and os.getenv("GITHUB_EVENT_NAME") == "workflow_dispatch"
            and os.getenv("GITHUB_REF") == "refs/heads/main"
            and os.getenv("GITHUB_WORKFLOW_REF") == f"{REPO}/.github/workflows/{WORKFLOW}@refs/heads/main"
            and os.getenv("GITHUB_SHA") == revision and os.getenv("RELEASE_MODE") == "publish",
            "Publication is restricted to a manual dispatch on main.")
    require(re.fullmatch(r"[1-9][0-9]*", draft_id) and re.fullmatch(r"[a-f0-9]{64}", digest),
            "The approved draft ID and SHA-256 are required.")
    stable, _ = current_release()
    build = candidate(build_at(revision).version, stable, revision)
    check_main(build)
    draft = approved_draft(draft_id, build, digest)
    verify_download(draft, build, draft=True, expected=digest)
    verify_baseline(stable, build)
    again = approved_draft(draft_id, build, digest)
    require(again["assets"][0]["id"] == draft["assets"][0]["id"], "The draft asset was replaced.")
    print(f"Publishing verified draft {draft_id} for {build.tag}", flush=True)
    api(f"releases/{draft_id}", "--method", "PATCH", "-F", "draft=false", "-f", "make_latest=true")
    # A public release may take a few seconds to appear in the latest endpoint.
    for _ in range(12):
        if api("releases/latest")["id"] == draft["id"]:
            live, published = current_release()
            require(live == build and published["id"] == draft["id"], "Unexpected public tag or commit.")
            verify_download(published, build, expected=digest)
            print(f"Published and checked {WEB}/releases/tag/{build.tag}")
            return
        time.sleep(5)
    raise Stop("Publication requested. Check the live feed and tag before taking further action.")


def package(build, stable):
    require(sys.platform == "darwin", "Use the signing Mac to build an update.")
    sdk = output("xcrun", "--sdk", "macosx", "--show-sdk-version")
    require(int(sdk.split(".")[0]) >= 26, "Select Xcode with the macOS 26 SDK or newer.")
    verify_app(INSTALLED, stable, (stable.version, stable.commit) == LEGACY[:2])
    env = dict(os.environ, TABTYPE_UPDATE_REPO=REPO, TABTYPE_REFERENCE_APP=str(INSTALLED),
               TABTYPE_AUTOMATED_RELEASE="1")
    env.pop("TABTYPE_FORK_BUILD", None)
    run("./Scripts/publish-update.sh", build.version, env=env)
    run("git", "diff", "--quiet", "HEAD", "--")
    image = Path("dist") / build.filename
    digest = sha256(image)
    notes = Path(f"dist/release-notes-{build.version}.md")
    reviewed = Path(f"docs/releases/{build.version}.md").read_text()
    require(notes.read_text().strip() == release_notes(reviewed, digest).strip(),
            "Packaged release notes differ from the reviewed text or checksum.")
    return image, notes, digest


def stage(build, stable, image, notes, digest):
    verify_baseline(stable, build)
    # Do not reuse, overwrite, or delete a previous draft, even on retries.
    tags = output("gh", "api", f"repos/{REPO}/releases?per_page=100", "--paginate", "--jq", ".[].tag_name")
    require(build.tag not in tags.splitlines(),
            "A draft or release already exists. Inspect it before retrying.")
    run("gh", "release", "create", build.tag, image, "--repo", REPO, "--target", build.commit,
        "--title", f"TabType {build.version}", "--notes-file", notes, "--draft")
    matches = [item for item in api("releases?per_page=100") if item["tag_name"] == build.tag]
    require(len(matches) == 1, "Could not identify the new draft. Inspect GitHub Releases.")
    draft_id = str(matches[0]["id"])
    draft = approved_draft(draft_id, build, digest)
    require(draft["assets"][0]["size"] == image.stat().st_size, "Wrong uploaded size.")
    print(f"Approved draft {draft_id} • SHA-256 {digest}", flush=True)
    print(f"Follow the run at {WEB}/actions/workflows/{WORKFLOW}", flush=True)
    run("gh", "workflow", "run", WORKFLOW, "--ref", "main", "--repo", REPO, "-f", "mode=publish",
        "-f", f"draft_id={draft_id}", "-f", f"sha256={digest}")
    print("Dispatched. GitHub will verify the draft on a separate Mac before publishing.")


def on_signing_mac(version, publish):
    """Work in a fresh clone, independent of local branches, edits and staging."""
    version_parts(version)
    require(sys.platform == "darwin", "Use the signing Mac to build an update.")
    run("gh", "auth", "status", "--hostname", "github.com", stdout=subprocess.DEVNULL)
    original = Path.cwd()
    launcher = Path(__file__).resolve()
    with tempfile.TemporaryDirectory(prefix="tabtype-release-") as tmp:
        run("git", "clone", "--quiet", "--single-branch", "--branch", "main", WEB + ".git", tmp)
        try:
            os.chdir(tmp)
            require(launcher.read_bytes() == Path("Scripts/release_update.py").read_bytes(),
                    "Use the release script from the current main branch.")
            stable, release = current_release()
            build = candidate(version, stable, output("git", "rev-parse", "HEAD"))
            print(f"Checking {build.tag} build {build.number} at {build.commit}", flush=True)
            check_main(build, wait=True)
            verify_download(release, stable)
            image, notes, digest = package(build, stable)
            if publish:
                stage(build, stable, image, notes, digest)
            else:
                print("Signed rehearsal passed. No draft, tag or public release was created.")
        finally:
            os.chdir(original)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="operation", required=True)
    actions.add_parser("verify", help="download and check the latest public update without writing")
    actions.add_parser("rehearse", help="sign the next version without uploading").add_argument("version")
    actions.add_parser("ship", help="sign, upload and request publication").add_argument("version")
    actions.add_parser("promote", help="internal GitHub Actions entry point")
    args = parser.parse_args()
    os.environ["GH_HOST"] = "github.com"
    if args.operation == "verify":
        stable, release = current_release()
        verify_download(release, stable)
        if not os.getenv("GITHUB_ACTIONS") and INSTALLED.exists():
            verify_app(INSTALLED, stable, (stable.version, stable.commit) == LEGACY[:2])
            print("The installed app matches the stable version, signer and feed.")
    elif args.operation == "promote":
        promote(os.getenv("DRAFT_ID", ""), os.getenv("APPROVED_SHA256", ""), output("git", "rev-parse", "HEAD"))
    else:
        on_signing_mac(args.version, args.operation == "ship")


if __name__ == "__main__":
    try:
        main()
    except (Stop, OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"Stopped. {error}")
