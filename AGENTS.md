# F-Droid hub agent instructions

This is the one instruction file for every tool: Claude Code, Codex and T3 Code. `CLAUDE.md` only imports it. A rule for every tool goes here through a pull request, not into one tool's memory, settings or chat.

## Project

The shared pieces of Monroe's F-Droid repo (https://monroes.tech/fdroid/repo): the reusable release workflow app repos call, the per-app key script, the app list (`apps.yml`) and the index build. See README.md for how they fit together.

- This repo is public. Never commit a keystore, password, token or anything a private app repo would not want public (source links, internal names). A private app is listed only once it has a release (Monroe, 2026-12-04), and never gets a source link (`public_source: false`).
- Release a signed update to Monroe’s F-Droid repository only after Monroe has tried the build and said it's good (matching the 2026-12-21 global release rule). That is the go-ahead; don't ask again. Once approved and published, verify the new version is available in the served index and leave the Fold’s default launcher unchanged.
- Signing keys live in the macOS Keychain on the MacBook Pro (service `fdroid-signing`) and in each repo's Actions secrets. Agents may run `scripts/app-key.sh new`, `import` and `index-new`, which only write to the Keychain. Agents never read Keychain secrets; `push`, `fingerprint` and `export` are for Monroe.
- Never replace an app's key once it has a release: installed copies could no longer update. The script refuses to.
- App repos call `android-release.yml@main`, so a change to it reaches every app on its next release. Keep it backward compatible and dry-run it from one app repo (a PR that touches that repo's release.yml) before merging. Published APKs are never replaced (monroes.tech caches them for a year).
- Test the index build locally with a throwaway key (README.md, "Testing locally"), never the real index key.

## Working across tools

- Asks and status live in this repository's GitHub issues and pull requests. Check for an existing issue before opening one.
- Work is done when its pull request is merged. The PR says `Closes #<issue>`.
- If you stop before the work is merged, commit everything to the task's branch with a `HANDOFF.md` at the root, push, and keep a draft pull request linked on the issue. `HANDOFF.md` says who stopped and when, the issue, what is done, the next step, how to check it works, and any open question for Monroe.
- If the branch you pick up has a `HANDOFF.md`, start there. Delete it in your last commit; a pull request that still contains one is not ready to merge.
- Never put credentials, tokens or private message contents in an issue, a pull request or `HANDOFF.md`.
