# Developing Helmr

Requirements: Xcode with Swift 6.2 or later (Xcode 26 or later), XcodeGen (`brew install xcodegen`), an Apple silicon Mac.

One-time: create `Local.xcconfig` in the repo root with `DEVELOPMENT_TEAM = <your team id>`.
It is untracked. Without it, add `CODE_SIGN_IDENTITY=-` to the `xcodebuild` command.

    # core tests
    swift test --package-path Packages/HelmrCore

    # launchd integration tests (start and stop a throwaway sleep service)
    HELMR_LAUNCHD_TESTS=1 swift test --package-path Packages/HelmrCore --filter LaunchAgentService

    # Keychain test (writes and deletes one throwaway item in the login keychain)
    HELMR_KEYCHAIN_TESTS=1 swift test --package-path Packages/HelmrCore --filter keychainTokenStore

    # app
    xcodegen generate
    xcodebuild -project Helmr.xcodeproj -scheme Helmr -configuration Debug -derivedDataPath build build
    open build/Build/Products/Debug/Helmr.app

    # launch check: builds everything, shows no window, exits 0 after two seconds
    build/Build/Products/Debug/Helmr.app/Contents/MacOS/Helmr --smoke

    # every panel state side by side, in a window (Debug builds only)
    open build/Build/Products/Debug/Helmr.app --args --gallery

    # the same gallery rendered to PNG files, light and dark, without launching the app
    HELMR_GALLERY_DIR="$PWD/.worktrees/_bench/gallery" swift test --package-path Packages/HelmrCore --filter rendersTheGallery

    # idle benchmark: the real fleet and app model, headless, against in-process fakes of
    # GitHub and launchd; reports CPU, memory, wake-ups and panel build time against the
    # spec's budgets. Takes the given minutes plus a few seconds. Run it from the repo root.
    swift run -c release --package-path Packages/HelmrCore helmr-bench --runners 3 --minutes 10 --out docs/perf/<date>-bench.md
    # a quick check while developing
    swift run --package-path Packages/HelmrCore helmr-bench --minutes 1

The benchmark contacts no network, spawns no `launchctl`, and keeps its files in
`.worktrees/_bench/bench-home` (emptied at each run) and its settings in the defaults domain
`app.helmr.bench`. With `--home`, the folder must be missing, empty, or one the bench made;
anything else stops it and nothing is deleted. Leave the Mac awake and otherwise idle while it runs.

Run one test command at a time. Never point a test at a real runner folder.

## Making a release

`Scripts/release.sh <version>` builds the Release app, signs it with Developer ID (hardened
runtime, secure timestamp), notarizes and staples it, and packages it. It runs from any folder.

    # a rehearsal: signs ad hoc, skips notarization, needs no certificate or credentials
    Scripts/release.sh 0.1.0 --dry-run

    # the real thing, from a clean main or release/* branch
    Scripts/release.sh 0.1.0

It writes to `build/release/`, emptied at each run: `Helmr.app`, `Helmr-<version>.zip`,
`Helmr-<version>.dmg` (with an Applications link), `SHA256SUMS`, the archive with its dSYMs,
and the tool logs in `logs/`. The version must look like `1.2.3`; the build number is the
commit count (`git rev-list --count HEAD`), so a shallow clone is refused. The script never
tags, pushes or publishes; it ends by printing the `git tag`, `git push` and `gh release create`
commands to run yourself. A dry run writes the same files to `build/release/dry-run/` instead,
so it never replaces real release files; they are not notarized, so do not publish them.

A real run needs, once per Mac:

- A **Developer ID Application** certificate with its private key in your keychain (Xcode,
  Settings, Accounts, Manage Certificates, or the developer website). Only the account holder
  of the team can create one.
- A notarization profile named `helmr` in the same keychain. It prompts for an app-specific
  password (appleid.apple.com, Sign-In and Security), so the password never appears on a
  command line:

      xcrun notarytool store-credentials helmr --apple-id <your Apple ID> --team-id <team id>

By default `codesign` and `notarytool` find both where they normally look (your keychain
search list, and for `notarytool` also a profile saved with `--sync`). To use one keychain, as
CI does, set `HELMR_KEYCHAIN` to its path; that keychain must also be on the search list
(`security list-keychains -d user -s ...`), because `xcodebuild -exportArchive` looks there.

The keychain must be unlocked before the script runs. A locked keychain, or a key that does
not yet allow `codesign`, makes macOS show a dialog (or `notarytool` ask for the keychain
password on the terminal), and the run waits for an answer; with no one to answer, as in CI,
signing fails. On your Mac, the first real run may ask to let `codesign` use the key; choose
Always Allow. CI must unlock its keychain (`security unlock-keychain`) and set the key's
partition list (`security set-key-partition-list -S apple-tool:,apple:,codesign: ...`) before
running the script.
