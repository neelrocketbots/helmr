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

- Helmr leaking a GitHub token or a runner's just-in-time configuration: into a file, a log, the
  command line of a process on this Mac, settings, or a container's environment beyond the one
  job it is for.
- Helmr registering or running a runner on this Mac for a public repository, or any runner for
  a repository you did not choose.
- An isolated runner's container getting at your files, your Keychain, Helmr's token or another
  job's files. Helmr mounts nothing from your Mac into it and passes it only the configuration
  for one job.
- Helmr stopping, changing or removing a runner, launch agent, container or image it did not
  set up.
- Anything in this repository's workflows that lets a pull request reach secrets or write
  access.

Out of scope:

- What a workflow does on a runner on this Mac once it runs: a self-hosted runner runs your
  repository's jobs as you, by design. That is why a runner on this Mac refuses public
  repositories.
- Escapes from the container engine's own isolation; report those to Apple, Docker or the
  Colima project.
- What a job does with your network or the internet: an isolated runner's containers can reach
  both.
- Vulnerabilities in GitHub's [actions/runner](https://github.com/actions/runner) itself;
  report those to GitHub.
