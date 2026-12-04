<p align="center"><img src="brand/kite-icon-1024.png" width="160" alt="Kite icon"></p>

<h1 align="center">Kite</h1>

<p align="center">An open-source, Arc-style browser for macOS, built natively in Swift with Liquid Glass and powered by Chromium.</p>

<p align="center"><a href="https://github.com/chiranjeebhub/kite/releases/latest"><b>Download the latest release</b></a> · macOS 26 or later · Apple silicon</p>

---

## What it does

**Spaces and tabs**
- **Spaces:** each one has its own theme (colors, light or dark), icon, favorites, tabs and
  profile, so work and personal logins never mix. Swipe with two fingers to switch.
- **Vertical tabs** in a sidebar on the window's tint: favorites on top, pinned tabs in folders,
  today's tabs below. Move a tab, note or folder to another space with **Move to**.
- **Peek:** a link on a favorite that leads to another site opens in a card over the page; close
  it, or keep it as a tab. (Settings can open these as tabs instead.)
- **Split view** (⌃⇧=): up to four tabs side by side.
- **Command bar** (⌘T): switch tabs, open favorites, history or any address, and run commands.
- **Little windows:** links from other apps open in a small window you can glance at, close, or
  move into a space with ⌘O.

**Notes**
- Notes live with your tabs, and the Library's **Notes** works like a notes app: the list on the
  left, the note on the right. Pin the ones you need most.
- Notes are Markdown shown as formatted text. Type **/** for headings, lists, to-dos, quotes, code,
  dividers, bold, italic, links and more.
- **Quick Note** (⌃⇧N or File ▸ New Quick Note): a small floating note for jotting something down
  without leaving the page.

**Speed and memory**
- Pages stay live across tab and space switches. Pinned tabs and favorites load in the background
  after launch and are never put to sleep, as in Arc; today's tabs sleep after 30 minutes unseen,
  sooner when the Mac is short of memory.

**Sync, privacy and more**
- **iCloud Sync:** spaces, themes, favorites, folders, bookmarks and notes, across your Macs.
- **Reader mode** (⇧⌘R) with themes, fonts and read aloud, using Mozilla's
  [Readability](https://github.com/mozilla/readability) (Apache 2.0).
- **Translate** pages on your Mac with Apple's Translation; nothing is sent to a server.
- **Passwords and autofill** in your Mac's Keychain, ad and tracker blocking, bookmark import from
  Arc, Chrome, Brave, Edge and Safari.
- **Updates** install themselves. They're signed, notarized by Apple, and usually download as a
  small delta of what changed rather than the whole app.

## Install

Download `Kite-<version>.dmg` from the [latest release](https://github.com/chiranjeebhub/kite/releases/latest)
and drag Kite to Applications. Releases are signed with a Developer ID and notarized, so it opens
without warnings. After that, Kite keeps itself up to date (**Kite ▸ Check for Updates…**).

## Build

Requires macOS 26 and Xcode 26.

```sh
brew install xcodegen
xcodegen generate
open Embark.xcodeproj
```

The project still carries its original name, Embark. The `Embark` scheme uses WebKit and needs no
downloads. For the Chromium engine that releases ship, run `scripts/fetch-cef.sh` first, then build
the `EmbarkChromium` scheme; see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#chromium-via-cef). The
prebuilt CEF can't play H.264/MP4 video; `scripts/build-cef.sh` builds Chromium with it, see
[docs/CODECS.md](docs/CODECS.md).

For everyday use, browse with a Release build: Debug builds run Swift unoptimized and feel slower.
`scripts/sign-local.sh path/to/Kite.app` signs a local build with a stable identity (your Developer
ID if you have one, otherwise a self-signed "Embark Local Dev"), so macOS doesn't ask for the
keychain item that encrypts cookies and passwords after every rebuild.

### Tests

```sh
xcodebuild test -project Embark.xcodeproj -scheme EmbarkTests -destination 'platform=macOS'
```

### Releases

```sh
scripts/release.sh 0.3.4 --notes "What's new, shown in the update dialog."
```

This builds Kite, signs it with your Developer ID and Hardened Runtime, notarizes and staples the
app and the disk image (once `xcrun notarytool store-credentials kite-notary` is set up), makes delta
updates from the last three releases, signs everything with your Sparkle key, writes the appcast and
publishes the GitHub release. Installed copies pick it up within the hour. See
[docs/RELEASING.md](docs/RELEASING.md) for the one-time setup and the GitHub Actions alternative.

### Passkeys

Kite can send passkey requests to macOS's own passkey sheet (iCloud Keychain, a phone nearby, or a
security key). macOS allows that only with Apple's
[web browser passkey entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential),
which the team's Account Holder requests for the app ID `com.chiranjeebhub.kite`. Once granted, build
a provisioning profile with it and sign with `scripts/sign-team.sh`. Until then, passkeys work
through a phone or security key.

## Shortcuts

Every shortcut can be changed in **Settings ▸ Shortcuts**.

| Action | Shortcut |
| --- | --- |
| Command bar / new tab | ⌘T |
| Open location | ⌘L |
| New window / private window | ⌘N / ⇧⌘N |
| Close tab / reopen closed tab | ⌘W / ⇧⌘T |
| Next / previous tab | ⌥⌘↓ / ⌥⌘↑ |
| New note / Quick Note | ⌃N / ⌃⇧N |
| New folder | ⌥⌘N |
| Add to favorites | ⌘D |
| Library / downloads / history | ⇧⌘L / ⇧⌘J / ⌘Y |
| Next / previous space | ⌥⌘→ / ⌥⌘← |
| Toggle sidebar | ⌘B |
| New split / previous / next pane | ⌃⇧= / ⌃⇧[ / ⌃⇧] |
| Back / forward / reload / stop | ⌘[ / ⌘] / ⌘R / ⌘. |
| Find / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Zoom in / out / actual size | ⌘= / ⌘- / ⌘0 |
| Reader mode | ⇧⌘R |
| Capture | ⇧⌘2 |
| Copy URL / as Markdown link | ⇧⌘C / ⌥⇧⌘C |
| Clear today's tabs | ⇧⌘K |
| Developer tools | ⌥⌘I |

## Contributing

Pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) and the
[Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately, as described in
[SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).

Space icons are from [Lucide](https://lucide.dev) (ISC, see
[Embark/Resources/LucideIcons-LICENSE.txt](Embark/Resources/LucideIcons-LICENSE.txt)).
