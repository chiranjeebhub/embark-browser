<p align="center"><img src="brand/embark-icon-1024.png" width="160" alt="Embark icon"></p>

# Embark

An open-source, Arc-style browser for macOS, built natively in Swift with Liquid Glass and
powered by Chromium.

- **Spaces:** each space has its own tint, its own favorites, its own tabs and its own
  profile, so work and personal logins never mix.
- **Vertical tabs** in a sidebar that sits on the window's tint, not in a separate box.
- **Command bar** (⌘T): switch tabs, open favorites or pages from history, run actions, or
  go to any address or search.
- **Split view** (⌘⇧=): two tabs side by side.
- **Fast:** tabs stay live for instant switching, idle tabs sleep to save memory.
- **Reader mode** (⇧⌘R): articles alone, in your choice of theme, font and size, and read
  aloud. Uses Mozilla's [Readability](https://github.com/mozilla/readability) (Apache 2.0).
- **Translate:** pages in other languages translate on your Mac with Apple's Translation;
  nothing is sent to a server.
- **Share** pages with AirDrop, Messages, Mail and the rest of the macOS share menu.

> Status: early. The UI runs on WebKit while the Chromium engine is brought up.
> See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Build

Requires macOS 26 and Xcode 26.

```sh
brew install xcodegen
xcodegen generate
open Embark.xcodeproj
```

That builds the `Embark` scheme, which uses WebKit and needs no downloads. To build with
Chromium, run `scripts/fetch-cef.sh` first, then build the `EmbarkChromium` scheme. See
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#chromium-via-cef). The prebuilt CEF can't play
H.264/MP4 video; `scripts/build-cef.sh` builds Chromium with it, see [docs/CODECS.md](docs/CODECS.md).

### Running the Chromium build day to day

Browse with a Release build (`xcodebuild -scheme EmbarkChromium -configuration Release build`).
Debug builds run Swift and SwiftUI unoptimized and feel noticeably slower.

Xcode signs local builds ad hoc, so every rebuild looks like a new app to macOS and it asks
again for the keychain item that encrypts cookies and saved passwords ("Embark Safe Storage").
To keep the same identity across rebuilds, sign the built app with a local self-signed
identity before running or installing it:

```sh
scripts/sign-local.sh path/to/Embark.app
```

The first run creates an "Embark Local Dev" identity in its own keychain under
`~/Library/Application Support/Embark/Signing` (not your login keychain). Click
"Always Allow" once after that; later rebuilds signed the same way are remembered. CI
doesn't sign and isn't affected.

With an Apple developer team, sign with it instead to turn on Chromium's Touch ID passkeys
(saved in Embark and unlocked with your fingerprint). They need a keychain group, which macOS
only allows for apps signed by a team with a provisioning profile:

```sh
EMBARK_TEAM=<team id> scripts/sign-team.sh path/to/Embark.app
```

It uses the newest macOS profile Xcode has made for the team that includes this Mac; the
script says how to make one if there is none. Releases are still signed with the self-signed
identity, so an automatic update replaces a team-signed copy and turns Touch ID passkeys off
again until you re-sign.

### Releases and updates

Releases are built by GitHub Actions and installed copies update themselves with Sparkle. See
[docs/RELEASING.md](docs/RELEASING.md) for the one-time setup and how to publish a release.

### Tests

```sh
xcodebuild test -project Embark.xcodeproj -scheme EmbarkTests -destination 'platform=macOS'
```

## Shortcuts

| Action | Shortcut |
| --- | --- |
| Command bar / new tab | ⌘T or ⌘L |
| New window / private window | ⌘N / ⇧⌘N |
| Close tab / reopen closed tab | ⌘W / ⇧⌘T |
| Next / previous tab | ⌃Tab / ⌃⇧Tab |
| Tab 1 to 8 / last tab | ⌘1 … ⌘8 / ⌘9 |
| Find / next / previous | ⌘F / ⌘G / ⇧⌘G |
| History | ⌘Y |
| Copy URL | ⇧⌘C |
| Zoom in / out / actual size | ⌘= / ⌘- / ⌘0 |
| Stop loading | ⌘. |
| Print | ⌘P |
| Developer tools | ⌥⌘I |
| Reader mode | ⇧⌘R |
| New folder | ⌥⌘N |
| Back / forward / reload | ⌘[ / ⌘] / ⌘R |
| Add to favorites | ⌘D |
| New split (pick the new pane in the command bar) | ⌃⇧= |
| Previous / next pane | ⌃⇧[ / ⌃⇧] |
| Toggle sidebar | ⌘B or ⌘S |
| Next / previous space | ⌘⌥→ / ⌘⌥← |
| Jump to space 1 to 9 | ⌃1 … ⌃9 |

## Contributing

Pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) and the
[Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately, as described in
[SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).

Space icons are from [Phosphor Icons](https://phosphoricons.com) (MIT, see
[Embark/Resources/PhosphorIcons-LICENSE.txt](Embark/Resources/PhosphorIcons-LICENSE.txt)).
