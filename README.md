<p align="center"><img src=".github/images/logo.png" alt="Helmr's app icon: a ship's wheel in dark olive on an ochre rounded square" width="128"></p>

# Helmr

Helmr is a macOS menu bar app that turns your Mac into a GitHub Actions self-hosted runner
for your private repositories, and keeps it working. It answers one question from the menu
bar: **will my next job run?**

Helmr sets up and supervises GitHub's official [actions/runner](https://github.com/actions/runner).
It does not modify or replace it.

## Screenshots

The panel in the menu bar: one answer for all runners, then a row for each.

<img src=".github/images/panel-dark.png" alt="The Helmr menu bar panel. It asks “Will my next jobs run?”, answers “Yes, on all 3 runners”, and lists three runners: widget running a job, gadget idle, and docs-site idle." width="320">

One runner while a job runs, with its recent history and details open, and a runner that needs you, with the button that fixes it.

<img src=".github/images/runner-running-dark.png" alt="A runner's page while a job runs. It says “Yes, one is running” with links to the job and run on GitHub, then the repository, the runner name, recent jobs and technical details." width="320">
<img src=".github/images/runner-needs-you-dark.png" alt="A runner's page that needs you. It says “No”, explains that GitHub rejected the sign-in, and offers a Sign In to GitHub Again button, with details open below." width="320">

Setup: choose a repository, then paste one line into your workflow.

<img src=".github/images/setup-choose-dark.png" alt="The setup window's repository step. Private repositories acme/widget, acme/gadget and acme/docs-site can be chosen; the public acme/website is greyed out as not allowed. An Add Runner button is at the bottom." width="440">
<img src=".github/images/setup-done-dark.png" alt="The setup window when it is done. It says the next widget job will run on this Mac and shows the line runs-on: [self-hosted, widget] with a Copy button." width="440">

Settings:

<img src=".github/images/settings-general-dark.png" alt="The General settings: open Helmr at login, notify me when a runner needs me, keep this Mac awake for jobs, and also on battery." width="400">

## Why

A self-hosted runner on a Mac fails quietly:

- GitHub deletes a runner's registration when it has not connected for a while. The runner
  then exits at every start, and queued jobs wait until GitHub cancels them after 24 hours.
- GitHub's service template sets `SessionCreate`, which starts the runner without your login
  keychain, so code signing in a job fails with `errSecInternalComponent`.
- A sleeping Mac cannot see new jobs.

Helmr notices each of these and repairs or explains it.

## What it does

- **Guided setup.** Connect GitHub, choose a repository, and Helmr downloads the runner,
  checks its SHA-256, registers it and starts it. No Terminal.
- **Several runners.** One per repository, running jobs at the same time. The runner is
  downloaded once and shared.
- **A plain answer.** The menu bar panel says "Yes", "No" or "Not yet" for each runner, with
  the reason, one button that fixes it, links to the running job on GitHub, a short history
  and technical details on request.
- **Automatic repair.** When GitHub drops a runner's registration, Helmr registers it again
  and tells you.
- **Code signing that works.** Helmr's launch agent leaves out `SessionCreate`, so jobs can
  use your login keychain.
- **Optional keep-awake** while jobs are queued or running.
- **Public repositories are refused.** A pull request from a fork could otherwise run any code
  on your Mac as you.
- **Light on your Mac.** Helmr reacts to events instead of polling, and asks GitHub every five
  minutes while everything is healthy.

## Requirements

- macOS 14 or later on Apple silicon.
- Admin access to the private repositories you want to run jobs for.
- Either the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`, or a
  fine-grained personal access token with these permissions on those repositories:
  Administration (read and write), Actions (read) and Metadata (read).

## Install

1. Download `Helmr-<version>.dmg` from the [Releases page](https://github.com/neelrocketbots/helmr/releases).
2. Open it and drag Helmr to Applications.
3. Open Helmr from Applications.

Helmr is signed ad hoc, not with an Apple Developer ID, and is not notarized by Apple, so the
first time you open it macOS says it could not verify that Helmr is free of malware. Allow it
once:

1. Click **Done** (not Move to Trash).
2. Open System Settings, Privacy & Security, and scroll down to Security.
3. Next to "Helmr was blocked to protect your Mac", click **Open Anyway**, then confirm with
   your password or Touch ID.

After that Helmr opens normally, including at login. Repeat this after each update.

If you connected Helmr with a pasted token, macOS also asks after each update whether Helmr may
use the `app.helmr.token` Keychain item: an ad hoc signature changes with every build, so macOS
sees a new app. Enter your password and choose **Always Allow**. With the GitHub CLI there is no
Keychain item to ask about.

To check what you downloaded before opening it, compare it with the release's `SHA256SUMS`:

```sh
cd ~/Downloads && shasum -a 256 -c SHA256SUMS --ignore-missing
```

Releases after 0.1.1 also carry a signed build provenance attestation, which proves the file
was built by this repository's release workflow from the release's commit. With the
[GitHub CLI](https://cli.github.com):

```sh
gh attestation verify ~/Downloads/Helmr-<version>.dmg -R neelrocketbots/helmr
```

Or build Helmr yourself (below).

### Build from source

You need Xcode with Swift 6.2 or later (Xcode 26 or later) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/neelrocketbots/helmr.git
cd helmr
xcodegen generate
xcodebuild -project Helmr.xcodeproj -scheme Helmr -configuration Debug \
  -derivedDataPath build CODE_SIGN_IDENTITY=- build
open build/Build/Products/Debug/Helmr.app
```

