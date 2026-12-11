<p align="center"><img src=".github/images/logo.png" alt="Helmr's app icon: a ship's wheel in dark navy on an ocean-blue rounded square" width="128"></p>

<p align="center">
  <a href="https://github.com/neelrocketbots/helmr/actions/workflows/ci.yml"><img src="https://github.com/neelrocketbots/helmr/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/neelrocketbots/helmr/releases/latest"><img src="https://img.shields.io/github/v/release/neelrocketbots/helmr" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B_%C2%B7_Apple_silicon-000000?logo=apple" alt="macOS 14 or later on Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/neelrocketbots/helmr" alt="MIT License"></a>
  <a href="https://github.com/jonico/awesome-runners"><img src="https://img.shields.io/badge/listed%20on-awesome--runners-blue.svg" alt="Listed on awesome-runners"></a>
</p>

<p align="center">
  <a href="https://neelrocketbots.github.io/helmr/">Website</a> ·
  <a href="https://github.com/neelrocketbots/helmr/releases/latest">Download</a>
</p>

# Helmr

**GitHub Actions runners on your Mac that keep working.**

Helmr sets up GitHub's official runner without Terminal, on your Mac for private repositories or
isolated in a fresh Linux container for public ones, and answers one question from the menu bar:
**will my next job run?**

Helmr sets up and supervises GitHub's official [actions/runner](https://github.com/actions/runner).
It does not modify or replace it.

## Screenshots

The panel in the menu bar: one answer for all runners, then a row for each.

<img src=".github/images/panel-dark.png" alt="The Helmr menu bar panel. It asks “Will my next jobs run?”, answers “Yes, on all 3 runners”, and lists three runners: widget running a job, gadget idle, and docs-site idle." width="320">

One runner while a job runs, with its recent history and details open, and a runner that needs you, with the button that fixes it.

<img src=".github/images/runner-running-dark.png" alt="A runner's page while a job runs. It says “Yes, one is running” with a link to the job on GitHub, then the repository, the runner name, recent jobs and technical details." width="320">
<img src=".github/images/runner-needs-you-dark.png" alt="A runner's page that needs you. It says “No”, explains that GitHub rejected the sign-in, and offers a Sign In to GitHub Again button, with details open below." width="320">

Setup: choose where jobs run, the engine for an isolated runner, and a repository, then paste
one line into your workflow.

<img src=".github/images/setup-runner-type-dark.png" alt="The setup window's first step, Where should jobs run? Two cards: On this Mac, for macOS jobs in private repositories, and Isolated, selected, for Linux jobs each in a fresh container, public repositories too." width="440">
<img src=".github/images/setup-engine-dark.png" alt="The setup window's engine step. It explains what isolation covers, lists Apple container (ready, selected), Docker Desktop (not installed) and Colima (not running, Helmr starts it), and says each job gets up to 4 CPUs and 8 GB of memory." width="440">
<img src=".github/images/setup-choose-dark.png" alt="The setup window's repository step for a runner on this Mac. Private repositories acme/widget, acme/gadget and acme/docs-site can be chosen; the public acme/website is greyed out as needing an isolated runner. Back and Add Runner buttons are at the bottom." width="440">
<img src=".github/images/setup-done-dark.png" alt="The setup window when it is done. It says the next widget job will run on this Mac and shows the line runs-on: [self-hosted, widget] with a Copy button." width="440">

An isolated runner's page: the engine, the container waiting for a job, and the image it came from.

<img src=".github/images/runner-isolated-dark.png" alt="An isolated runner's page. It says Yes, runs in Isolated, Colima, and its details list the engine, the waiting container, its last exit code, the runner image and the runner version." width="320">

Settings:

<img src=".github/images/settings-dark.png" alt="Helmr Settings in one pane. General: open Helmr at login, notify me when a runner needs me, keep this Mac awake for jobs, also on battery, and check for updates automatically. GitHub: the account and how Helmr is connected, with Sign In Again. About: the version with Check for Updates, Show Logs in Finder and Quit Helmr." width="440">

## Why

A self-hosted runner on a Mac fails quietly:

- GitHub deletes a runner's registration when it has not connected for a while. The runner
  then exits at every start, and queued jobs wait until GitHub cancels them after 24 hours.
- GitHub's service template sets `SessionCreate`, which starts the runner without your login
  keychain, so code signing in a job fails with `errSecInternalComponent`.
- A sleeping Mac cannot see new jobs.

Helmr notices each of these and repairs or explains it.

## What it does

- **Guided setup.** Connect GitHub, choose where jobs run and a repository, and Helmr
  downloads the runner, checks its SHA-256, registers it and starts it. For an isolated runner
  it first builds the runner's image and shows each step. No Terminal.
- **Several runners.** One per repository, running jobs at the same time. On this Mac, the
  runner is downloaded once and shared.
- **A plain answer.** The menu bar panel says "Yes", "No" or "Not yet" for each runner, with
  the reason, one button that fixes it, links to the running job on GitHub, a short history
  and technical details on request.
- **Automatic repair.** When GitHub drops the registration of a runner on this Mac, Helmr
  registers it again and tells you.
- **Code signing that works.** For runners on this Mac, Helmr's launch agent leaves out
  `SessionCreate`, so jobs can use your login keychain.
- **Optional keep-awake** while jobs are queued or running.
- **Isolated runners.** Each job runs in a fresh Linux container on Apple container, Docker
  Desktop, Colima or Kiri, from an image Helmr builds on your Mac, and the container is deleted
  when the job ends. A job cannot see your files, your Keychain or another job's files. It can
  reach your network and the internet. On Docker Desktop, Colima and Kiri the containers share
  the engine's virtual machine; on Apple container each one is its own. Linux jobs only; up to 4 CPUs and
  8 GB per job by default, less when the engine gives containers less.
