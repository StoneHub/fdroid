# Monroe Stone's F-Droid repo

Android apps by Monroe Stone, installable and kept up to date with the [F-Droid](https://f-droid.org) client.

**Add the repo:** https://monroes.tech/fdroid/repo?fingerprint=873BAEC32D1D516FDA08C2A81CBAA172DA4927ACA12BE0342DFBB3F3870A8F79

| | |
|---|---|
| Repo URL | `https://monroes.tech/fdroid/repo` |
| Fingerprint (SHA-256) | `873BAEC32D1D516FDA08C2A81CBAA172DA4927ACA12BE0342DFBB3F3870A8F79` |

This repository holds the shared machinery. The apps' code lives in their own repos.

## How a release reaches phones

1. An app repo pushes a tag `vX.Y.Z` (the app's `versionName`, with a higher `versionCode` than the last release).
2. The app's `release.yml` calls [`android-release.yml`](.github/workflows/android-release.yml) here. It builds the release APK, signs it with the app's own key from the repo's secrets, checks the signer against the pinned certificate and the version against the tag and the previous release, and attaches the APK to a GitHub release.
3. [`build-repo.yml`](.github/workflows/build-repo.yml) runs on demand (`workflow_dispatch`) or when repo config changes on `main`. [`scripts/build_repo.py`](scripts/build_repo.py) downloads the newest release APKs of every app in [`apps.yml`](apps.yml), drops any not signed with the app's pinned key, adds each app's fastlane metadata from its default branch, and runs `fdroid update` to write an index signed with the repo key. When anything changed it publishes `fdroid-site.tar.gz` and `repo-info.json` on the `repo-latest` release.
4. When it publishes, it starts monroes.tech's deploy (repo `monroes-tech`, via the `SITE_DEPLOY_TOKEN` secret), which unpacks that bundle into `/fdroid/` and publishes it to Firebase Hosting. The site also deploys on its own every three days.

A published APK never changes. The repo names it `<appId>_<versionCode>.apk` and monroes.tech caches APKs for a year, so the release workflow refuses to replace an APK already attached to a release. Fix a bad release by tagging a new version with a higher versionCode.

## Adding an app

1. Create its key on the MacBook Pro: `scripts/app-key.sh new StoneHub/<repo> --cn "<App name>"`. This stores the keystore and password in the Keychain (service `fdroid-signing`) and sets the repo's `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD` secrets. It prints `cert-sha256`. For an app that already has a key, use `scripts/app-key.sh import StoneHub/<repo> <release-signing.properties>` instead.
2. Copy [`templates/release.yml`](templates/release.yml) to the app repo's `.github/workflows/release.yml` and set `cert-sha256` (and `module`, `project-dir`, `submodules` or `tag-prefix` if needed).
3. Add store metadata to the app repo in the fastlane layout: `fastlane/metadata/android/en-US/` with `title.txt`, `short_description.txt` (max 80 characters), `full_description.txt`, `images/icon.png` (512×512; needed because adaptive icons can't be read from the APK), `images/phoneScreenshots/*.png` and `changelogs/<versionCode>.txt`.
4. Open a PR with the new release.yml: the release workflow dry-runs on it (build, sign, verify, no release). After merge, tag a release.
5. Add the app to `apps.yml` with the same `signer` pin.

Build-time keys (a Maps API key, say): put the `local.properties` lines in the app repo's `LOCAL_PROPERTIES` Actions secret. The release workflow appends them to `local.properties` before the build. Restrict such a key to the app's package and release certificate SHA-1.

Private repos: list an app only once it has a release, with `public_source: false`, and make sure the hub's `FDROID_SOURCE_TOKEN` secret (a fine-grained token with read access to its contents) covers the repo.

## Keys

Every app has its own signing key; the repo index has another. All live in the MacBook Pro's login Keychain under service `fdroid-signing` and in GitHub Actions secrets, and `scripts/app-key.sh` backs them up to 1Password (`Personal` vault by default, item `F-Droid Signing Key - <owner/repo>`, with the `.p12` file attached and passwords concealed). Losing an app's key means its users must uninstall and reinstall to get updates. To back up existing Keychain keys to 1Password (Monroe-run, since agents never read Keychain secrets):

```sh
scripts/app-key.sh backup-1password --all
```

Or export a raw `.p12` copy with `scripts/app-key.sh export <owner/repo> <dir>`.

## Testing locally

```sh
python3 -m venv .venv && .venv/bin/pip install fdroidserver==2.4.6
keytool -genkeypair -keystore /tmp/test.p12 -storetype PKCS12 -alias repokey -keyalg RSA \
  -dname CN=test -storepass testtest -keypass testtest
FDROID_KEYSTORE_FILE=/tmp/test.p12 FDROID_KEYSTORE_PASSWORD=testtest FDROID_KEY_PASSWORD=testtest \
  ANDROID_HOME=~/Library/Android/sdk PATH=.venv/bin:$PATH \
  python scripts/build_repo.py --out site --only com.stonecode.screentimeouttile
```
