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

    # isolated runner engines (build a tiny image, start and stop throwaway containers);
    # each needs its engine installed: Apple container, or the current Docker context
    HELMR_CONTAINER_TESTS=1 swift test --package-path Packages/HelmrCore --filter EngineIntegrationTests
    HELMR_DOCKER_TESTS=1 swift test --package-path Packages/HelmrCore --filter EngineIntegrationTests

    # isolated runners end to end on Apple container, Colima and the real GitHub API: sets up,
    # pauses, resumes, relaunches and removes throwaway helmr-e2e-* runners on
    # neelrocketbots/algolia-mcp (override with HELMR_E2E_REPO_APPLE, HELMR_E2E_REPO_DOCKER)
    # A Helmr running on the same engine deletes the suite's exited containers, whose runners it
    # does not store. That is fine: the suite cleans up its own anyway.
    HELMR_E2E=1 HELMR_E2E_TOKEN="$(gh auth token)" swift test --package-path Packages/HelmrCore --filter EndToEnd

    # Kiri end to end, with a real job: needs a repository with a kiri.yml workflow that takes a
    # `label` input and runs on [self-hosted, <label>]; skipped unless HELMR_E2E_REPO_KIRI is set
    HELMR_E2E=1 HELMR_E2E_TOKEN="$(gh auth token)" HELMR_E2E_REPO_KIRI=owner/repo \
      swift test --package-path Packages/HelmrCore --filter kiriRunsAJob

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

    # the README screenshots (.github/images), then the website's WebP files from them: cropped to
    # the card with rounded, transparent corners (needs cwebp: brew install webp)
    HELMR_SCREENSHOT_DIR="$PWD/.github/images" swift test --package-path Packages/HelmrCore --filter rendersTheReadmeScreenshots
    swift Scripts/site-screenshots.swift .github/images site/images

    # the social image (site/og.png, 1200x630) from Scripts/og/og.html, after the site screenshots
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=1 --virtual-time-budget=4000 --window-size=1200,630 --screenshot="$PWD/site/og.png" "file://$PWD/Scripts/og/og.html"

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
(the gated launchd, Keychain, engine and end-to-end tests stay off), the Debug app build signed
ad hoc, the `--smoke` launch check, and `Scripts/release.sh 0.0.0 --dry-run`, so the Release
archive, the zip and the disk image are built on every pull request rather than first at a tag.
A newer push to the same pull request or branch cancels the run it replaces.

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

