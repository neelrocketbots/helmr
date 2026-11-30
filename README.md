# Helmr

Helmr is a macOS menu bar app that turns your Mac into a GitHub Actions self-hosted runner
for your private repositories, and keeps it working. It answers one question from the menu
bar: **will my next job run?**

Helmr sets up and supervises GitHub's official [actions/runner](https://github.com/actions/runner).
It does not modify or replace it.

> **Status: the first release is coming.** Until it is out, build Helmr from source (below).

## Screenshots

The panel in the menu bar: one answer for all runners, then a row for each.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-dark.png">
  <img src=".github/images/panel-light.png" alt="The Helmr menu bar panel. It asks “Will my next jobs run?”, answers “Yes, on all 3 runners”, and lists three runners: widget running a job, gadget idle, and docs-site idle." width="320">
</picture>

One runner while a job runs, with its recent history and details open, and a runner that needs you, with the button that fixes it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/runner-running-dark.png">
  <img src=".github/images/runner-running-light.png" alt="A runner's page while a job runs. It says “Yes, one is running” with links to the job and run on GitHub, then the repository, the runner name, recent jobs and technical details." width="320">
</picture>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/runner-needs-you-dark.png">
  <img src=".github/images/runner-needs-you-light.png" alt="A runner's page that needs you. It says “No”, explains that GitHub rejected the sign-in, and offers a Sign In to GitHub Again button, with details open below." width="320">
</picture>

Setup: choose a repository, then paste one line into your workflow.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-choose-dark.png">
  <img src=".github/images/setup-choose-light.png" alt="The setup window's repository step. Private repositories acme/widget, acme/gadget and acme/docs-site can be chosen; the public acme/website is greyed out as not allowed. An Add Runner button is at the bottom." width="440">
</picture>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-done-dark.png">
  <img src=".github/images/setup-done-light.png" alt="The setup window when it is done. It says the next widget job will run on this Mac and shows the line runs-on: [self-hosted, widget] with a Copy button." width="440">
</picture>

Settings:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-general-dark.png">
  <img src=".github/images/settings-general-light.png" alt="The General settings: open Helmr at login, notify me when a runner needs me, keep this Mac awake for jobs, and also on battery." width="400">
</picture>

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

Download `Helmr-<version>.dmg` from the [Releases page](https://github.com/neelrocketbots/helmr/releases),
open it and drag Helmr to Applications. Each release is signed with Developer ID and notarized
by Apple, and lists the files' SHA-256 checksums in `SHA256SUMS`.

The first release is coming; until it is out, build Helmr from source.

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

## License

Helmr is released under the [MIT License](LICENSE).

Helmr downloads and runs GitHub's [actions/runner](https://github.com/actions/runner), which is
also MIT licensed and is not distributed with Helmr. GitHub and GitHub Actions are trademarks of
GitHub, Inc.; Helmr is not affiliated with or endorsed by GitHub.
