#!/usr/bin/env python3
"""Build Monroe's F-Droid repos from the apps' GitHub release APKs.

For each app in apps.yml it downloads the APKs of the most recent releases,
keeps only those signed with the app's pinned certificate, pulls the app's
fastlane metadata from the default branch, and runs `fdroid update` to write a
signed index. The result is a folder per channel under --out, plus
repo-info.json, ready to be packed as fdroid-site.tar.gz.

Needs: gh (authenticated), fdroidserver, Android build-tools (apksigner,
aapt2) under $ANDROID_HOME, and the index keystore described by the
FDROID_KEYSTORE_FILE, FDROID_KEYSTORE_PASSWORD, FDROID_KEY_ALIAS and
FDROID_KEY_PASSWORD environment variables.

    scripts/build_repo.py --out build [--only <appId>] [--channel phone]
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from datetime import datetime, timezone
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
GH_ENV_TOKEN = "FDROID_SOURCE_TOKEN"  # read access to private app repos


def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


def gh(*args: str, binary: bool = False, token_env: str = GH_ENV_TOKEN) -> bytes | str:
    env = dict(os.environ)
    if env.get(token_env):
        env["GH_TOKEN"] = env[token_env]
    out = subprocess.run(["gh", *args], check=True, capture_output=True, env=env)
    return out.stdout if binary else out.stdout.decode()


def build_tools() -> Path:
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or "")
    versions = sorted((sdk / "build-tools").iterdir(), key=lambda p: [int(x) if x.isdigit() else x for x in re.split(r"[.-]", p.name)])
    return versions[-1]


def apk_signer_sha256(apk: Path) -> list[str]:
    out = subprocess.run([str(build_tools() / "apksigner"), "verify", "--print-certs", str(apk)],
                         check=True, capture_output=True, text=True).stdout
    # apksigner prints "Signer #1 certificate SHA-256 digest: x" (<= 36),
    # "V2 Signer: certificate SHA-256 digest: x" (37+), or a minSdkVersion range with key rotation.
    digests = sorted(set(re.findall(r"^(?:V[0-9.]+ )?Signer[^\n]*?certificate SHA-256 digest: ([0-9a-f]{64})\s*$", out, re.M)))
    if not digests:
        log(f"    apksigner ({build_tools().name}) printed no signer digest:\n{out}")
    return digests


def apk_badging(apk: Path) -> dict[str, str]:
    out = subprocess.run([str(build_tools() / "aapt2"), "dump", "badging", str(apk)],
                         check=True, capture_output=True, text=True).stdout.splitlines()[0]
    return dict(re.findall(r"(\w+)='([^']*)'", out))


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def releases(repo: str, prefix: str, token_env: str = GH_ENV_TOKEN) -> list[dict]:
    data = json.loads(gh("api", f"repos/{repo}/releases?per_page=50", token_env=token_env))
    out = [r for r in data if not r["draft"] and r["tag_name"].startswith(prefix)]
    return sorted(out, key=lambda r: r["published_at"] or "", reverse=True)


def download_asset(repo: str, asset: dict, dest: Path, token_env: str = GH_ENV_TOKEN) -> None:
    data = gh("api", "-H", "Accept: application/octet-stream", f"repos/{repo}/releases/assets/{asset['id']}", binary=True, token_env=token_env)
    dest.write_bytes(data)


def fetch_fastlane(repo: str, ref: str, dest: Path, token_env: str = GH_ENV_TOKEN) -> bool:
    """Copy fastlane/metadata/android/<locale>/ at ref into dest/<locale>/."""
    data = gh("api", f"repos/{repo}/tarball/{ref}", binary=True, token_env=token_env)
    found = False
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        for member in tar.getmembers():
            parts = member.name.split("/")
            # <owner-repo-sha>/fastlane/metadata/android/<locale>/...
            if len(parts) < 6 or parts[1:4] != ["fastlane", "metadata", "android"] or not member.isfile():
                continue
            rel = Path(*parts[4:])
            if ".." in rel.parts:
                continue
            target = dest / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(tar.extractfile(member).read())
            found = True
    return found


def write_app_metadata(app: dict, version_codes: list[int], meta_dir: Path) -> None:
    meta = {
        "Categories": app.get("categories", []),
        "License": app["license"],
        "AuthorName": app.get("author", "Monroe Stone"),
        # fdroidserver attaches changelogs/<code>.txt to matching Builds only.
        "Builds": [{"versionCode": code} for code in sorted(version_codes)],
    }
    if app.get("public_source"):
        meta["SourceCode"] = f"https://github.com/{app['repo']}"
        meta["IssueTracker"] = f"https://github.com/{app['repo']}/issues"
        meta["Changelog"] = f"https://github.com/{app['repo']}/releases"
    if app.get("website"):
        meta["WebSite"] = app["website"]
    if app.get("description"):
        meta["Description"] = app["description"]
    (meta_dir / f"{app['id']}.yml").write_text(yaml.safe_dump(meta, sort_keys=False))

    # Global Name/Summary fields override every locale in index-v2. Supply
    # fallbacks as localized text instead, without hiding other translations.
    default = meta_dir / app["id"] / "en-US"
    default.mkdir(parents=True, exist_ok=True)
    for key, filename in (("name", "title.txt"), ("summary", "short_description.txt")):
        path = default / filename
        if not path.is_file():
            path = default / f"{key}.txt"  # fdroidserver also reads name.txt and summary.txt
        if not path.is_file() or not path.read_text(errors="replace").strip():
            path.write_text(app[key])


def write_config(workdir: Path, channel: dict) -> None:
    keystore = os.environ["FDROID_KEYSTORE_FILE"]
    config = {
        "repo_url": channel["url"],
        "repo_name": channel["name"],
        "repo_description": " ".join(channel["description"].split()),
        "archive_older": 0,
        "repo_keyalias": os.environ.get("FDROID_KEY_ALIAS", "repokey"),
        "keystore": keystore,
        "keystorepass": {"env": "FDROID_KEYSTORE_PASSWORD"},
        "keypass": {"env": "FDROID_KEY_PASSWORD"},
        "keydname": "CN=Monroe Stone F-Droid repo, O=StoneHub",
        "make_current_version_link": False,
    }
    if os.environ.get("ANDROID_HOME"):
        config["sdk_path"] = os.environ["ANDROID_HOME"]
    icon = ROOT / "assets" / f"{channel['dir']}-icon.png"
    if icon.is_file():
        (workdir / "repo" / "icons").mkdir(parents=True, exist_ok=True)
        shutil.copy(icon, workdir / "repo" / "icons" / "icon.png")
        config["repo_icon"] = "icon.png"
    path = workdir / "config.yml"
    path.write_text(yaml.safe_dump(config, sort_keys=False))
    path.chmod(0o600)


def collect_app(app: dict, workdir: Path, inputs: list[str]) -> None:
    repo, prefix, keep = app["repo"], app.get("tag_prefix", "v"), int(app.get("keep", 2))
    token_env = app.get("token_env") or GH_ENV_TOKEN
    if app.get("token_env") and not app.get("public_source") and not os.environ.get(token_env):
        log(f"  {app['id']}: {token_env} is not set; not listed")
        return
    pin = app["signer"].replace(":", "").lower()
    if not re.fullmatch(r"[0-9a-f]{64}", pin):
        log(f"  {app['id']}: no signer pin yet; not listed")
        return
    taken = []
    for rel in releases(repo, prefix, token_env=token_env):
        if len(taken) >= keep:
            break
        apks = [a for a in rel["assets"] if a["name"].endswith(".apk")]
        if len(apks) != 1:
            log(f"  {repo} {rel['tag_name']}: {len(apks)} APKs attached, skipped")
            continue
        with tempfile.TemporaryDirectory() as tmp:
            apk = Path(tmp) / "a.apk"
            download_asset(repo, apks[0], apk, token_env=token_env)
            signers = apk_signer_sha256(apk)
            if signers != [pin]:
                log(f"  {repo} {rel['tag_name']}: signed by {signers}, not the pinned key, skipped")
                continue
            badging = apk_badging(apk)
            if badging.get("name") != app["id"]:
                raise SystemExit(f"{repo} {rel['tag_name']}: package {badging.get('name')} is not {app['id']}")
            code = badging["versionCode"]
            dest = workdir / "repo" / f"{app['id']}_{code}.apk"
            if dest.exists():
                log(f"  {repo} {rel['tag_name']}: versionCode {code} already taken, skipped")
                continue
            shutil.move(apk, dest)
            inputs.append(f"{app['id']}:{code}:{sha256_file(dest)}")
            taken.append(int(code))
            log(f"  {repo} {rel['tag_name']}: versionCode {code}")
    if not taken:
        log(f"  {app['id']}: no release signed with the pinned key yet; not listed")
        return
    meta_dir = workdir / "metadata"
    meta_dir.mkdir(exist_ok=True)
    # Store text and images come from the default branch, so a listing can be
    # improved without a new release. Changelogs are keyed by versionCode.
    ref = app.get("metadata_ref") or json.loads(gh("api", f"repos/{repo}", token_env=token_env))["default_branch"]
    if fetch_fastlane(repo, ref, meta_dir / app["id"], token_env=token_env):
        log(f"  {app['id']}: fastlane metadata from {ref}")
    write_app_metadata(app, taken, meta_dir)
    # A change to generated metadata must trigger a rebuild even with identical APKs.
    for f in [meta_dir / f"{app['id']}.yml", *sorted((meta_dir / app["id"]).rglob("*"))]:
        if f.is_file():
            inputs.append(f"meta:{f.relative_to(meta_dir)}:{sha256_file(f)}")


def repo_info(workdir: Path, channel: dict, apps: list[dict], inputs_hash: str) -> dict:
    index = json.loads((workdir / "repo" / "index-v1.json").read_text())
    by_id = {a["id"]: a for a in apps}
    info_apps = []
    for entry in index.get("apps", []):
        pid = entry["packageName"]
        pkgs = index.get("packages", {}).get(pid, [])
        latest = max(pkgs, key=lambda p: p["versionCode"]) if pkgs else {}
        loc = entry.get("localized", {}).get("en-US", {})
        # Adaptive (XML) launcher icons can't be extracted from the APK, so the
        # usable icon is normally fastlane's images/icon.png.
        if loc.get("icon"):
            icon = f"{pid}/en-US/{loc['icon']}"
        elif entry.get("icon"):
            icon = f"icons-640/{entry['icon']}"
        else:
            icon = None
        info_apps.append({
            "id": pid,
            "name": loc.get("name") or entry.get("name") or by_id[pid]["name"],
            "summary": loc.get("summary") or entry.get("summary") or by_id[pid]["summary"],
            "versionName": latest.get("versionName"),
            "versionCode": latest.get("versionCode"),
            "icon": icon,
            "sourceCode": entry.get("sourceCode") or None,
        })
    fingerprint = subprocess.run(
        ["keytool", "-list", "-v", "-keystore", os.environ["FDROID_KEYSTORE_FILE"],
         "-alias", os.environ.get("FDROID_KEY_ALIAS", "repokey"), "-storepass:env", "FDROID_KEYSTORE_PASSWORD"],
        check=True, capture_output=True, text=True).stdout
    fp = re.search(r"SHA256: ([0-9A-F:]+)", fingerprint).group(1).replace(":", "")
    return {
        "name": channel["name"],
        "url": channel["url"],
        "fingerprint": fp,
        "generatedAt": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
        "inputsHash": inputs_hash,
        "apps": sorted(info_apps, key=lambda a: a["name"].lower()),
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--channel", action="append")
    ap.add_argument("--only", action="append", help="limit to these app ids (testing)")
    args = ap.parse_args()

    spec = yaml.safe_load((ROOT / "apps.yml").read_text())
    args.out.mkdir(parents=True, exist_ok=True)
    for name, channel in spec["channels"].items():
        if args.channel and name not in args.channel:
            continue
        apps = [a for a in spec["apps"] if a["channel"] == name and (not args.only or a["id"] in args.only)]
        log(f"channel {name}: {len(apps)} app(s)")
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            (work / "repo").mkdir()
            inputs: list[str] = [json.dumps(channel, sort_keys=True)]
            for app in apps:
                inputs.append(json.dumps(app, sort_keys=True))
                collect_app(app, work, inputs)
            write_config(work, channel)
            subprocess.run(["fdroid", "update", "--pretty"],
                           cwd=work, check=True)
            inputs_hash = hashlib.sha256("\n".join(sorted(inputs)).encode()).hexdigest()
            info = repo_info(work, channel, apps, inputs_hash)
            dest = args.out / channel["dir"]
            if dest.exists():
                shutil.rmtree(dest)
            dest.mkdir(parents=True)
            shutil.copytree(work / "repo", dest / "repo", ignore=shutil.ignore_patterns("status"))
            (dest / "repo-info.json").write_text(json.dumps(info, indent=2) + "\n")
            log(f"channel {name}: {len(info['apps'])} app(s) listed, inputs {inputs_hash[:12]}")


if __name__ == "__main__":
    main()
