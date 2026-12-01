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

    # the menu bar icon in every state, on light and dark menu bars (menubar-icon.png)
    HELMR_MENUBAR_ICON_DIR="$PWD/.worktrees/_bench/icon" swift test --package-path Packages/HelmrCore --filter rendersTheMenuBarIconSheet

    # the app icon, the same ship's wheel, into the asset catalog (commit the PNGs it writes)
    HELMR_APP_ICON_DIR="$PWD/App/Assets.xcassets/AppIcon.appiconset" swift test --package-path Packages/HelmrCore --filter rendersTheAppIcon

    # idle benchmark: the real fleet and app model, headless, against in-process fakes of
    # GitHub and launchd; reports CPU, memory, wake-ups and panel build time against the
    # performance budgets. Takes the given minutes plus a few seconds. Run it from the repo root.
    swift run -c release --package-path Packages/HelmrCore helmr-bench --runners 3 --minutes 10 --out .worktrees/_bench/<date>-bench.md
    # a quick check while developing
    swift run --package-path Packages/HelmrCore helmr-bench --minutes 1

The benchmark contacts no network, spawns no `launchctl`, and keeps its files in
`.worktrees/_bench/bench-home` (emptied at each run) and its settings in the defaults domain
`app.helmr.bench`. With `--home`, the folder must be missing, empty, or one the bench made;
anything else stops it and nothing is deleted. Leave the Mac awake and otherwise idle while it runs.

Run one test command at a time. Never point a test at a real runner folder.

## Continuous integration

`.github/workflows/ci.yml` runs on every pull request and every push to `main`: the core tests
(the gated launchd and Keychain tests stay off), the Debug app build signed ad hoc, the
`--smoke` launch check, and `Scripts/release.sh 0.0.0 --dry-run`, so the Release archive, the
zip and the disk image are built on every pull request rather than first at a tag. A newer push
to the same pull request or branch cancels the run it replaces.

Both workflows install a pinned XcodeGen release from GitHub and check its SHA-256 before
running it (`XCODEGEN_VERSION` and `XCODEGEN_SHA256` in each), and `release.sh` runs that
binary through the `XCODEGEN` variable. To move to another version, change both values in both
workflows (the checksum is listed with the release's assets, or run `shasum -a 256` on the
downloaded `xcodegen.zip`), and regenerate locally with the same version: the dry run fails if
`xcodegen generate` changes a tracked file.

Both workflows run on GitHub-hosted `macos-26` runners, never on a self-hosted runner: the
repository is public, and a pull request from a fork could run any code on one. They select
Xcode by the path in `XCODE_APP` at the top of each workflow. When the runner image drops that
version, pick another Xcode 26 from the image's list in
[actions/runner-images](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md).

## Making a release

Push a version tag; `.github/workflows/release.yml` does the rest:

    git switch main && git pull
    git tag -s v0.1.0 -m "Helmr 0.1.0"
    git push origin v0.1.0

The tagged commit must be on `main` or a `release/*` branch. The workflow first checks the
secrets below, and stops before building anything if they are not a complete set:

- **None**: the app is signed ad hoc and not notarized. This is how Helmr is released today,
  without a paid Apple Developer Program membership.
- **The two certificate secrets**: signed with Developer ID, not notarized.
- **All five**: signed with Developer ID and notarized.

A release that is not notarized tells users in its notes how to open it.
It also stops there if the tagged commit is not on `main` or a `release/*` branch, or if a
GitHub release for the tag already exists. It then imports the certificate (its private key
marked non-exportable), when it is set, into a keychain that exists only for that job,
stores the notary profile in it if the notary secrets are set, runs `Scripts/release.sh 0.1.0` with `HELMR_KEYCHAIN` set to it, deletes
the keychain (also when a step failed), and creates the GitHub release for the tag with
`Helmr-0.1.0.dmg`, `Helmr-0.1.0.zip` and `SHA256SUMS` attached, its notes listing the commits
since the previous tag. If a run fails before the release is created, fix the cause and re-run
the job from the Actions tab; if the fix needs a new commit, delete the tag
(`git push origin :refs/tags/v0.1.0 && git tag -d v0.1.0`) and tag the new commit.

### Before the first release

Do these in this order:

1. If the repository is private, decide whether anything in its files or its git history
   should not become public, and deal with it first. Rewriting history changes every commit.
2. Make the repository public.
3. Create the `release` environment, its secrets and the `v*` tag ruleset (below).
4. Push a version tag.

The order matters because of what a private repository can use. From GitHub's documentation,
checked on 2026-11-30:

- Environment secrets in a private repository need GitHub Pro, Team or Enterprise. On Free they
  exist only in public repositories, and the release job would stop at "The secret … is not
  set".
- Deployment branch and tag rules on an environment in a private repository need GitHub Pro or
  Team.
