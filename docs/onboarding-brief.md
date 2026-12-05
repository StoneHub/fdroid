# Onboarding an app (brief for agents)
Monroe is publishing his own Android apps through his own F-Droid repo at https://monroes.tech/fdroid/repo (not live yet). The shared machinery is the public hub repo StoneHub/fdroid (local checkout ~/Developer/GitRepos/fdroid). Read its README.md and AGENTS.md first, plus Fleet's ~/Developer/GitRepos/fleet/AGENTS.md, and each app repo's AGENTS.md/CLAUDE.md before touching it. Repo rules win. Worked example: StoneHub/CMF-Companion PR #13 (branch release/fdroid-signing), the first app done this way.

## Steps per app
1. State check: default branch, open PRs, dirty files, and whether another thread works in the checkout. If the local checkout is dirty or not on the default branch, `git worktree add` a new branch off origin/<default> and work there; never touch someone's uncommitted work. Clone missing repos into ~/Developer/GitRepos/.
2. Make sure a release APK builds: `./gradlew :<module>:assembleRelease` (Android SDK at ~/Library/Android/sdk; build-tools have apksigner/aapt2). Fix only what a release build needs; keep changes minimal.
3. Signing key, one per app (Monroe's decision). New key: `~/Developer/GitRepos/fdroid/scripts/app-key.sh new StoneHub/<repo> --cn "<App name>"`. It writes the keystore and password to the macOS Keychain and sets the repo's ANDROID_* Actions secrets, and prints cert-sha256. Run it once per app; it refuses to replace a key. Never read Keychain secrets (a guard blocks it; never work around the guard), never print passwords or keystores, never commit keys.
4. The release build type must not be signed with signingConfigs.debug. Existing env/properties-based release signing code may stay: the shared workflow injects signing with android.injected.signing.* properties.
5. Add .github/workflows/release.yml from the hub's templates/release.yml with cert-sha256 and module / project-dir / submodules / tag-prefix / asset-name as needed. Remove or retarget any older workflow that would also release on v* tags. Keep existing CI.
6. versionName must be X.Y.Z (optional -suffix) and equal the tag without its prefix; versionCode must be above every released APK's.
7. Store listing in fastlane/metadata/android/en-US/: title.txt, short_description.txt (80 chars max), full_description.txt (accurate, from the README and code; plain and professional, no hype, no emojis, no invented features; simple HTML lists allowed), images/icon.png 512x512 rendered from the real launcher icon (rsvg-convert is installed for vector drawables), changelogs/<versionCode>.txt. Screenshots only if real (an emulator capture is fine if easy); never fabricate.
8. Open a PR. Because it touches release.yml, the release workflow dry-runs on it (build, sign, verify, no release). Fix until the dry run and existing CI pass. Then do what your group instruction says about merging and tagging.
9. Don't edit the hub repo. Report the apps.yml entry instead; the coordinator merges all entries.

## Rules
- Private repos stay private. Monroe accepts that a private app's APK and listing text become public through the F-Droid repo once the app has a release. Never tag the first release of a private repo that has none: releasing is Monroe's okay.
- Don't archive or delete repos, force-push, reset, or rewrite history. Don't start subagents.
- Merging: follow each repo's rules. If they don't require Monroe's review, merge your own PR once checks pass (Monroe: done means merged).
- No credentials, tokens or private message contents in files, PRs, issues or your report.

## Final message
Per app: PR URL and state, release tag and URL if any, cert-sha256, the apps.yml entry (id, repo, channel: phone, signer, name, summary, license as SPDX id from LICENSE or "Proprietary" if none, categories from F-Droid's list, public_source true only for public repos, tag_prefix if not "v"), and anything Monroe must decide.
