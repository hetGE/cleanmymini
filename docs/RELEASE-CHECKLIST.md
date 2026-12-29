# Going public: checklist

The one ordered list for turning the private repository into the public 1.0. Nothing here is
automated on purpose: each step is a decision or changes something that cannot be undone. Do them in
this order; the history rewrite in particular must come **before** the repository is made public.

Placeholders: `<you>` is the GitHub account that owns the repository (`hetGE`), `<work>` a scratch
folder outside the repository.

## 1. Decide first

- [ ] **Licence.** `LICENSE` says "all rights reserved, source visible". Choose an open-source licence
      (MIT, or GPL-3.0 like Mole) before opening, or keep it on purpose. Update `LICENSE`, the README's
      Licence section and `Texts.copyright` together.
- [ ] **Author name and email in the commits.** Every commit carries the author's name and email
      address, and they become public with the history. This is a privacy decision: keep them, or
      replace them (for example with GitHub's `<id>+<login>@users.noreply.github.com` address) in the
      same rewrite as step 2, so the commit hashes change only once. To see what is there:
      `git log --all --format='%an <%ae>%n%cn <%ce>' | sort -u`.
- [ ] **Releases already published.** `gh release list --repo <you>/cleanmymini` lists them (0.1.0 to
      1.0.0). They stay; step 2 moves their tags.
- [ ] **The v0.1.0 to v0.9.0 releases.** Their notes are pre-release text (0.x history, "until the
      releases are public"): delete them (`gh release delete v0.X.0 --repo <you>/cleanmymini`, keeping
      or deleting the tags too) or keep them on purpose, before the repository is public.

## 2. Rewrite the history (before the repository is public)

The first app icon was Apple's own Mac mini artwork, read from the system's `CoreTypes.bundle` by an
early `tools/make-icon.swift` and checked in as `Resources/AppIcon.icns`. It must not be in a public
history. What is affected (checked with `git log --all --find-object=<blob>`):

| Commits | `Resources/AppIcon.icns` | `tools/make-icon.swift` |
|---|---|---|
| `ee1cfd8` (adds both), `ab3bc88`, `7302120`, `c6cdc54`, `03392a2` | blob `efafcf41c24292e3aac926ad83c612ac1996fd68`, Apple's artwork, about 1 MB | blob `9ed30695a3f62f9faac04055bd04d622b6b1ed34`, copies the system icon |
| `2413e06` | the same `efafcf41…` | blob `406d7a9a42611bc34da6b1f27dd50eb94e325770`, still reads the system icon |
| `fe1dba4` and later | the original drawing (`5065f0a9…`, then newer) | the original drawing tool (`88faaef4…`, then newer) |

The tool blobs hold no artwork, but they read Apple's, and the README of those commits says the icon
is Apple's; removing them keeps the public history free of both. No image in `docs/images/` predates
`fe1dba4`, and the first release (0.1.0) was built after it; still, unzip the 0.1.0 asset and look
at its icon before opening (`gh release download v0.1.0 --repo <you>/cleanmymini --dir <work>/v010`).

**Warning.** The rewrite changes the hash of `ee1cfd8` and of **every commit after it**, that is the
whole history from the second day on. Every tag `v0.1.0` … `v1.0.0` then points at a new commit,
every existing clone and fork is out of date, and links to old commit hashes stop working. The
release assets themselves (zips and checksums) do not change, so installed copies keep updating.

Strip exactly those three blobs (the later icon and tool stay as they are), on a mirror clone, never
on the only copy:

```
brew install git-filter-repo
cd <work>
git clone --mirror git@github.com:<you>/cleanmymini.git cleanmymini-rewrite.git
cd cleanmymini-rewrite.git
cat > ../apple-artwork-blobs.txt <<'EOF'
efafcf41c24292e3aac926ad83c612ac1996fd68
9ed30695a3f62f9faac04055bd04d622b6b1ed34
406d7a9a42611bc34da6b1f27dd50eb94e325770
EOF
# Add  --mailmap ../mailmap  to the same command if you decided to change the author identity:
# one line per address, "New Name <new@address> <old@address>".
git filter-repo --strip-blobs-with-ids ../apple-artwork-blobs.txt
```

(If filter-repo refuses because the clone does not look fresh, clone again rather than adding
`--force`.)

The commits from `ee1cfd8` to `2413e06` then have no app icon (`tools/build-app.sh` stops without
one); that is expected, they are only history. Check the result before pushing:

```
git cat-file -e efafcf41c24292e3aac926ad83c612ac1996fd68 && echo "STILL THERE" || echo gone
git log --all --format=%h -- Resources/AppIcon.icns      # only the rewritten fe1dba4 and later
git log --all --format='%an <%ae>' | sort -u              # the identity you decided on
git tag -l                                                # v0.1.0 … v1.0.0, moved to the new commits
git show --stat v1.0.0 | head -5                          # the same tree as before (compare with the old clone)
```

`git filter-repo` moves every tag to its rewritten commit by itself and removes the `origin` remote
so nothing is pushed by accident. Push the branches and tags back, replacing what is there (not
`--mirror`: GitHub refuses pushes to its own `refs/pull/*`):

```
git remote add origin git@github.com:<you>/cleanmymini.git
git push --force origin 'refs/heads/*:refs/heads/*' 'refs/tags/*:refs/tags/*'
```

Then the releases: each GitHub release is tied to its tag **name**, so it now points at the moved
tag, with its notes and assets unchanged. Check every one:

```
for t in $(git tag -l 'v*'); do gh release view "$t" --repo <you>/cleanmymini --json tagName,isDraft,targetCommitish; done
```

A release that turned into a draft (its tag was missing for a moment) is fixed with
`gh release edit <tag> --repo <you>/cleanmymini --tag <tag> --draft=false`. A tag that did not move
(it is missing from the mirror) is moved by hand:
`git tag -f <tag> <new commit> && git push --force origin <tag>`.

GitHub can keep the old commits reachable by their hashes for a while (cached views, pull request
references). Ask GitHub Support to remove cached views and run garbage collection on the repository
("removing sensitive data"), and wait for their answer before step 4. Finally, re-clone every working
copy (this Mac's included): an old clone pushed again would bring the artwork back.

```
mv <working copy> <working copy>-before-rewrite     # keep it until you are sure, then delete it
git clone git@github.com:<you>/cleanmymini.git <working copy>
```

Uncommitted changes in the old copy are carried over by hand (copy the files), never by pulling.

## 3. Test on other Macs

With the newest release zip (`gh release download v1.0.0 --repo <you>/cleanmymini`, or a copy passed
on by hand while the repository is private). Every version so far has run on one Apple silicon Mac
mini with macOS 27 only.

| Mac | macOS | Check |
|---|---|---|
| A MacBook (Apple silicon) | 15 | install, welcome, the menu bar icon shows a MacBook, root helper approval in Login Items, a preview, a real clean of something small, Show app in all three ways, battery: no noticeable drain overnight |
| An iMac or Mac Studio | 14 | the same; Settings on a smaller display; larger text sizes in System Settings › Accessibility › Display |
| An Intel Mac (the build is universal since 0.9) | 14 | it opens without Rosetta; the root helper registers; Homebrew in `/usr/local`; the Apple AI cleaner shows nothing to do |
| A second user account on any Mac | any | two users at once: each has its own control socket and settings; the root helper serves the app of either |

1.1 additions, on a Mac with System Integrity Protection ON (this development Mac has it off):

- Apple AI data: Settings › Apple AI Data shows the "macOS protects these on this Mac" note; the
  preview shows one line for the model bundles and the estimate leaves them out; a real clean's log
  ends with one line per reason, never one line per bundle.
- The root helper re-registers by itself after updating from 1.0.0 (protocol 3 → 4): Settings ›
  Permissions shows the helper as on within a minute, without turning it off and on.
- System leftovers: a preview lists every system folder with counts (root helper on), the first real
  clean's log shows what each folder freed and what macOS protected; `log show` and Console still
  work afterwards; with "Also trim the system log archives" on, only older entries are gone.
- The Dock icon appears while the welcome, Settings or the Cleaning log is open in Menu bar only
  mode, and goes when the last of them closes.

On each: `cleanmymini status` before and after, the Cleaning log of every step, VoiceOver through
the welcome and Settings, and the update offer from the previous version (step 5).

## 4. Open the doors

- [ ] Private vulnerability reporting on:
      `gh api -X PUT repos/<you>/cleanmymini/private-vulnerability-reporting`
      (or repository Settings › Code security › Private vulnerability reporting).
- [ ] Visibility, only after step 2 is pushed and checked:
      `gh repo edit <you>/cleanmymini --visibility public --accept-visibility-change-consequences`
- [ ] README: the Status section and Known limitations already read as public (1.0 build 11); check
      they are still true once steps 5 and 6 work.

## 5. Check the update path against the public API

The app asks `https://api.github.com/repos/<you>/cleanmymini/releases/latest` without signing in;
while the repository was private that answered 404 and the app quietly found nothing.

```
curl -s https://api.github.com/repos/<you>/cleanmymini/releases/latest | grep '"tag_name"'   # "v1.0.0"
```

Then on a Mac with 0.9.0 (or 0.8.0) installed in `/Applications`: Settings › Updates › Check Now
offers 1.0; Update downloads, checks and installs it, the app restarts, the welcome opens (not
"What's new": from 1.0 build 11 that shows only for updates from 1.0 or later), and the root helper still answers (`cleanmymini status`). If 1.0.0 is not released yet, do
that first with `tools/release.sh --publish` (it also writes the cask's version and checksum).

## 6. Homebrew

`packaging/homebrew/cleanmymini.rb` matches the latest release (release.sh rewrites it).

- [ ] Your own tap works on day one:
      `gh repo create <you>/homebrew-tap --public`, copy the cask to `Casks/cleanmymini.rb` in it,
      push, then `brew install --cask <you>/tap/cleanmymini` on a clean Mac.
- [ ] Homebrew's main cask repository wants a notable project (stars, forks), so later: in a fork
      of `Homebrew/homebrew-cask`, add it as `Casks/c/cleanmymini.rb`, run
      `brew audit --cask --new cleanmymini` and `brew style --fix Casks/c/cleanmymini.rb`, install it
      with `brew install --cask ./Casks/c/cleanmymini.rb`, then `brew uninstall --zap --cask cleanmymini`
      and check nothing is left (`~/Library/Application Support/CleanMyMini`, the preferences, the
      `cleanmymini` link, the root helper in Login Items). Then open the pull request.
- [ ] README: replace "There is no Homebrew cask yet" (Install) and the Homebrew line in Known
      limitations with the install line.

## 7. After

- [ ] Landing page on the hetGE site: the four animated Macs (`docs/images/icon-*.gif`), one
      screenshot, the download link to the latest release, and the brew line once it works.
- [ ] Watch the first issues for a week; keep a 1.0.1 ready.