Releases are made by [Release Please](https://github.com/googleapis/release-please) from the
[Conventional Commits](https://www.conventionalcommits.org) on `main`; nobody tags by hand.

1. On every push to `main`, `.github/workflows/release-please.yml` opens or updates a release
   pull request, "chore(main): release X.Y.Z". It bumps `version.txt` and
   `.release-please-manifest.json`, and adds the new commits to `CHANGELOG.md`. While Helmr is
   below 1.0, `feat` bumps the minor version, `fix` and `perf` the patch, and a breaking change
   (`feat!:` or a `BREAKING CHANGE:` footer) also only the minor. `docs` commits are listed;
   `chore`, `ci`, `test` and `refactor` are not, and do not start a release on their own.
2. Merge that pull request when you want to release. CI does not run on it (a pull request
   made with a workflow's own token starts no workflow), so merge it with the admin bypass; it
   changes only the version files and the changelog, and CI runs on `main` after the merge.
3. Release Please then tags the merge `vX.Y.Z` and creates a **draft** GitHub release with the
   changelog as its notes (`draft` and `force-tag-creation` in `release-please-config.json`),
   and calls `.github/workflows/release.yml`. That builds the app, attaches
   `Helmr-X.Y.Z.dmg`, `Helmr-X.Y.Z.zip`, `SHA256SUMS` and `appcast.xml`, adds install steps and
   the checksums to the notes, and only then publishes the release as the latest. The app's
   update feed is the latest release's `appcast.xml`, so the feed never points at a release
   whose files are not all there yet. If the build fails, the release stays a draft and
   installed copies see nothing new.

To build an existing release again, for example after a failed run, delete any files it already
has on GitHub and run the Release workflow by hand (Actions, Release, Run workflow) with its
tag. To force a version number, put `Release-As: 1.0.0` in a commit message's footer.

`release.yml` first checks the secrets below, and stops before building anything if they are
not a complete set. `SPARKLE_ED_PRIVATE_KEY` is always needed. For the signing secrets:

- **None**: the app is signed ad hoc and not notarized.
- **The two certificate secrets**: signed with Developer ID, not notarized.
- **All five**: signed with Developer ID and notarized. This is how Helmr is released today.

A release that is not notarized tells users in its notes how to open it. The workflow also
stops there if the tagged commit is not on `main` or a `release/*` branch, if there is no
GitHub release for the tag, or if the release already has files. It then imports the
certificate (its private key marked non-exportable), when it is set, into a keychain that
exists only for that job, stores the notary profile in it if the notary secrets are set, runs
`Scripts/release.sh X.Y.Z` with `HELMR_KEYCHAIN` set to it, deletes the keychain (also when a
step failed), records a signed build provenance attestation for the disk image and the zip
(`actions/attest`; users check it with `gh attestation verify`), and attaches the files.

Dependabot (`.github/dependabot.yml`) opens one pull request a week that updates the pinned
actions, as `ci:` commits, so they never start a release on their own.

### Before the first release

Do these in this order:

1. If the repository is private, decide whether anything in its files or its git history
   should not become public, and deal with it first. Rewriting history changes every commit.
2. Make the repository public.
3. Create the `release` environment, the repository secrets and the `v*` tag ruleset (below).
4. Merge the first release pull request.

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
and tags" allow the branch `main` (Release Please runs there) and the tag pattern `v*.*.*`.
Then the release job runs only on those refs. Keep both to yourself and Release Please: a
branch ruleset on `main` that requires a pull request and passing checks, and a tag ruleset
(Settings, Rules, Rulesets, New tag ruleset) that targets tags matching `v*`, turns on
"Restrict updates" and "Restrict deletions", and lists only the repository admin role in its
bypass list, so no published version tag can be moved or deleted. Leave "Restrict creations"
off: Release Please creates the tag with the workflow's token, and in a repository owned by a
personal account GitHub Actions cannot be added to a ruleset's bypass list. Creating a tag then
needs write access, which only you and workflows on `main` have; pull requests from forks get
a read-only token. Release Please also needs "Allow GitHub Actions to create and approve pull
requests" (Settings, Actions, General).

The secrets are repository secrets (Settings, Secrets and variables, Actions), not secrets of
the environment. The signing secrets belong to the Apple Developer team, not to Helmr: the same
certificate and notary key sign and notarize every app of the team, so they carry no `HELMR_`
prefix and have the same names in every repository that uses them. Store all five, or none of
them to release signed ad hoc. The certificate needs a paid
Apple Developer Program membership; notarizing needs the certificate too. `gh secret set` reads
the value from its standard input, or asks for it, so no secret is typed on a command line:

| Secret | What it is |
|---|---|
| `DEVELOPER_ID_P12_BASE64` | The Developer ID Application certificate with its private key, as a base64-encoded `.p12` file. |
| `DEVELOPER_ID_P12_PASSWORD` | The password of that `.p12` file. |
| `NOTARY_API_KEY_P8_BASE64` | An App Store Connect API key with the Developer role, as a base64-encoded `.p8` file. |
| `NOTARY_API_KEY_ID` | That key's Key ID. |
| `NOTARY_API_ISSUER_ID` | The Issuer ID of your App Store Connect team. |

The certificate: on a Mac that has the **Developer ID Application** certificate and its private
key (see below), open Keychain Access, choose My Certificates, select "Developer ID Application:
*name* (*team id*)", choose File, Export Items, and save it as a Personal Information Exchange
(`.p12`) file with a strong password. Then:

    base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_P12_BASE64
    gh secret set DEVELOPER_ID_P12_PASSWORD     # asks for the password
    rm DeveloperID.p12

The notary key: in App Store Connect, open Users and Access, Integrations, App Store Connect
API, Team Keys, and generate a key with the **Developer** role (only the Account Holder or an
Admin can). Download `AuthKey_<key id>.p8`; it can be downloaded only once. The Key ID is in
the list of keys and the Issuer ID above it. Then:

    base64 -i AuthKey_<key id>.p8 | gh secret set NOTARY_API_KEY_P8_BASE64
    gh secret set NOTARY_API_KEY_ID             # asks for the Key ID
    gh secret set NOTARY_API_ISSUER_ID          # asks for the Issuer ID

Keep the `.p8` file somewhere safe, or delete it and revoke the key when you replace it.

The update key, `SPARKLE_ED_PRIVATE_KEY`, belongs to Helmr alone and is always needed: the
private half of Helmr's Sparkle key in base64. Sparkle's `generate_keys` (in `bin/` of the
[Sparkle release](https://github.com/sparkle-project/Sparkle/releases) whose version
`project.yml` pins) makes an EdDSA key pair, keeps the private half in your login keychain
under the account `helmr`, and prints the public half. The public half goes into `project.yml`
as `HELMR_SPARKLE_PUBLIC_KEY`, and from there into the app's Info.plist as `SUPublicEDKey`:

    ./bin/generate_keys --account helmr
    ./bin/generate_keys --account helmr -x helmr-sparkle.key
    gh secret set SPARKLE_ED_PRIVATE_KEY < helmr-sparkle.key
    rm helmr-sparkle.key

Do not replace this key. Installed copies accept only updates signed with the key they carry
(Sparkle accepts a new key only when the update is also signed with the same Developer ID as
the installed copy), so a release signed ad hoc with a new key reaches no one who already has
Helmr. Keep a copy of the exported private half somewhere safe as well as in the secret. `Scripts/appcast.sh` refuses to sign
with a key that does not match the app's `SUPublicEDKey`, and `Scripts/release.sh` refuses to
build a release while `SUPublicEDKey` is not a real key (a dry run only notes it).

### The update feed

`Scripts/appcast.sh <version>` signs `build/release/Helmr-<version>.zip` with the update key,
read from its standard input, and writes `build/release/appcast.xml`, with one item: this
release. The release workflow runs it after `release.sh`, with the changelog rendered as HTML
for Sparkle's update window, and attaches the file to the release. Each copy of Helmr asks
`https://github.com/neelrocketbots/helmr/releases/latest/download/appcast.xml` (`SUFeedURL`,
from `HELMR_FEED_URL` in `project.yml`), which GitHub redirects to the latest published
release's copy.

A Debug build does not check for updates unless it runs with `HELMR_UPDATES=1`, and the
`--smoke` launch check and the gallery never do.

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
