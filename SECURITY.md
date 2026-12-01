# Security

## Reporting a vulnerability

Please report vulnerabilities privately, through GitHub's
[private vulnerability reporting](https://github.com/neelrocketbots/helmr/security/advisories/new)
(the repository's Security tab, "Report a vulnerability"). Do not open a public issue or pull
request for a vulnerability.

Include what you found, how to reproduce it, and what an attacker could do with it. You will
get a reply within a week. Once a fix is released, the advisory is published, crediting you
unless you prefer otherwise.

## Supported versions

Only the latest release gets security fixes. Update by installing the newest release (see
"Updating" in the README).

## Scope

In scope, for example:

- Helmr leaking a GitHub token: into a file, a log, a process's command line, or settings.
- Helmr registering or running a runner for a public repository, or for a repository you did
  not choose.
- Helmr stopping, changing or removing a runner or launch agent it did not set up.
- Anything in this repository's workflows that lets a pull request reach secrets or write
  access.

Out of scope:

- What a workflow does on your runner once it runs: a self-hosted runner runs your
  repository's jobs as you, by design. That is why Helmr only allows private repositories.
- Vulnerabilities in GitHub's [actions/runner](https://github.com/actions/runner) itself;
  report those to GitHub.
- The first-open warning from macOS: releases are signed ad hoc and not notarized, as the
  README explains.
