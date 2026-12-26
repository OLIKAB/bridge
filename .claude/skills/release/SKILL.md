---
name: release
description: Release a new version of Bridge to every user, from tests and changelog to checking that GitHub, Homebrew and the website have it. Started by the owner with /release [version].
argument-hint: "[version]"
disable-model-invocation: true
---

# Release Bridge $ARGUMENTS

The background (signing, notarization, how an update reaches users) is under "Releasing an update" in
`CLAUDE.md`. This is the order to do it in. The owner starting this skill is the go-ahead to commit,
push and release, with one stop: the changelog entry in step 3.

## 1. What ships

```sh
git status --short; git branch --show-current; git fetch && git status -sb | head -1
git describe --tags --abbrev=0 --match 'bridge-v*'     # after git fetch --tags
git log --oneline bridge-v<previous>..HEAD
```

Be on `main`, not behind `origin/main`. Other sessions often have unfinished work in the same tree:
`--release` builds the last commit, so nothing uncommitted ships by accident, but something meant to
ship can be left out. If there are uncommitted changes that aren't this session's, name the files and
ask whether they're part of the release.

## 2. Test

Run `swift test` and stop if it fails. If something users see changed and hasn't been looked at in the
installed app, use the `check-panel` skill first.

## 3. Version and changelog

Use the version given. Otherwise suggest the next patch: the owner wants patch versions for nearly
everything, polish and most new features included. Minor only for something big. A version is never
reused or lowered.

Write the entry at the top of `CHANGELOG.md`, `## [<version>] - <today>` with `### New`,
`### Improved` and `### Fixed` (only those with something in them). Write for people who use Bridge:
what they can do or will notice, one line each. Leave out refactoring, tests, docs and the website.

**Show the entry and the version, and wait for a yes.** It becomes the release's public notes.

## 4. Commit

```sh
swift scripts/make-changelog-page.swift        # writes website/changelog.html
```

Raise `VERSION` in `build.sh`. Commit unfinished feature work first, on its own, then these three files
together. Stage by name, never `git add -A`, and look at `git status` and `git log -1` right before:

```sh
git add CHANGELOG.md website/changelog.html build.sh
git commit -m "Release <version>"
```

## 5. Release

```sh
./build.sh --release
```

Run it in the background: 5 to 10 minutes, longer when Apple's notary service is slow. It pushes to
`main` itself, which also deploys the website. When it refuses, it says why:

- The push is rejected: `git pull --rebase`, then again. Never force.
- Notarization fails: `xcrun notarytool log <submission id> --keychain-profile bridge`. An agreement
  Apple wants accepted is for the owner.
- It failed after the GitHub release was made: don't release again and don't raise the version. Fix
  what's missing (the cask, usually) and say what happened.

## 6. Check that it's out

```sh
./scripts/verify-release.sh
```

The website's download and the changelog page can lag up to ten minutes; wait and run it again rather
than calling it done. Don't test with `/download`, which counts as a real download.

## 7. Report

Say in a few lines, so the owner doesn't have to ask "er den ute?":

- the version, that it's out, and the link `https://github.com/OLIKAB/bridge/releases/tag/bridge-v<version>`
- that running copies offer Update within six hours, or at once from Settings › Check for Bridge updates now
- which version is on this Mac. Leave the old one there, so the owner can see the Update button work,
  unless they ask to have it installed.