## Updating

Helmr 0.3 and later update themselves with [Sparkle](https://sparkle-project.org). Once a day
Helmr checks the latest release on GitHub, and when there is a new version it shows the
release notes and asks before installing anything. To check now, open Settings, About, and
click **Check for Updates**. To stop the daily check, turn off "Check for updates
automatically" in Settings, General.

The check downloads the latest release's `appcast.xml`. The request names Helmr and its
version, and nothing about you or your Mac. Each update is signed with Helmr's own update key,
and Helmr installs only one whose signature matches the key it carries. Your runners keep
running and taking jobs while Helmr updates and restarts.

Helmr 0.2 and earlier do not update themselves. To install a new version by hand:

1. Quit Helmr from Settings, About. Your runners keep running and taking jobs without it.
2. Download the new `Helmr-<version>.dmg` from the
   [Releases page](https://github.com/neelrocketbots/helmr/releases), open it and drag Helmr to
   Applications, replacing the old copy.
3. Open Helmr, and allow it once more with **Open Anyway** if macOS asks (see Install).

Helmr picks up your runners, settings and history where it left off. GitHub's runner software
updates itself; that does not need a new version of Helmr.

## First run

Helmr opens the setup window on its first launch. Afterwards, use the plus in the menu bar
panel to add another runner.

Then point a workflow at your Mac, using the label Helmr shows when setup finishes:

```yaml
jobs:
  build:
    runs-on: [self-hosted, your-repo-name]
```

## Where it keeps things

| What | Where |
|---|---|
| Runners | `~/.helmr/<owner>-<repo>/` |
| Downloaded runner releases | `~/.helmr/_cache/` |
| Launch agents | `~/Library/LaunchAgents/actions.runner.<owner>-<repo>.<name>.plist` |
| Service logs | `~/Library/Logs/actions.runner.<owner>-<repo>.<name>/` |
| History | `~/Library/Application Support/Helmr/history.json` |
| A pasted token | Your login keychain. Never in a file or in settings. |

Helmr only touches runners it set up itself. A runner you installed with `svc.sh` keeps
running untouched; setup refuses to reuse its service name.

## Removing a runner or Helmr

Remove a runner with the trash icon on its page in the panel. Helmr stops it, removes its
registration from GitHub and, if you choose, deletes its folder.

To remove Helmr, remove each runner first, then quit Helmr from Settings, About, and delete
the app. Quitting Helmr alone leaves your runners running. Deleting the app leaves a few
things behind, which you can remove yourself:

- **The download cache**, the runner releases Helmr downloaded:
  `rm -r ~/.helmr/_cache` (and `rmdir ~/.helmr` once it is empty).
- **The history file**: `rm ~/Library/Application\ Support/Helmr/history.json` (and `rmdir` its
  folder once it is empty).
- **The runners' log folders**: `~/Library/Logs/actions.runner.<owner>-<repo>.<name>`, one for
  each runner you set up.
- **Helmr's preferences**: `defaults delete app.helmr.Helmr`.
- **The Keychain item**, if you pasted a token: in Keychain Access, search for `app.helmr.token`
  and delete it, or run `security delete-generic-password -s app.helmr.token`.
- **The login item**: turn off "Open at login" in Helmr's Settings before you delete the app, or
  remove Helmr in System Settings, General, Login Items.

## Contributing

See [DEVELOPMENT.md](DEVELOPMENT.md) for building, running the tests and the project layout.

## Security

To report a vulnerability, see [SECURITY.md](SECURITY.md). Please do not open a public issue.

## License

Helmr is released under the [MIT License](LICENSE).

Helmr downloads and runs GitHub's [actions/runner](https://github.com/actions/runner), which is
also MIT licensed and is not distributed with Helmr. GitHub and GitHub Actions are trademarks of
GitHub, Inc.; Helmr is not affiliated with or endorsed by GitHub.
