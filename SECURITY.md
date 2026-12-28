# Security

CleanMyMini deletes files and can install a helper that runs as root, so security reports are very
welcome.

## Reporting a vulnerability

Please report it privately through GitHub: on the repository page open **Security › Report a
vulnerability** (a private security advisory). Do not open a public issue for it.

Helpful to include:

- the version (Settings › About, or `cleanmymini status`) and your macOS version;
- what an attacker needs (a local user? another app? a crafted file or recipe?) and what they gain;
- steps to reproduce, ideally with a dry run (`--dry-run`, see docs/DEVELOPMENT.md) rather than on
  real data.

You will get an answer in the advisory. Fixes ship as a normal release, which the app's update check
offers; the advisory is published once a fixed version is out.

## What is in scope

- anything that makes the app, its root helper or a custom cleaner delete outside what it shows;
- the root helper (`CleanMyMiniDaemon`): it accepts only the signed app and a fixed list of paths;
- the control socket and the `cleanmymini` command;
- the updater: it installs only a release signed with the developer's Developer ID and notarised by
  Apple;
- recipes (`.cleanmymini-recipe`) imported from someone else.

Mole, Homebrew, Docker, OrbStack and the other tools the app runs are separate projects: please
report their issues to them.
