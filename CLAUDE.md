# CLAUDE.md — Zirbe (excelano/zirbe-ios)

Project guidance for Zirbe. This repo is public and MIT-licensed; keep this file
to project facts. (On the maintainer's machine, higher-level CLAUDE.md files add
personal working style and writing standards; they are not part of this repo.)

## What Zirbe is

An open-source iOS/iPadOS email client that looks like Messages but keeps real
email semantics: a thread is a conversation, the subject is its title, and
messages render as chat bubbles. It follows excelano/zirbe-desktop, the primary
Zirbe app, cloned beside this repo at `../zirbe-desktop`: a feature, and any
rule both apps follow, is settled there first. zirbe-desktop's
`CONVERSATIONS.md` (https://github.com/excelano/zirbe-desktop/blob/main/CONVERSATIONS.md)
defines what a conversation is for both apps; read it before changing
threading, reactions or the kinds notification rules match, and change it with
them. The roadmap is kept outside this repository,
and git history is the changelog. Don't restate shipped work here.

## Tech stack

- Swift / SwiftUI, current Xcode and Swift toolchain.
- The app uses an Xcode synchronized folder: drop a new `.swift` file into
  `Zirbe/Zirbe/` and it's picked up automatically — no `.pbxproj` editing.
- Local Swift packages live under `Packages/`.

## Architecture

Four layers, each depending only on the ones below:

- **App target** (`Zirbe/Zirbe/`) — SwiftUI views.
- **ZirbeCore** (`Packages/ZirbeCore/`) — the domain layer: the GRDB-backed
  `MailStore`, the `@Observable @MainActor InboxModel`, and `SyncService`. No UIKit,
  no transport. Unit-testable; run `swift test` here. `SyncService` and
  `InboxModel` take injected transports (`IMAPTransport`, `SMTPTransport` from
  ZirbeMail), and the test target's `FakeMailServer` and `FakeMailSender` run
  the whole sync and send path with no server.
- **ZirbeMail** (`Packages/ZirbeMail/`) — a thin adapter over Cocoanetics/SwiftMail
  for IMAP/SMTP. The only place that talks to a server.
- **ZirbeTrust** (`Packages/ZirbeTrust/`) — the trust rules of zirbe-desktop's
  `TRUST.md` (sender and link warnings, look-alike letters, public suffixes,
  list titles, the attachment groups of `Attachments.swift`, the image policy
  of `Images.swift`, the guided setup's review of held mail in
  `SetupReview.swift`, the junk filter of `JunkText.swift` and
  `JunkFilter.swift`, the designed-mail rule of `Design.swift`, and the tracker rule of `Trackers.swift` with the MD5
  and SHA-256 of `Digest.swift`) as pure Swift that imports nothing, not even
  Foundation, below ZirbeCore. It runs `swift test` on Linux as well as on the
  Mac. Its tables in `Sources/ZirbeTrust/Generated/` and its test cases in
  `Tests/ZirbeTrustTests/Fixtures/vectors.json` are written by zirbe-desktop's
  parity example (`cargo run --example parity -p zirbe-store -- tables <dir>`
  and `-- vectors <file>`), never edited by hand; the commit that brings them in
  names the zirbe-desktop commit they came from. Any desktop change to a trust
  table or rule is brought in before the next TestFlight. Trust text is
  normalized, lowercased and classified with those tables, and hosts are turned
  into ASCII by UTS 46 with them (`IDNAData.swift`), never with Foundation's,
  whose Unicode data lags the desktop's. Web addresses are read by
  `WebAddress`, a port of the desktop's `url` crate parser, never by
  Foundation's `URL` or `URLComponents`, which follow RFC 3986 rather than
  the WHATWG parser the desktop uses. Each case family in the JSON has a
  runner or is listed as pending in `VectorTests.swift`, and every field in
  every case of a run family is checked, named as an input, or named as checked
  later. `PublicSuffixes.swift` is written by `scripts/gen-public-suffixes` from
  `Data/public_suffix_list.dat`, pinned to the upstream commit that matches the
  snapshot in the desktop's `psl` crate; its rules are looked up in the form the
  list writes them and in ASCII, as the crate does.

Attachments are judged in ZirbeCore and the app as well. `AttachmentVerdicts.swift`
keeps each attachment's group, raised once its downloaded bytes are read,
`AttachmentPage.swift` prepares an attached web page for Zirbe's own view,
and `AttachmentCache.swift` keeps downloaded files per account and part. In the
app, `AttachmentPanel.swift` holds the panel a program opens and the sheet an
attached web page opens in, and a risky file gets its warning in
`QuickLookPreview.swift`, an alert before it is shared or saved to Files, which
also turns off the preview's drag interactions.

Email content parsing (HTML → text, quote folding, signatures, inline images) is
not done in this repo. It comes from the shared package `excelano/klartext`
(`Klartext` for content, `KlartextUI` for the force-light HTML view). See the
boundary rule below.

## Privacy posture (non-negotiable)

No backend, no third-party SDK, no telemetry. The only network destinations are
the user's own IMAP and SMTP servers, for a Microsoft account Microsoft's OAuth
endpoints (`OAuth.swift`, our own code, no vendor SDK), and the hosts of a
message's pictures that the image policy allows (`Images.swift`). The one
other download is Apple's on-device speech model, which iOS fetches from Apple
for transcription (`Transcriber.swift`).
Credentials and tokens are device-bound in the Keychain and never iCloud-synced.
Remote images in HTML mail load only as the Images setting, image senders,
image sites or Show Images allow, and images the tracker rule catches are left
out. Bcc is transport-only (it reaches the SMTP envelope, never a stored
header). Introducing any server, analytics, external destination, or credential
sync is a hard stop — pause and confirm.

## Klartext boundary

Zirbe consumes Klartext/KlartextUI but does not own them. Never edit the Klartext
package from this repo. Request changes by opening an issue on `excelano/klartext`,
written as an API spec. Transport stays here; content parsing stays there.

## Conventions

- Swift files authored with AI assistance carry a two-line header:
  `// Author: David M. Anderson` / `// Built with AI assistance (Claude, Anthropic)`.
- SourceKit "No such module" warnings in the editor are reindex noise; the real
  check is `xcremote test Packages/ZirbeCore`, `xcremote test Packages/ZirbeMail`,
  `xcremote test Packages/ZirbeTrust` and `xcremote build`, run from this box
  against the Mac's simulator.
- The Mac has Xcode 26 and releases are built with Xcode 27 on a hosted runner,
  so code can pass here and fail there. Before releasing a change that uses a
  new SDK or a new import, build it on the runner, which uploads nothing:
  `gh workflow run ios.yml -R excelano/build -f repo=excelano/zirbe-ios
  -f ref=<sha> -f version=<x>-test -f bundle_id=com.excelano.zirbe
  -f project=Zirbe/Zirbe.xcodeproj -f scheme=Zirbe`. Add `-f catalyst=true`
  for the Mac app in place of the iPhone one.
- The app icons (light, dark, tinted) are drawn in `Zirbe/Icon/AppIcon.svg`,
  `AppIcon-dark.svg` and `AppIcon-tinted.svg`; change one there and render it into
  `Zirbe/Zirbe/Assets.xcassets/AppIcon.appiconset/` with
  `rsvg-convert -w 1024 -h 1024 <svg> | magick - -alpha off -strip PNG24:<png>`.

## Releases

The apps in `excelano/shipping`, run from this directory; `RELEASING.md` says what the repository holds for them.
