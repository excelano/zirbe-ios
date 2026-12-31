# Zirbe

An open-source email client for iPhone and iPad that looks and feels like a
texting app, while keeping real email underneath. Standards-only, no backend.
On iPad the conversation list sits beside the open conversation. It follows
[zirbe-desktop](https://github.com/excelano/zirbe-desktop), the Linux desktop
app, which is the primary Zirbe app.

https://excelano.com/zirbe/ is the product page for every platform.

To try new versions before release, [join the TestFlight beta](https://testflight.apple.com/join/JH8HjMG3).

## The name

*Zirbe* is German for the Swiss stone pine, the pine of the Alps. The name
continues a lineage of text-mode mail clients that runs **Elm → Pine → Alpine**,
and lands on another pine.

## What it is

A conversation in Zirbe is an email **thread**, not a person, shown like a
named group chat: the **subject is the title**, the people on the thread are
the members, and each message is one bubble in time order.
[CONVERSATIONS.md](https://github.com/excelano/zirbe-desktop/blob/main/CONVERSATIONS.md) defines how messages are grouped, when a
private reply starts a conversation of its own, and how reactions travel.
Starting a new conversation requires naming it, and that name is the subject.

## Attachments

Zirbe sorts every attachment by what it is, and who sent it makes no
difference. A program (an installer, a script, a shortcut, or an archive that
holds one) never opens, is never shared to another app and is never saved to
Files; its chip is marked, and tapping it says what the file is. A risky file,
such as a document that can run macros, an archive or an attached email, shows
a preview, and a warning names the risk before Share or Save to Files. A web
page opens in Zirbe, never in a browser, with its links checked and its
pictures loaded by the same rules as its message's. A saved web archive
(`.mht`) opens only in the desktop app. An ordinary file opens as any file
does. A name that hides its type, such as `invoice.pdf.exe`, is judged by what
the file is. The rules are in zirbe-desktop's
[TRUST.md](https://github.com/excelano/zirbe-desktop/blob/main/TRUST.md).

## Setup

After the first sign-in, a short setup shows how Zirbe presents senders and links, then offers to review the mail on the device and suggest people you know, organizations that write often, and likely spam. Nothing is sent anywhere, and nothing changes until you finish. Settings runs it again. The rules are in zirbe-desktop's [TRUST.md](https://github.com/excelano/zirbe-desktop/blob/main/TRUST.md#guided-setup).

## Junk

A filter on the device, trained on the junk folders and inboxes of your accounts and on what you mark Junk or Not Junk, marks a stranger's conversation Likely junk and keeps it quiet: no notification and no badge count. The rules are in zirbe-desktop's [TRUST.md](https://github.com/excelano/zirbe-desktop/blob/main/TRUST.md#junk).

## Images

A message is shown as text, and Web View, which you open per message or set as
the way HTML email opens, draws its HTML as the sender laid it out. Pictures
the sender embedded in the message always show. Pictures it links to on the web
load by the Images setting in Settings: Never, From Known Senders (the default)
or Always. Loading them can tell the sender you opened the message and roughly
where you are. Show Images loads one message's pictures, and Hide Images stops
them. The Always menu beside Show Images, or in the bottom bar of an attached
web page (Always Show Images to VoiceOver), loads pictures from one sender,
from anyone at their domain, or from a site in every message; those choices
hold under Never too, and the Image senders and Image sites lists in People and
Sites keep them to take back. Zirbe leaves out images it recognizes as trackers
and says how many it left out; tapping the count says what they are: "Images
that only report that you opened the message, such as a 1-pixel image or one
that contains your address." A tracker of normal size on the sender's own
domain with no address in it is not caught. The rules are in zirbe-desktop's
[TRUST.md](https://github.com/excelano/zirbe-desktop/blob/main/TRUST.md#images).

## Principles

Apple Messages is the aesthetic muse, never a clone. I implement only what the
email RFCs define (5321 SMTP, 5322 message format, 2045/2046/2047 MIME) and
nothing that isn't email: no video or voice calls, no shared notes, tasks, or
team workspaces. There is no backend, no third-party SDK and no telemetry.
Credentials and tokens are kept in the Keychain, device-bound, never synced off
the device that obtained them. The only network destinations are the user's own
IMAP and SMTP servers, Microsoft's sign-in service for a Microsoft account, and
the hosts of a message's pictures when they are allowed to load.
[PRIVACY.md](PRIVACY.md) states this in full, and [SECURITY.md](SECURITY.md)
says what the app can reach and what it keeps.

## How it is built

The mail engine is [Cocoanetics/SwiftMail](https://github.com/Cocoanetics/SwiftMail),
a mature actor-based async IMAP and SMTP client, consumed through a thin adapter
in `Packages/ZirbeMail` (a `MailEngine` actor returning Zirbe-owned value types,
so the engine stays swappable). Email content parsing (HTML to text, quote
folding, signatures, inline images) comes from the shared
[Klartext](https://github.com/excelano/klartext) package.

## Building

Open `Zirbe/Zirbe.xcodeproj` in Xcode to build and run the app. The domain and
mail layers are Swift packages under `Packages/`, each with its own test suite,
run with `swift test` in the package's folder on a Mac. ZirbeCore's tests
drive the sync and send paths against an in-memory IMAP server and SMTP sender,
so no account or network is needed.

> [!WARNING]
> Do NOT submit Zirbe, or a copy of it under another name, to the App Store. Apple's
> App Review Guideline 4.3 treats copies of other apps as spam, and a 4.3
> finding can flag the developer account that submitted it, so that every app
> the account sends afterwards is flagged too. Build it for your own devices and keep
> it there.

## License

MIT. See [LICENSE](LICENSE).
