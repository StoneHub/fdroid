# Quest (VR) repo plan

Status 2026-12-04: researched, nothing built. Monroe decided VR apps get their own F-Droid repo.

## Gate first: does F-Droid work on a Quest?
No report confirms the F-Droid client installs or updates apps on Horizon OS. Test on the headset before building anything (developer mode, adb):

1. `adb shell getprop ro.build.version.sdk`; `adb shell pm list features | sort > quest-features.txt`
2. `adb install F-Droid.apk` (from f-droid.org); open it from Library → Unknown Sources.
3. Allow "Install unknown apps" for F-Droid (Settings → Apps, or `adb shell appops set org.fdroid.fdroid REQUEST_INSTALL_PACKAGES allow`).
4. Install a small app, then let F-Droid update an older copy; check `dumpsys package <id> | grep -E 'versionName|installerPackageName'`. Some Horizon OS builds don't report install results back to the installing app; note whether F-Droid hangs.
5. Once the Quest repo exists, add it by link and confirm it shows as a separate repo and the app isn't hidden as incompatible (F-Droid hides apps whose required `uses-feature`s the device doesn't report).

## If it works
- **Own index key, required.** The client treats a repo signed with an already-known index key as a mirror of that repo (fdroidclient `RepoAdder.kt`), so sharing the phone key would merge the two.
- Channel `quest`: dir `fdroid-quest`, url `https://monroes.tech/fdroid-quest/repo`, index secrets `FDROID_QUEST_*`. Hub work: per-channel key env in `build_repo.py`, `app-key.sh index-new --channel`, pack every channel in `build-repo.yml` and compare a combined inputs hash, skip empty channels.
- Build: GameCI `game-ci/unity-builder` in Actions (Unity Personal: `UNITY_LICENSE`, `UNITY_EMAIL`, `UNITY_PASSWORD`, set by Monroe), `versioning: Tag`, then zipalign + apksigner with the app's normal `ANDROID_*` key and the same signer/version checks. Share those checks with `android-release.yml` through a composite action.
- monroes-tech already moves any `fdroid*` folder; its sanity checks would need to cover `fdroid-quest/` too.

## QuickCopyAR readiness (not release-ready)
Unity 6000.3.2f1 with OpenXR (README says 2022.3 / Meta XR SDK). Build app id is still `com.DefaultCompany.MixedRealityTemplate` (manifest says `com.flyingchangesfarm.quickcopy`); versionCode 1, company DefaultCompany; custom manifest and Gradle template are off, so the ML Kit dependency and passthrough/hand-tracking entries are probably not in the build; only SampleScene is built. GameCI images seen: `6000.3.30f1-android`, so an editor bump may be needed.

## Monroe's decisions (2026-12-05)
1. App id: `com.monroestone.quickcopyar`.
2. Build on the Pro by hand, not GameCI: no Unity secrets in GitHub. Monroe installs Unity Hub and the project's editor (with Android Build Support) on the Pro and signs in; releases are built, zipaligned and signed locally with the app's own key, and the APK is uploaded to a GitHub release (like WikiRadius 0.1.0). The editor-bump question goes away.
3. Flag the listing NonFreeComp/NonFreeDep (Unity, ML Kit).
4. Repo "Monroe Stone's Quest apps" at https://monroes.tech/fdroid-quest/repo, own index key.
Still gated on the headset test above.
