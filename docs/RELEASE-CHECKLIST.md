# Going public: checklist

Everything to do, in order, to turn the private repository into the public 1.0. Nothing here is
automated on purpose: each step is a decision or changes something that cannot be undone.

## 1. History without Apple's artwork

The first app icon was Apple's own Mac mini artwork, read from the system's `CoreTypes.bundle` by an
early `tools/make-icon.swift` and checked in as `Resources/AppIcon.icns`. It must not be in a public
history. `git log --all -- Resources/AppIcon.icns` shows exactly two commits:

| Commit | Date | What it holds |
|---|---|---|
| `ee1cfd8` "App icon, permissions window, popover footer with settings and quit" | 2026-12-27 | adds `Resources/AppIcon.icns` with Apple's artwork (blob `efafcf41c2…`, about 1 MB), and the first `tools/make-icon.swift`, which copies the system icon |
| `fe1dba4` "Original app icon artwork in light and dark, for every Mac" | 2026-12-28 | replaces it with the original drawing (blob `5065f0a93b…`) |

Affected, therefore: `Resources/AppIcon.icns` in every commit from `ee1cfd8` up to the parent of
`fe1dba4` (`ab3bc88`, `7302120`, `c6cdc54`, `03392a2`, `2413e06`), and `tools/make-icon.swift` in
`ee1cfd8` and `2413e06` (code that reads the system icon; it contains no artwork itself, and the
README of those commits says the icon is Apple's). No image in `docs/images/` and no release zip
predates `fe1dba4` (the first README images came in `db875dd`, the first release, 0.1.0, was built
after it), but check the 0.1.0 assets' icon anyway before the repository opens.

Suggested rewrite (on a fresh clone, never on the only copy):

```
git clone --mirror git@github.com:hetGE/cleanmymini.git cleanmymini-rewrite.git
cd cleanmymini-rewrite.git
git filter-repo --invert-paths --path Resources/AppIcon.icns --refs ee1cfd8^..fe1dba4^   # or BFG with the blob id
# then put fe1dba4's original icon back where the build needs it, or accept that those commits
# build without an icon (tools/build-app.sh stops without one)
```

Then verify: `git log --all --format=%h -- Resources/AppIcon.icns` lists only commits from `fe1dba4` on,
and `git cat-file -e efafcf41c2` fails. Every commit hash from `ee1cfd8` on changes: tags `v0.1.0` …
`v0.9.0` must be moved to the rewritten commits, and the GitHub releases re-pointed to them (their
assets stay). Force-push, and re-clone every working copy (this Mac's included).

Also decide: the commits carry the author's name and email; keep them, or rewrite them with
`--mailmap` in the same pass.

## 2. Licence and files

- [ ] `LICENSE` says "all rights reserved, source visible". Choose an open-source licence instead
      (MIT, or GPL like Mole) before opening, or keep it as is on purpose.
- [ ] `PRIVACY.md`, `SECURITY.md`, issue and pull request templates are in place. Turn on private
      vulnerability reporting: repository Settings › Code security › Private vulnerability reporting.
- [ ] README: no claims that only work once public (the Homebrew line says "coming with the public
      release").

## 3. Test on other Macs (with the 0.9 build from GitHub)

| Mac | macOS | Check |
|---|---|---|
| A MacBook (Apple silicon) | 15 | install, welcome, menu bar icon shows a MacBook, root helper approval in Login Items, a preview, a real clean of something small, Show app in all three ways, battery: no noticeable drain overnight |
| An iMac or Mac Studio | 14 | the same; Settings on a smaller display; larger text sizes in System Settings › Accessibility › Display |
| An Intel Mac (the build is universal since 0.9) | 14 | it opens without Rosetta; the root helper registers; Homebrew in `/usr/local`; Apple AI cleaner shows nothing to do |
| A second user account on any Mac | any | two users at once: each has its own control socket and settings; the root helper serves the app of either |

On each: `cleanmymini status` before and after, the Cleaning log of every step, and the update offer
from the previous version (install 0.8, let it update itself to the newest release).

## 4. Open the doors

- [ ] Repository Settings › Change visibility › Public (after the history rewrite).
- [ ] The update check now gets real answers: on a Mac with the previous version, Settings › Updates ›
      Check Now offers the newest release; Update installs it, restarts, and shows What's new.
- [ ] `tools/release.sh --publish` for 1.0.0 (it also rewrites the cask's version and checksum).
- [ ] Homebrew: copy `packaging/homebrew/cleanmymini.rb` into a fork of `Homebrew/homebrew-cask` as
      `Casks/c/cleanmymini.rb`, run `brew audit --cask --new cleanmymini` and `brew style`, install
      it with `brew install --cask ./cleanmymini.rb` on a clean Mac, then `brew uninstall --zap` and
      check nothing is left (`~/Library/Application Support/CleanMyMini`, the preferences, the
      `cleanmymini` link, the root helper in Login Items). Open the pull request. Homebrew wants a
      notable project (stars, forks); a tap of your own (`hetGE/homebrew-tap`) works on day one.
- [ ] Landing page on the hetGE site: the four animated Macs (`docs/images/icon-*.gif`), one
      screenshot, the download link to the latest release, and the brew line once it works.
- [ ] Watch the first issues for a week; keep a 1.0.1 ready.
