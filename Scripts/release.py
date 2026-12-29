"""Build, notarize and publish Impono from a clean main branch on macOS."""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".build"
CONFIG = ROOT / "Local.xcconfig"
PROFILE = os.getenv("IMPONO_NOTARY_PROFILE", "impono")
REPO = "gdandersson/impono"
PROJECTS = ["Impono.xcodeproj", "iOS/ImponoMobile.xcodeproj"]
WINDOWS = "Windows/Client/Impono.csproj"
FILES = [p + "/project.pbxproj" for p in PROJECTS] + [WINDOWS, "CHANGELOG.txt"]
PYTHON = CACHE / "server-test/bin/python"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def run(*args, cwd=None, capture=False):
    result = subprocess.run(args, cwd=cwd or ROOT, text=True, check=True,
                            stdout=subprocess.PIPE if capture else None)
    if capture:
        return result.stdout.strip()


def git(*args):
    return run("git", *args, capture=True)


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def numeric(version):
    require(re.fullmatch(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?", version),
            "Use a numeric version such as 1.02 or 1.02.1.")
    parts = [int(n) for n in version.split(".")]
    require(max(parts) < 65535, "Version exceeds the Windows file version limit.")
    return tuple((parts + [0])[:3])


def versions(source, version, date):
    """Update only a private source snapshot. Reject inconsistent project metadata."""
    project = (source / FILES[0]).read_text()
    old = re.search(r'MARKETING_VERSION = "([\d.]+)";', project)
    build = re.search(r"CURRENT_PROJECT_VERSION = (\d+);", project)
    require(old and build, "Missing macOS project version or build number.")
    old, build = old[1], int(build[1]) + 1
    require(numeric(version) > numeric(old) and build < 65535,
            f"Choose a newer version than {old} within Windows version limits.")
    for name in FILES[:2]:
        path = source / name
        text = path.read_text()
        for key, before, after in [("MARKETING_VERSION", f'"{old}"', f'"{version}"'),
                                   ("CURRENT_PROJECT_VERSION", build - 1, build)]:
            pattern = rf"\b{key} = ([^;]+);"
            require(re.findall(pattern, text) == [str(before)] * 2, f"Check {key} in {name}")
            text = re.sub(pattern, f"{key} = {after};", text)
        path.write_text(text)
    path = source / WINDOWS
    text = path.read_text()
    previous, current = [".".join(map(str, numeric(v))) for v in (old, version)]
    for key, before, after in [("InformationalVersion", old, version),
                               ("Version", previous, current),
                               ("FileVersion", f"{previous}.{build-1}", f"{current}.{build}")]:
        element = f"<{key}>{before}</{key}>"
        require(text.count(element) == 1, f"Check {key} in {WINDOWS}")
        text = text.replace(element, f"<{key}>{after}</{key}>")
    path.write_text(text)

    path = source / "CHANGELOG.txt"
    text = path.read_text()
    changes = ""
    if text.startswith("Unreleased\n"):
        changes, _, text = text.partition("\n\n")
        changes = changes.removeprefix("Unreleased")
    title = f"v{version} (build {build}) — {date}"
    changes = changes.strip() or "- Updated the macOS, Windows and iOS Simulator packages."
    path.write_text(f"Unreleased\n\n{title}\n{changes}\n\n{text.lstrip()}")
    return build, changes


def configure():
    require(CONFIG.is_file(), "Set DEVELOPMENT_TEAM in Local.xcconfig first.")
    os.environ["GH_HOST"] = "github.com"
    os.environ.update(DOTNET_CLI_HOME=str(CACHE), NUGET_PACKAGES=str(CACHE / "packages"),
                      DOTNET_CLI_TELEMETRY_OPTOUT="1")
    if (CACHE / "dotnet/dotnet").exists():
        os.environ["DOTNET_ROOT"] = str(CACHE / "dotnet")
        os.environ["PATH"] = str(CACHE / "dotnet") + os.pathsep + os.environ["PATH"]
    for tool in ("git", "gh", "swift", "xcodebuild", "dotnet", "xcrun"):
        require(shutil.which(tool), f"Missing {tool}. See README for setup.")
    require("Developer ID Application:" in run("security", "find-identity", "-v",
            "-p", "codesigning", capture=True), "Install a Developer ID Application certificate.")
    run("xcrun", "notarytool", "history", "-p", PROFILE, "-f", "json", capture=True)
    permission = run("gh", "repo", "view", REPO, "--json", "viewerPermission",
                     "--jq", ".viewerPermission", capture=True)
    require(permission in {"WRITE", "MAINTAIN", "ADMIN"}, f"GitHub write access required for {REPO}.")


def simulator():
    devices = json.loads(run("xcrun", "simctl", "list", "devices", "available", "-j",
                             capture=True))["devices"]
    phones = []
    for runtime, entries in devices.items():
        match = re.search(r"\.iOS-(\d+)", runtime)
        if match and int(match[1]) >= 17:
            phones.extend((d["state"] == "Booted", int(match[1]), d["udid"])
                          for d in entries if d["name"].startswith("iPhone"))
    require(phones, "Install an iPhone Simulator with iOS 17 or newer in Xcode.")
    return "id=" + max(phones)[2]


def verify_version(app, bundle, version, build):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require((info["CFBundleIdentifier"], info["CFBundleShortVersionString"],
             info["CFBundleVersion"]) == (bundle, version, str(build)), f"Unexpected metadata in {app}")


def verify_mac(app, version, build, notarized):
    verify_version(app / "Contents", "app.impono.mac", version, build)
    arch = run("lipo", "-archs", app / "Contents/MacOS/Impono", capture=True)
    require(set(arch.split()) == {"arm64", "x86_64"}, "Expected a universal Mac binary.")
    run("codesign", "--verify", "--all-architectures", "--deep", "--strict", app)
    details = subprocess.check_output(["codesign", "-dv", "--verbose=4", app],
                                      stderr=subprocess.STDOUT, text=True)
    for marker in ("Authority=Developer ID Application:", "runtime", "Timestamp="):
        require(marker in details, f"Missing Mac signature property {marker}")
    if notarized:
        run("xcrun", "stapler", "validate", app)
        run("spctl", "--assess", "--type", "execute", "--verbose=4", app)


def windows_licenses(source, runtime, out):
    out.mkdir()
    assets = json.loads((source / "Windows/Client/obj/project.assets.json").read_text())
    packages = Path(os.environ["NUGET_PACKAGES"])
    paths = {key.split("/")[0].lower(): packages / entry["path"]
             for key, entry in assets["libraries"].items() if entry["type"] == "package"}
    config = json.loads((runtime / "Impono.runtimeconfig.json").read_text())
    for item in config["runtimeOptions"]["includedFrameworks"]:
        name = item["name"].lower()
        paths[name] = packages / (name + ".runtime.win-x64") / item["version"]
    for package, filename, dest in [
        ("fluentftp", "LICENSE.TXT", "FLUENTFTP-LICENSE.txt"),
        ("bouncycastle.cryptography", "LICENSE.md", "BOUNCYCASTLE-LICENSE.md"),
        ("microsoft.netcore.app", "LICENSE.TXT", "DOTNET-LICENSE.txt"),
        ("microsoft.netcore.app", "THIRD-PARTY-NOTICES.TXT", "DOTNET-NOTICES.txt"),
        ("microsoft.windowsdesktop.app", "LICENSE", "WINDOWSDESKTOP-LICENSE.txt"),
    ]:
        shutil.copyfile(paths[package] / filename, out / dest)
    for name in ("dependencyinjection", "logging"):
        package = f"microsoft.extensions.{name}.abstractions"
        shutil.copyfile(paths[package] / "LICENSE.TXT", out / f"{package}-LICENSE.txt")
        shutil.copyfile(paths[package] / "THIRD-PARTY-NOTICES.TXT", out / f"{package}-NOTICES.txt")
    for name in ("SSHNET", "PLIST-CIL"):
        shutil.copy(source / "Scripts/licenses" / f"{name}-LICENSE.txt", out)


def filenames(version):
    return [f"Impono-{version}-macOS-universal.zip", f"Impono-{version}-Windows-x64.exe",
            f"Impono-{version}-iOS-Simulator-arm64-preview.zip"]


def verify_windows(folder, version, build):
    exe = folder / "Impono.exe"
    require(list(folder.iterdir()) == [exe] and exe.is_file(), "Expected only Impono.exe.")
    data = exe.read_bytes()
    require(len(data) >= 64 and data[:2] == b"MZ", "Missing Windows executable header.")
    pe = struct.unpack_from("<I", data, 60)[0]
    require(data[pe:pe+6] == b"PE\x00\x00\x64\x86", "Expected an x64 Windows executable.")
    file_version = ".".join(map(str, (*numeric(version), build)))
    require((file_version + "\0").encode("utf-16le") in data, "Windows file version mismatch.")
    require((version + "\0").encode("utf-16le") in data, "Windows product version mismatch.")
    for entry in (b"Impono.dll", b"Sync.dll", b"System.Private.CoreLib.dll",
                  b"PresentationFramework.dll", b"wpfgfx_cor3.dll"):
        require(entry in data, f"Missing Windows bundle entry {entry!r}.")
    return exe


def build_windows(source, work, target, version, build):
    print("Building the standalone Windows x64 executable…")
    args = ["Windows/Client", "-c", "Release", "-r", "win-x64", "--self-contained", "true",
            "-p:DebugType=None", "-p:DebugSymbols=false"]
    # Resolve the exact runtime versions before embedding their notices in the app.
    runtime = work / "runtime"
    run("dotnet", "build", *args, "-o", runtime, cwd=source)
    licenses = work / "licenses"
    windows_licenses(source, runtime, licenses)
    out = work / "Windows"
    run("dotnet", "publish", *args, "-p:PublishProfile=Standalone",
        f"-p:ImponoLicenses={licenses}", "-o", out, cwd=source)
    shutil.copyfile(verify_windows(out, version, build), target)


def build_all(source, work, output, version, build):
    mac_zip, win_exe, ios_zip = [output / n for n in filenames(version)]
    phone = simulator()
    if not PYTHON.exists():
        run(sys.executable, "-m", "venv", CACHE / "server-test")
    if subprocess.run([PYTHON, "-c", "import asyncssh, pyftpdlib"]).returncode:
        run(PYTHON, "-m", "pip", "install", "asyncssh==2.25.0", "pyftpdlib==2.2.0")

    print("Running Swift, Windows interoperability and local FTP/SFTP tests…")
    run("swift", "test", cwd=source)
    run("swift", "test", "-c", "release", cwd=source)
    run("bash", "Scripts/check-sync.sh", cwd=source)
    run(PYTHON, "Scripts/check-servers.py", cwd=source)

    print("Testing and building the iOS Simulator preview…")
    ios = ["xcodebuild", "-quiet", "-project", PROJECTS[1], "-scheme", "Impono",
           "-derivedDataPath", work / "ios", "-destination", phone]
    run(*ios, "-configuration", "Debug", "-parallel-testing-enabled", "NO", "test", cwd=source)
    run(*ios, "-configuration", "Release", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=YES", "build", cwd=source)
    stage = work / "Simulator"
    stage.mkdir()
    run("ditto", work / "ios/Build/Products/Release-iphonesimulator/Impono.app", stage / "Impono.app")
    verify_version(stage / "Impono.app", "app.impono.ios", version, build)
    shutil.copy(source / "LICENSE", stage / "LICENSE.txt")
    run("ditto", "-c", "-k", "--norsrc", stage, ios_zip)

    build_windows(source, work, win_exe, version, build)

    print("Building and signing the universal macOS app…")
    run("xcodebuild", "-quiet", "-project", PROJECTS[0], "-scheme", "Impono", "-xcconfig",
        CONFIG, "-configuration", "Release", "-derivedDataPath", work / "mac",
        "-destination", "generic/platform=macOS", "ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO",
        "CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=Developer ID Application",
        "OTHER_CODE_SIGN_FLAGS=--timestamp", "DEAD_CODE_STRIPPING=YES",
        "STRIP_INSTALLED_PRODUCT=YES", "DEPLOYMENT_POSTPROCESSING=YES", "build", cwd=source)
    folder = work / "Impono"
    folder.mkdir()
    run("ditto", work / "mac/Build/Products/Release/Impono.app", folder / "Impono.app")
    shutil.copy(source / "LICENSE", folder / "LICENSE.txt")
    run("ditto", "-c", "-k", "--norsrc", "--keepParent", folder, mac_zip)
    run("ditto", "-x", "-k", mac_zip, work / "verify")
    verify_mac(work / "verify/Impono/Impono.app", version, build, False)
    for archive in (mac_zip, ios_zip):
        with zipfile.ZipFile(archive) as z:
            require(z.testzip() is None, f"Damaged ZIP {archive.name}")


def notes(version, build, changes):
    mac, win, ios = filenames(version)
    return f"""# Impono v{version} · Build {build}

## What’s new

{changes}

## Downloads

- `{mac}` — macOS 14 or later, Apple silicon and Intel. Signed with Developer ID and notarized by Apple. Extract and move Impono to Applications.
- `{win}` — standalone app for Windows 11 22H2 or later on x64. Save and run the EXE directly. It includes .NET and is unsigned.
- `{ios}` — Xcode’s iOS Simulator on Apple silicon only.
- `SHA256SUMS.txt` — SHA-256 checksums for all three downloads.

See the [setup guide](https://github.com/{REPO}/blob/v{version}/README.md) for installation, permissions and sync.
"""


def checksums(folder, version):
    paths = sorted(folder / n for n in filenames(version))
    manifest = folder / "SHA256SUMS.txt"
    manifest.write_text("".join(f"{sha(p)}  {p.name}\n" for p in paths))
    return {p.name: sha(p) for p in paths + [manifest]}


def save(folder, state):
    temp = folder / "state.tmp"
    temp.write_text(json.dumps(state, indent=2) + "\n")
    temp.replace(folder / "state.json")


def verify_files(folder, hashes):
    for name, digest in hashes.items():
        require(sha(folder / name) == digest, f"Unexpected changes to {folder / name}")


def prepare(version, folder, dry_run):
    head = git("rev-parse", "HEAD")
    with tempfile.TemporaryDirectory(dir=CACHE) as temp:
        work = Path(temp)
        source = work / "source"
        source.mkdir()
        run("git", "archive", "-o", work / "source.tar", head)
        run("tar", "-xf", work / "source.tar", "-C", source)
        build, changes = versions(source, version, datetime.date.today().isoformat())
        print(f"Preparing Impono v{version} (build {build}) from {head[:10]}")
        notes_file = f"RELEASE-{version}.md"
        require(not (source / notes_file).exists(), f"{notes_file} already exists.")
        (source / notes_file).write_text(notes(version, build, changes))
        staged = work / "prepared"
        staged.mkdir()
        metadata = {}
        for name in FILES + [notes_file]:
            path = staged / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, path)
            metadata[name] = sha(path)
        build_all(source, work, staged, version, build)
        verify_files(source, metadata)
        if dry_run:
            checksums(staged, version)
            print("Dry run passed. No notarization submission, Git changes or publication.")
            return
        state = dict(version=version, build=build, head=head, metadata=metadata,
                     inputs={n: sha(staged / n) for n in filenames(version)})
        save(staged, state)
        folder.parent.mkdir(parents=True, exist_ok=True)
        staged.rename(folder)
        return state


def notarize(folder, state):
    mac = folder / filenames(state["version"])[0]
    auth = ["-p", PROFILE, "-f", "json"]
    if "submission" not in state:
        print("Submitting the signed macOS ZIP to Apple…")
        result = run("xcrun", "notarytool", "submit", mac, *auth, "--no-progress", capture=True)
        state["submission"] = json.loads(result)["id"]
        save(folder, state)
    submission = state["submission"]
    print(f"Waiting for Apple submission {submission}…")
    try:
        result = run("xcrun", "notarytool", "wait", submission, *auth, capture=True)
    except subprocess.CalledProcessError:
        result = run("xcrun", "notarytool", "info", submission, *auth, capture=True)
    status = json.loads(result)["status"]
    if status in ("Invalid", "Rejected"):
        log = folder / "notarization.json"
        run("xcrun", "notarytool", "log", submission, "-p", PROFILE, log)
        raise RuntimeError(f"Apple returned {status}. Review {log}.")
    require(status == "Accepted", f"Apple returned {status}. Retry this command to resume.")


def staple(archive, target, version, build, work):
    run("ditto", "-x", "-k", archive, work / "unpacked")
    folder = work / "unpacked/Impono"
    run("xcrun", "stapler", "staple", folder / "Impono.app")
    run("ditto", "-c", "-k", "--norsrc", "--keepParent", folder, target)
    run("ditto", "-x", "-k", target, work / "final")
    verify_mac(work / "final/Impono/Impono.app", version, build, True)


def distribute(folder, state, dist):
    version = state["version"]
    if "assets" not in state:
        verify_files(folder, state["inputs"])
        notarize(folder, state)
        with tempfile.TemporaryDirectory(dir=CACHE) as temp:
            work = Path(temp)
            out = work / "deliverables"
            out.mkdir()
            mac, win, ios = filenames(version)
            staple(folder / mac, out / mac, version, state["build"], work)
            for name in (win, ios):
                shutil.copyfile(folder / name, out / name)
            state["assets"] = checksums(out, version)
            out.rename(folder / "verified")
            save(folder, state)
    if (folder / "verified").exists():
        dist.parent.mkdir(parents=True, exist_ok=True)
        require(not dist.exists(), f"{dist} already exists.")
        (folder / "verified").rename(dist)
    verify_files(dist, state["assets"])



def check_checkout():
    require(git("branch", "--show-current") == "main", "Switch to main first.")
    require(not git("status", "--porcelain"), "Commit or set aside local changes first.")
    for mode in ([], ["--push"]):
        url = git("remote", "get-url", *mode, "--all", "origin").removesuffix(".git")
        require(url in (f"https://github.com/{REPO}", f"git@github.com:{REPO}"),
                f"Expected origin to point only to github.com/{REPO}.")


def remote_refs(tag):
    rows = git("ls-remote", "origin", "refs/heads/main", f"refs/tags/{tag}")
    return {ref: sha for sha, ref in (row.split() for row in rows.splitlines())}


def release_exists(tag):
    tags = run("gh", "api", "--paginate", f"repos/{REPO}/releases?per_page=100",
               "--jq", ".[].tag_name", capture=True)
    return tag in tags.splitlines()


def check_new(tag):
    require(not git("tag", "--list", tag), f"Local tag {tag} already exists.")
    refs = remote_refs(tag)
    require(f"refs/tags/{tag}" not in refs and not release_exists(tag),
            f"GitHub already has {tag}.")
    try:
        run("git", "merge-base", "--is-ancestor", refs["refs/heads/main"], "HEAD")
    except subprocess.CalledProcessError:
        raise RuntimeError("Update main from origin before releasing.") from None
    run("git", "var", "GIT_AUTHOR_IDENT", capture=True)
    run("git", "var", "GIT_COMMITTER_IDENT", capture=True)


def push(folder, state):
    tag = "v" + state["version"]
    ref = f"refs/tags/{tag}"
    check_checkout()
    verify_files(folder, state["metadata"])
    require(git("rev-parse", "HEAD") == state.get("commit", state["head"]),
            "HEAD changed since preparation. Check the pending release.")
    if "commit" not in state:
        check_new(tag)
        for name in state["metadata"]:
            shutil.copyfile(folder / name, ROOT / name)
        files = list(state["metadata"])
        run("git", "add", "--", *files)
        run("git", "commit", "-m", f"Release Impono {tag} (build {state['build']})", "--", *files)
        state["commit"] = git("rev-parse", "HEAD")
        save(folder, state)

    verify_files(ROOT, state["metadata"])
    check_checkout()
    if not git("tag", "--list", tag):
        run("git", "tag", "-a", tag, state["commit"], "-m", f"Impono {tag}")
    require(git("rev-parse", ref + "^{commit}") == state["commit"], "Local tag changed.")
    refs = remote_refs(tag)
    if ref not in refs:
        run("git", "push", "--atomic", "origin", "refs/heads/main:refs/heads/main", f"{ref}:{ref}")
        refs = remote_refs(tag)
    require(refs.get(ref) == git("rev-parse", ref) and refs["refs/heads/main"] == state["commit"],
            "Unexpected GitHub branch or tag. Refusing to publish.")


def view(tag):
    fields = "id,tagName,isDraft,isPrerelease,name,body,assets,url"
    return json.loads(run("gh", "release", "view", tag, "--repo", REPO,
                          "--json", fields, capture=True))


def check_assets(release, dist, assets):
    missing = set(assets)
    for asset in release["assets"]:
        name = asset["name"]
        require(name in missing and asset["state"] == "uploaded"
                and asset["size"] == (dist / name).stat().st_size
                and asset.get("digest") == "sha256:" + assets[name],
                f"Unexpected or damaged GitHub asset {name}. Refusing to replace it.")
        missing.remove(name)
    return sorted(missing)


def publish(folder, state, dist):
    version = state["version"]
    tag = "v" + version
    title = f"Impono {tag}"
    body = folder / f"RELEASE-{version}.md"
    repo = ["--repo", REPO]
    if "draft" not in state:
        if not release_exists(tag):
            print("Creating a GitHub draft…")
            run("gh", "release", "create", tag, *repo, "--verify-tag", "--draft",
                "--title", title, "--notes-file", body)
        draft = view(tag)
        require(draft["isDraft"] and draft["body"].strip() == body.read_text().strip()
                and draft["name"] == title, "Conflicting GitHub release.")
        state["draft"] = draft["id"]
        save(folder, state)

    def verify():
        release = view(tag)
        require(release["id"] == state["draft"] and release["tagName"] == tag
                and not release["isPrerelease"] and release["name"] == title
                and release["body"].strip() == body.read_text().strip(),
                "GitHub release metadata changed. Refusing to publish.")
        return release, check_assets(release, dist, state["assets"])

    release, missing = verify()
    if missing:
        require(release["isDraft"], "Refusing to modify a public release.")
        run("gh", "release", "upload", tag, *repo, *(dist / n for n in missing))
        release, missing = verify()
    require(not missing, f"Missing GitHub uploads {missing}.")
    if release["isDraft"]:
        print("All GitHub asset sizes and SHA-256 digests match. Publishing…")
        run("gh", "release", "edit", tag, *repo, "--draft=false", "--latest")
        release, missing = verify()
    require(not release["isDraft"] and not missing, "Publication not confirmed.")
    state["published"] = release["url"]
    save(folder, state)
    print(f"Published and verified {release['url']}")


def main():
    parser = argparse.ArgumentParser(prog="./release", description=__doc__)
    parser.add_argument("version", help="New version, e.g. 1.02 (increments the build number)")
    parser.add_argument("--dry-run", action="store_true",
                        help="Check credentials, test, build and sign without submitting or publishing")
    args = parser.parse_args()
    version = args.version.removeprefix("v")
    numeric(version)
    tag = "v" + version
    folder = CACHE / "releases" / tag
    dist = ROOT / "dist" / tag
    CACHE.mkdir(exist_ok=True)
    with (CACHE / "release.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("A release is already running in this checkout.") from None
        check_checkout()
        configure()
        if folder.exists() and not args.dry_run:
            state = json.loads((folder / "state.json").read_text())
            require(version == state["version"], "Incorrect release checkpoint.")
            if "published" in state:
                print(f"Already released {state['published']}")
                return
            print(f"Resuming {tag}…")
        else:
            require(not dist.exists(), f"Refusing to overwrite {dist}.")
            check_new(tag)
            state = prepare(version, folder, args.dry_run)
            if args.dry_run:
                return
        require(git("rev-parse", "HEAD") == state.get("commit", state["head"]),
                "HEAD changed since preparation. Check the release checkpoint.")
        verify_files(folder, state["metadata"])
        distribute(folder, state, dist)
        push(folder, state)
        publish(folder, state, dist)


if __name__ == "__main__":
    if sys.version_info < (3, 11):
        sys.exit("Install Python 3.11 or newer before running ./release.")
    sys.stdout.reconfigure(line_buffering=True)
    try:
        main()
    except (RuntimeError, ValueError, OSError, subprocess.CalledProcessError, KeyError) as error:
        sys.exit(f"Release stopped. {error}")
