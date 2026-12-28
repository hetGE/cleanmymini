# Privacy

CleanMyMini has no account, no analytics, no crash reporter and no tracking. Everything it knows
stays on your Mac. This page lists all of it.

## What it keeps on your Mac

In the app's preferences (`~/Library/Preferences/com.hetge.CleanMyMini.plist`):

- your settings (thresholds, schedule, which cleaners are on, their options, your own cleaners and
  the folders or commands they use, the Mac shown in the menu bar, where the app shows up);
- whether the welcome was closed, the last version that ran (for "What's new");
- the update check's own notes: when it last checked, the last answer from GitHub (to ask "anything
  new?" cheaply), and versions you skipped or postponed;
- the size and position of the Cleaning log window.

In `~/Library/Application Support/CleanMyMini/`:

- `history.jsonl`: the last 500 cleans (when, what started them, what each cleaner freed);
- `totals.json`: running totals of what was freed;
- `trend.json`: the free space about once an hour, kept for 90 days, for the chart in the panel;
- `logs/`: the last output of each cleaner (it can contain file and folder names from your home
  folder, as the tools print them);
- `control/control.sock`: the socket the `cleanmymini` command talks to, only while the app runs,
  reachable only by your user.

Also, only while it is needed: during a Mole run the app adds `~/.Trash` and your keep list to
Mole's `~/.config/mole/whitelist` and removes exactly those lines afterwards. If you install the
command line tool, a link named `cleanmymini` in `/usr/local/bin` or `~/.local/bin`. Messages go to
the system log (`log stream --predicate 'subsystem BEGINSWITH "com.hetge.CleanMyMini"'`), and
notifications are local.

Nothing of this leaves the Mac. Uninstalling: see the README.

## The only network request

The update check: at launch and about once a day (Settings › Updates › Check for updates
automatically, on by default; you can turn it off), the app asks GitHub for the latest release of
this repository:

    GET https://api.github.com/repos/hetGE/cleanmymini/releases/latest

with the headers `User-Agent: CleanMyMini/<version>`, `Accept`, `X-GitHub-Api-Version`,
`Accept-Language: en` and, after the first answer, `If-None-Match`. It sends no cookies and no
identifier. GitHub sees your IP address, as it does for any web request
([GitHub's privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement)).

Only when you click **Update** does the app download that release's zip and checksum from GitHub's
release downloads. Nothing else in the app uses the network.

## The tools it runs

The cleaners run tools that are already on your Mac (Mole, Homebrew, Docker, OrbStack, pnpm, Xcode's
`simctl`) and commands you write yourself. Homebrew is run with automatic updates turned off. What
those tools do on their own is up to them; see their own privacy notes.