- **Public repositories only in isolation.** A runner on your Mac refuses a public repository:
  a pull request from a fork could otherwise run any code on your Mac as you. An isolated runner
  may take one, and Helmr warns you when the repository does not require your approval for
  workflows from all outside contributors.
- **Light on your Mac.** Helmr reacts to events instead of polling, and asks GitHub every five
  minutes while everything is healthy.

## Requirements

- macOS 14 or later on Apple silicon.
- Admin access to the repositories you want to run jobs for.
- For isolated runners, one engine: [Apple container](https://github.com/apple/container)
  (macOS 26 or later), [Docker Desktop](https://www.docker.com/products/docker-desktop/),
  [Colima](https://github.com/abiosoft/colima) or [Kiri](https://runkiri.com). Helmr starts it when a runner needs it.
- Either the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`, or a
  fine-grained personal access token with these permissions on those repositories:
  Administration (read and write), Actions (read) and Metadata (read).

## Install

With [Homebrew](https://brew.sh):

```sh
brew install --cask neelrocketbots/tap/helmr
```

Or download `Helmr-<version>.dmg` from the [Releases page](https://github.com/neelrocketbots/helmr/releases),
open it, and drag Helmr to Applications.

Each release lists its `SHA256SUMS`, and `gh attestation verify Helmr-<version>.dmg -R neelrocketbots/helmr`
checks that it was built by this repository's release workflow.

### Build from source

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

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

Helmr checks for a new version once a day and asks before installing it. To check now: Settings,
About, **Check for Updates**. Your runners keep taking jobs while Helmr updates.

Helmr keeps isolated runners where 0.7.0 and earlier do not look. If you go back to one of
those versions, it does not show them, and it finds them again when you update.

Versions before 0.3 don't update themselves: quit Helmr from Settings, About, and install the
new dmg over it.

## First run

Helmr opens the setup window on its first launch. Afterwards, use the plus in the menu bar
panel to add another runner.

For an isolated runner, setup starts the engine if it is not running, then builds the runner's
image and shows each step. The first build takes a few minutes.

Then point a workflow at your Mac, using the label Helmr shows when setup finishes:

```yaml
jobs:
  build:
    runs-on: [self-hosted, your-repo-name]
```

An isolated runner's line adds `Linux`: `runs-on: [self-hosted, Linux, your-repo-name]`.

## Where it keeps things

| What | Where |
|---|---|
| Runners | `~/.helmr/<owner>-<repo>/` |
| Downloaded runner releases | `~/.helmr/_cache/` |
| The runner ids Helmr issued for an isolated runner | `~/.helmr/<owner>-<repo>/issued-runner-ids.json` |
| Isolated runners' images | In the engine, as `helmr-runner:<version>-<hash>`. Built from a folder in `~/.helmr/_image/`, deleted after the build. |
| Isolated runners' container output | `~/Library/Logs/actions.runner.<owner>-<repo>.<name>/container.log`, and the container before in `container.previous.log` |
| Launch agents, for runners on this Mac | `~/Library/LaunchAgents/actions.runner.<owner>-<repo>.<name>.plist` |
| What those launch agents start | `Helmr.app/Contents/MacOS/helmr-launcher`, which starts the runner's `runsvc.sh`. Signed with Helmr, so Login Items lists the runners under Helmr. Used when Helmr is in `/Applications` or `~/Applications`; elsewhere they start `runsvc.sh` directly. |
| Service logs | `~/Library/Logs/actions.runner.<owner>-<repo>.<name>/` |
| A runner's `_work` folder | Inside the runner's folder. When a runner's `_work` folder passes the size set in Settings (20 GB unless you change it), Helmr empties it between jobs. |
| History | `~/Library/Application Support/Helmr/history.json` |
| A pasted token | Your login keychain. Never in a file or in settings. |

Helmr only touches runners it set up itself. A runner you installed with `svc.sh` keeps
running untouched; setup refuses to reuse its service name.

Every 6 hours Helmr asks GitHub for the latest runner release for Linux, and builds a new image
when there is one. The waiting container keeps its image; the next one uses the new image. Helmr
deletes a `helmr-runner` image once no runner and no container uses it.

## Removing a runner or Helmr

Remove a runner with the trash icon on its page in the panel. Helmr stops it, removes its
registration from GitHub and, if you choose, deletes its folder. For an isolated runner it also
stops and deletes its containers, even one running a job, deletes the image if no other runner
uses it, and deletes its logs along with its folder.

To remove Helmr, remove each runner first, then quit Helmr from Settings, About, and delete
the app. Quitting Helmr, or deleting it, does not remove your runners. A runner on this Mac
keeps running from its launch agent. An isolated runner's waiting container stays and can take
one more job; no new container starts until Helmr runs again. What stays behind, if you want it
gone: `~/.helmr/`, `~/Library/Application Support/Helmr/`, the runners' folders in
`~/Library/Logs/`, `defaults delete app.helmr.Helmr`, the `app.helmr.token` Keychain item
if you pasted a token, and, in your container engine, images named `helmr-runner` and containers
whose names start with `helmr-`.

## Contributing

See [DEVELOPMENT.md](DEVELOPMENT.md) for building, running the tests and making a release.

## Security

To report a vulnerability, see [SECURITY.md](SECURITY.md). Please do not open a public issue.

## License

Helmr is released under the [MIT License](LICENSE).

Helmr downloads and runs GitHub's [actions/runner](https://github.com/actions/runner), which is
also MIT licensed and is not distributed with Helmr. GitHub and GitHub Actions are trademarks of
GitHub, Inc.; Helmr is not affiliated with or endorsed by GitHub.
