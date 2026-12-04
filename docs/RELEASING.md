# Releases and automatic updates

Kite updates itself in-app with [Sparkle](https://sparkle-project.org). Each GitHub release carries
`Kite-<version>.dmg` (for first-time installs), `Kite-<version>.zip` (for in-app updates), and
`appcast.xml`. Installed copies check `releases/latest/download/appcast.xml` automatically every
hour, download newer versions in the background, and show a **Restart to Update** pill in the
sidebar (or install on quit / via **Kite ▸ Check for Updates…** / **Settings ▸ Updates**).

Every update is signed with an EdDSA key. The app carries the public half (`SPARKLE_PUBLIC_KEY`
in `project.yml`) and refuses any update the private half didn't sign.

## Publishing an update (recommended — fast local release)

Commit and push your changes to `main`, then run:

```sh
scripts/release.sh 0.2.0
# or with custom notes shown inside Sparkle's update dialog:
scripts/release.sh 0.2.0 --notes "Faster tab switching, Arc bookmark import, and in-app updates."
```

This builds `Kite.app` in Release (`arm64`, with local H.264 CEF), signs it with `"Embark Local Dev"`,
creates `Kite-<version>.zip` and `Kite-<version>.dmg`, signs the zip with your Sparkle EdDSA key,
writes `appcast.xml`, and publishes the GitHub Release in ~1 minute.

## Publishing via GitHub Actions

Alternatively, push a version tag or trigger **Release** from the GitHub Actions tab:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

If a release for that tag was already published locally with `scripts/release.sh`, the workflow
detects it and skips cleanly.

## One-time setup (already done for this repo)

On a new signing Mac with `gh` signed in:

```sh
scripts/sign-local.sh path/to/Kite.app   # only if never run on this Mac
scripts/setup-updates.sh
git commit -am "Add the update public key" && git push
```

| Secret | What it is |
| --- | --- |
| `SPARKLE_PRIVATE_KEY` | Private EdDSA key that signs each update |
| `EMBARK_SIGNING_P12` | The "Embark Local Dev" code signing identity, base64 |
| `EMBARK_SIGNING_P12_PASSWORD` | Password for that identity file |

Back up the private key (Keychain Access, item "Private key for signing Sparkle updates",
account `dev.embark.browser`). If it is lost, installed copies can't accept new updates.

## Signing, notarization, Gatekeeper and what users see

`scripts/sign-local.sh` automatically signs Kite with **`Developer ID Application` (Team `4TK5PNR392`)**,
Hardened Runtime, and Apple secure timestamps when present in the login keychain (falling back to a
local self-signed identity for contributors without a Developer ID):

- **Zero Keychain re-prompts across updates:** macOS trusts Apple Developer ID certificates on every
  Mac, so Keychain **"Always Allow"** persists automatically across every Sparkle update.
- **Notarization (optional, removes first-launch Gatekeeper warning):** Store your Apple notarytool
  credentials once:
  ```sh
  xcrun notarytool store-credentials kite-notary --apple-id <your-apple-id> --team-id 4TK5PNR392
  ```
  After that, `scripts/release.sh` automatically notarizes and staples both `Kite.app` and `Kite-<version>.dmg`.
- **Private iCloud container provisioning (optional):** Kite syncs immediately via iCloud Drive
  (`iCloud Drive/Kite`). To upgrade to the hidden private container (`iCloud.com.chiranjeebhub.kite`),
  sign into your Apple Account in **Xcode ▸ Settings ▸ Accounts** once and export a **Direct Distribution**
  archive so Xcode caches `Mac Team Direct Provisioning Profile: com.chiranjeebhub.kite`; `scripts/sign-local.sh`
  will then embed it automatically on every release.