- Required reviewers on an environment in a private repository need GitHub Enterprise.
- Rulesets, the tag ruleset included, in a private repository need GitHub Pro, Team or
  Enterprise Cloud.
- Hosted macOS runners are free in a public repository. In a private one they draw from the
  plan's included Actions allowance at about ten times the rate of a Linux runner ($0.062 a
  minute against $0.006), which also applies to the CI workflow.

### Release secrets

Create an environment named `release` (Settings, Environments), and under "Deployment branches
and tags" allow only the tag pattern `v*.*.*`. Then only a run started by such a tag can read
its secrets, but any such run can, so anyone who can push a `v*.*.*` tag can. Close that with
a tag ruleset (Settings, Rules, Rulesets, New tag ruleset): target tags matching `v*`, turn on
"Restrict creations", "Restrict updates" and "Restrict deletions", and add only yourself (the
repository admin role) to the bypass list, so only you can create or move a version tag.

Store these secrets in the environment, or none of them to release signed ad hoc. The
certificate needs a paid Apple Developer Program membership; notarizing needs the certificate
too. `gh secret set` reads the value from its standard input, or
asks for it, so no secret is typed on a command line:

| Secret | What it is |
|---|---|
| `HELMR_DEVELOPER_ID_P12` | The Developer ID Application certificate with its private key, as a base64-encoded `.p12` file. |
| `HELMR_DEVELOPER_ID_PASSWORD` | The password of that `.p12` file. |
| `HELMR_NOTARY_KEY_P8` | An App Store Connect API key with the Developer role, as a base64-encoded `.p8` file. |
| `HELMR_NOTARY_KEY_ID` | That key's Key ID. |
| `HELMR_NOTARY_ISSUER_ID` | The Issuer ID of your App Store Connect team. |

The certificate: on a Mac that has the **Developer ID Application** certificate and its private
key (see below), open Keychain Access, choose My Certificates, select "Developer ID Application:
*name* (*team id*)", choose File, Export Items, and save it as a Personal Information Exchange
(`.p12`) file with a strong password. Then:

    base64 -i DeveloperID.p12 | gh secret set HELMR_DEVELOPER_ID_P12 --env release
    gh secret set HELMR_DEVELOPER_ID_PASSWORD --env release     # asks for the password
    rm DeveloperID.p12

The notary key: in App Store Connect, open Users and Access, Integrations, App Store Connect
API, Team Keys, and generate a key with the **Developer** role (only the Account Holder or an
Admin can). Download `AuthKey_<key id>.p8`; it can be downloaded only once. The Key ID is in
the list of keys and the Issuer ID above it. Then:

    base64 -i AuthKey_<key id>.p8 | gh secret set HELMR_NOTARY_KEY_P8 --env release
    gh secret set HELMR_NOTARY_KEY_ID --env release             # asks for the Key ID
    gh secret set HELMR_NOTARY_ISSUER_ID --env release          # asks for the Issuer ID

Keep the `.p8` file somewhere safe, or delete it and revoke the key when you replace it.

### On your Mac

`Scripts/release.sh <version>` builds the Release app, signs it with Developer ID (hardened
runtime, secure timestamp), notarizes and staples it, and packages it. It runs from any folder.
The release workflow runs the same script; you can also run it yourself.

    # a rehearsal: signs ad hoc, skips notarization, needs no certificate or credentials
    Scripts/release.sh 0.1.0 --dry-run

    # release files signed ad hoc, not notarized; needs no certificate or credentials
    Scripts/release.sh 0.1.0 --ad-hoc

    # signs with Developer ID but skips notarization; needs no notary profile
    Scripts/release.sh 0.1.0 --no-notarize

    # the real thing, from a clean main or release/* branch
    Scripts/release.sh 0.1.0

It writes to `build/release/`, emptied at each run: `Helmr.app`, `Helmr-<version>.zip`,
`Helmr-<version>.dmg` (with an Applications link), `SHA256SUMS`, the archive with its dSYMs,
and the tool logs in `logs/`. The version must look like `1.2.3`; the build number is the
commit count (`git rev-list --count HEAD`), so a shallow clone is refused. The script never
tags, pushes or publishes; it ends by printing the `git tag`, `git push` and `gh release create`
commands to run yourself. A dry run writes the same files to `build/release/dry-run/` instead,
so it never replaces real release files; they are not notarized, so do not publish them. A real
run empties all of `build/release/`, so it also removes `build/release/dry-run/`.

A real run needs, once per Mac:

- A **Developer ID Application** certificate with its private key in your keychain (Xcode,
  Settings, Accounts, Manage Certificates, or the developer website). Only the account holder
  of the team can create one.
- A notarization profile named `helmr` in the same keychain (not with `--no-notarize`). It prompts for an app-specific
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
