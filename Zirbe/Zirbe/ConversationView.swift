// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// A conversation as a stack of time-ordered bubbles, the user's own messages on
// the trailing side and everyone else's on the leading side, the way a group
// chat reads. The subject is the title. Bodies load on first open and are then
// served from the store, so a second open needs no network. A tappable header
// shows who a reply reaches, subtle lines mark who joined or left, and a bottom
// bar sends a reply-all back into the thread.

import SwiftUI
import UIKit
import ZirbeCore
import ZirbeTrust
import KlartextUI

/// The timestamp peek: how far the message stack slides left to reveal each
/// bubble's send time at the trailing edge.
enum TimestampPeek {
    static let width: CGFloat = 64
}

/// The live peek offset: 0 at rest, negative while the stack is dragged left.
/// Held by reference and read only by `PeekShift` and `PeekReveal`, so a drag
/// frame redraws those leaves and not the conversation or its bubbles.
@Observable
final class PeekDrag {
    var offset: CGFloat = 0
}

private struct PeekShift: ViewModifier {
    let peek: PeekDrag

    func body(content: Content) -> some View {
        content.offset(x: peek.offset)
    }
}

/// A bubble row sliding under the peek, with its send time fading in behind it
/// at the trailing edge when `time` is set.
private struct PeekReveal<Content: View>: View {
    let peek: PeekDrag
    let time: Date?
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .trailing) {
            if let time {
                Text(time, format: .dateTime.hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 8)
                    .opacity(Double(min(-peek.offset, TimestampPeek.width) / TimestampPeek.width))
            }
            content.offset(x: peek.offset)
        }
    }
}

struct ConversationView: View {
    let model: InboxModel
    let summary: ThreadSummary
    /// Whether the top bar leads with a back button: true when the conversation
    /// was pushed, false beside the list in the split view.
    var showsBack = false
    /// Leaves the conversation: pops the push stack, or empties the split view's
    /// detail column.
    let onClose: () -> Void

    // Keep the bubbles and reply field together on wide Mac displays without
    // narrowing the scroll surface or the HTML viewer.
    private var readingWidth: CGFloat? {
        let process = ProcessInfo.processInfo
        return process.isMacCatalystApp || process.isiOSAppOnMac ? 820 : nil
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var thread: ZirbeCore.Thread?
    /// The user's just-added reactions still inside their undo window. The badge
    /// shows at once; the queue sends each one after the window unless it is
    /// undone, and flushes them all when the view leaves. See `ReactionQueue`.
    @State private var reactions = ReactionQueue(undoWindow: ReactionPalette.undoWindow)
    /// The flagged state shown in the top bar. Seeded from the inbox summary for
    /// an instant read, refined once the thread loads, and toggled optimistically.
    @State private var isFlagged = false
    /// The conversation's notification override, seeded from the summary like `isFlagged`.
    @State private var alert = ConversationAlert.default
    @Environment(TrustListsStore.self) private var trustLists
    @Environment(TrustCenter.self) private var trust
    @State private var isLoading = true
    @State private var isFetchingBodies = false
    /// Whether the find-in-conversation panel is up. The panel overlays the
    /// (still-mounted) chat, so closing it and scrolling to a hit is instant.
    @State private var isSearching = false
    /// A message to scroll to (a tapped search result); consumed and cleared by
    /// the chat's scroll reader.
    @State private var scrollTarget: String?
    @State private var heldPosition: StackPosition?
    @State private var holdsPosition = true
    /// A message to briefly emphasize after a jump, so the eye finds where it
    /// landed; cleared on its own after a moment.
    @State private var flashedMessage: String?
    /// The reply bar's draft: text, staged files, and the message a swipe aimed
    /// it at. Send takes it out in one step; see `ReplyComposer`.
    @State private var draft = ReplyDraft()
    /// A one-shot request to focus the reply bar, consumed by the bar.
    @State private var focusReply = false
    @State private var peek = PeekDrag()
    // Derived from `thread` once per change and cached, so a render doesn't
    // rebuild them.
    @State private var stack: [StackedMessage] = []
    @State private var participantDeltas: [String: ParticipantChange.Delta] = [:]
    @State private var reactionsByTarget: [String: [Reaction]] = [:]
    /// Attendees' answers to a meeting, grouped under the bubble each followed.
    @State private var inviteResponses = InviteResponse.Placement()
    @State private var cards: [String: MeetingCard] = [:]
    @State private var answerDetails: [String: String] = [:]
    @State private var isSending = false
    /// Unread bubbles that have come into view, collected for a moment so a
    /// scroll marks them read in one round trip.
    @State private var seenBubbles: [Message] = []
    @State private var seenTask: Task<Void, Never>?
    @AppStorage(SettingsKeys.undoSendSeconds) private var undoSendSeconds = 0
    /// A reply waiting out the undo delay, and the task that sends it when the
    /// delay ends. Undo cancels the task and puts the reply back in the bar.
    @State private var heldReply: (taken: ReplyComposer<StagedAttachment>, until: Date, thread: ZirbeCore.Thread)?
    @State private var heldReplyTask: Task<Void, Never>?
    @State private var removedAddresses: Set<String> = []
    @State private var showRecipients = false
    /// Presents the move-destination picker for this conversation.
    @State private var isMoving = false
    /// The sender awaiting block confirmation, set when "Block Sender" is chosen
    /// from the menu and cleared when the dialog resolves.
    @State private var pendingBlock: Participant?
    /// The unsubscribe request awaiting confirmation, set when "Unsubscribe" is chosen.
    @State private var pendingUnsubscribe: Unsubscribe?
    @State private var pendingLink: LinkPanelRequest?
    @State private var attachmentPage: AttachmentPageRequest?
    @State private var followedDemoLink = false
    @Environment(\.openURL) private var openURL
    /// The message the user chose to forward, presenting the forward composer;
    /// nil when no forward is in progress.
    @State private var forwardingMessage: Message?
    /// The message currently shown as its HTML web view, taking over the whole
    /// conversation tray; nil when the tray shows the normal chat of bubbles.
    @State private var activeWeb: ActiveWeb?
    @State private var senderPanel: SenderPanelRequest?
    /// When set, an HTML email opens straight in its Web View instead of the text
    /// bubble (the user opted out of the text-first default in Settings).
    @AppStorage(SettingsKeys.openHTMLInWebView) private var openHTMLInWebView = false
    @AppStorage(SettingsKeys.images) private var imagesFrom = ImagesFrom.knownSenders
    @AppStorage(SettingsKeys.linksAsAddresses) private var linksAsAddresses = false
    @State private var refusedPage = false
    @State private var openedDemoPage = false

    /// A message switched to its web view: which message, the fetched body (HTML
    /// plus inline images), and the image button pressed. Replaces the chat
    /// tray while set. The message id keys the web view's identity so SwiftUI
    /// rebuilds it (a fresh `cid:` handler) when a different message opens, per
    /// EmailHTMLView's contract.
    private struct ActiveWeb {
        var messageID: String
        var body: WebViewBody
        var pressed: ImagesPressed = .neither
        var seen = SeenImages()
        var pageCodes: [String] = []
    }

    var body: some View {
        VStack(spacing: 0) {
            // A custom top bar in place of the system navigation bar, so the
            // subject can read on two left-justified lines (the inline bar is
            // fixed-height, centered, and single-line). Trash closes the
            // conversation optimistically and moves on the server in the background; a failed
            // move (server-first) just leaves the conversation in the inbox.
            ConversationTopBar(
                title: subjectTitle,
                isFlagged: isFlagged,
                onToggleFlag: {
                    isFlagged.toggle()
                    Task { await model.markFlagged(threadID: summary.id, flagged: isFlagged) }
                },
                onBack: showsBack ? onClose : nil,
                onTrash: {
                    onClose()
                    Task { await model.trash(summary) }
                },
                onArchive: {
                    onClose()
                    Task { await model.archive(summary) }
                },
                onJunk: {
                    onClose()
                    Task { await model.junk(summary) }
                },
                onMove: { isMoving = true },
                // Find works over the chat of bubbles, so leave any open Web View
                // first; the tapped result lands on a bubble.
                onFind: { activeWeb = nil; isSearching = true },
                blockSenderLabel: blockableSender?.shown(in: trust),
                onBlock: { pendingBlock = blockableSender },
                alert: alert,
                onSetAlert: { newAlert in
                    alert = newAlert
                    Task { await model.setAlert(threadID: summary.id, alert: newAlert) }
                },
                notifyLabel: blockableSender?.shown(in: trust),
                notifiesAboutSender: blockableSender.map { trustLists.lists.isFavorite($0.address) } ?? false,
                notifyRefusal: blockableSender.flatMap(favoriteRefusal),
                notifyWaits: thread == nil && trust.judged(summary) == nil,
                onToggleNotifyAboutSender: {
                    guard let address = blockableSender?.address else { return }
                    if trustLists.lists.isFavoriteEntry(address) {
                        trustLists.lists.unfavor(address)
                    } else {
                        try? trustLists.lists.favor(address)
                    }
                },
                onUnsubscribe: unsubscribeOffer.map { offer in { unsubscribe(offer.request, from: offer.messageID) } }
            )
            .frame(maxWidth: readingWidth)
            Divider()
            if let thread {
                if !isSearching {
                    RecipientHeader(
                        to: activeTo(in: thread),
                        cc: activeCc(in: thread),
                        isNoteToSelf: thread.isNoteToSelf(as: model.account)
                    ) { showRecipients = true }
                    .frame(maxWidth: readingWidth)
                    Divider()
                }
                // The chat stays mounted under the search panel so closing Find
                // and scrolling to a tapped result is instant, with no rebuild.
                ZStack {
                    if let active = activeWeb {
                        webTray(active)
                    } else {
                        conversation(thread)
                    }
                    if isSearching {
                        ConversationSearchPanel(
                            rows: stack,
                            onCancel: { isSearching = false },
                            onJump: { jump(to: $0) }
                        )
                    }
                }
                if let held = heldReply {
                    Divider()
                    HStack {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = max(1, Int(held.until.timeIntervalSince(context.date).rounded(.up)))
                            Text("Sending in \(left)s")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Undo", action: undoHeldReply)
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .frame(maxWidth: readingWidth)
                }
                if !isSearching {
                    Divider()
                    ReplyArea(
                        draft: draft,
                        isSending: isSending,
                        focusRequest: $focusReply,
                        onClearTarget: { dismissKeyboard() },
                        onSend: { send(into: thread) }
                    )
                    .frame(maxWidth: readingWidth)
                }
            } else if isLoading {
                ProgressView("Loading…").frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Couldn't load this conversation",
                    systemImage: "exclamationmark.triangle",
                    description: Text(model.errorMessage ?? "Try again.")
                )
            }
        }
        .background(Color.zirbeCanvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showRecipients) {
            if let thread {
                let (to, cc) = ReplyBuilder.replyAllRecipients(to: thread, as: model.account, names: trust.trust)
                RecipientsView(to: to, cc: cc, removedAddresses: $removedAddresses)
            }
        }
        .sheet(item: $forwardingMessage) { message in
            if let thread {
                ForwardView(model: model, message: message, thread: thread)
            }
        }
        .sheet(item: $senderPanel) { request in
            SenderPanel(request: request)
        }
        .sheet(item: $pendingLink) { request in
            LinkPanel(request: request)
        }
        .sheet(item: $attachmentPage) { page in
            AttachmentPageSheet(
                page: page,
                marks: marks(for: page.messageID),
                images: { pressed in
                    trust.imagePolicy(imagesFrom, messageID: page.messageID, in: thread, account: model.account, pressed: pressed)
                },
                offers: { policy, hosts in
                    ImageOffer.offers(lists: trust.lists.lists, policy: policy, sender: nil, warnings: nil, hosts: hosts)
                },
                allow: { trust.lists.allow($0) }
            ) { href, text in
                linkRequest(href, text: text, inMessage: page.messageID)
            }
        }
        .environment(\.openAttachmentPage) { attachmentPage = $0 }
        .sheet(isPresented: $isMoving) {
            MailboxesView(
                model: model,
                mode: .move(threadIDs: [summary.id]),
                onMoved: onClose
            )
        }
        .alert(
            "Not Sent",
            isPresented: Binding(get: { model.sendRefusal != nil }, set: { if !$0 { model.sendRefusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.sendRefusal ?? "")
        }
        .alert("Shown as Text", isPresented: $refusedPage) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Zirbe couldn't read this email's page well enough to mark its links, so it stays in Chat View.")
        }
        .confirmationDialog(
            "Unsubscribe?",
            isPresented: Binding(get: { pendingUnsubscribe != nil }, set: { if !$0 { pendingUnsubscribe = nil } }),
            titleVisibility: .visible,
            presenting: pendingUnsubscribe
        ) { request in
            if case let .mail(to, subject, body) = request {
                Button("Send Request") {
                    Task { _ = await model.sendNew(to: [Participant(address: to)], subject: subject, body: body) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            if case let .mail(to, _, _) = request {
                Text("Sends an unsubscribe request to \(to) from your account, like any message.")
            }
        }
        .confirmationDialog(
            pendingBlock.map { "Block \($0.shown(in: trust))?" } ?? "Block Sender?",
            isPresented: Binding(get: { pendingBlock != nil }, set: { if !$0 { pendingBlock = nil } }),
            titleVisibility: .visible,
            presenting: pendingBlock
        ) { sender in
            Button("Block Sender", role: .destructive) {
                onClose()
                Task { await model.block(address: sender.address) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Their mail moves to Junk and future mail is kept out. Unblock anytime in Settings.")
        }
        .task {
            // The queue owns the undo timing; the view owns the send, so a
            // committed reaction refreshes the thread and its badge goes from
            // tentative to sent.
            reactions.onCommit = { emoji, messageID in
                await commitReaction(emoji, to: messageID)
            }
            isFlagged = summary.isFlagged
            alert = summary.alert
            let cached = await model.cachedConversation(id: summary.id)
            // With the HTML-in-Web-View preference on, the conversation opens
            // straight into the web view, so the bubbles wait for it rather than flash.
            let latest = cached?.conversationMessages.last
            let mayOpenInWebView = openHTMLInWebView && (latest?.hasHTML == true || latest?.bodyText == nil)
            if let cached, !mayOpenInWebView {
                isFetchingBodies = true
                setThread(cached)
                heldPosition = MessageStack.openingPosition(of: stack)
                isLoading = false
            }
            let loaded = await model.conversation(id: summary.id) ?? cached
            if mayOpenInWebView, let loaded { await prepareInitialWebView(loaded) }
            setThread(loaded)
            if heldPosition == nil { heldPosition = MessageStack.openingPosition(of: stack) }
            isFetchingBodies = false
            isLoading = false
            if let loaded {
                isFlagged = loaded.isFlagged
                await model.markSeen(loaded.messagesSeenOnOpening)
            }
        }
        // A pending reaction's undo window is a courtesy, not a way to silently
        // drop it: leaving the conversation or backgrounding the app sends any
        // that are still waiting, so the only way to cancel one is an explicit
        // undo while it's on screen.
        .onAppear { draft = ReplyDraft.kept(for: summary.key) }
        .onDisappear {
            reactions.flush()
            sendHeldReplyNow()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                reactions.flush()
                sendHeldReplyNow()
            }
        }
    }

    /// Close the find panel and jump the chat to the tapped message, flashing it
    /// briefly so the eye finds where it landed.
    private func jump(to messageID: String) {
        holdsPosition = false
        isSearching = false
        flashedMessage = messageID
        scrollTarget = messageID
    }

    private var subjectTitle: String {
        ConversationDefaults.displayTitle(
            subject: summary.subject,
            participants: summary.participants,
            account: model.account.trustAccount,
            names: trust.trust
        )
    }

    /// With the "open HTML in Web View" preference on, fetch the newest message's
    /// HTML and set it as the active web view BEFORE the conversation is revealed,
    /// so it opens straight into the web view with no flash of the text bubbles.
    /// Falls through to the chat of bubbles when the preference is off, the newest
    /// message isn't HTML, or the fetch fails. The tray's "Chat View" button still
    /// returns to the bubbles, so this is only the starting view, not a one-way
    /// door. Images load per the image preference.
    private func prepareInitialWebView(_ thread: ZirbeCore.Thread) async {
        guard openHTMLInWebView, let latest = thread.latestHTMLMessage else { return }
        if let body = await model.htmlBody(for: latest.id) {
            activeWeb = ActiveWeb(messageID: latest.id, body: body)
        }
    }

    /// Set the thread and refresh the cached render inputs in the same step, the
    /// single funnel for every thread change (load, send, retry, reaction). The
    /// render reads the caches instead of rebuilding the message filter, the
    /// participant deltas, and the reactions map, so it stays cheap while the peek
    /// offset animates. Updating them alongside `thread` keeps them in step with no
    /// stale frame.
    private func setThread(_ newValue: ZirbeCore.Thread?) {
        thread = newValue
        guard let newValue else {
            stack = []
            participantDeltas = [:]
            reactionsByTarget = [:]
            inviteResponses = InviteResponse.Placement()
            cards = [:]
            answerDetails = [:]
            return
        }
        let messages = [newValue.context].compactMap { $0 } + newValue.conversationMessages
        stack = MessageStack.rows(messages, ownedBy: model.account.trustAccount)
        if DemoMode.senderPanel != nil, senderPanel == nil, let row = stack.first(where: { !$0.isOwn }), let from = row.message.from {
            senderPanel = SenderPanelRequest(
                messageID: row.id,
                accountID: model.account.id,
                from: from,
                own: row.isOwn,
                answeredIn: row.id == newValue.context?.id ? newValue.id : nil
            )
        }
        #if DEBUG
        if let address = DemoMode.linkPanel, !followedDemoLink, let row = stack.first(where: { !$0.isOwn }) {
            followedDemoLink = true
            if DemoMode.linkPanelUnjudged,
               let link = trust.linkSource(messageID: row.id, in: newValue, accountID: model.account.id).marks.judge(href: address, text: "") {
                pendingLink = LinkPanelRequest(link: link, origin: .message(warnings: nil), sender: row.message.from?.address)
            } else {
                follow(address, inMessage: row.id)
            }
        }
        if DemoMode.tapsJoin, !followedDemoLink, let row = stack.first(where: { $0.message.invite?.joinURL != nil }),
           let url = row.message.invite?.joinURL {
            followedDemoLink = true
            Task {
                while trust.warnings(messageID: row.id, accountID: model.account.id) == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                follow(url.absoluteString, inMessage: row.id, offered: true)
            }
        }
        if DemoMode.opensWebView, !openedDemoPage, let row = stack.first(where: { !$0.isOwn }) {
            openedDemoPage = true
            Task {
                if let body = await model.htmlBody(for: row.id) {
                    activeWeb = ActiveWeb(messageID: row.id, body: body)
                }
            }
        }
        if DemoMode.opensMarkedLinks, !openedDemoPage, let row = stack.first(where: { !$0.isOwn }) {
            openedDemoPage = true
            activeWeb = ActiveWeb(messageID: row.id, body: WebViewBody(html: DemoData.markedLinksPage))
        }
        let qrPage = DemoMode.qrPage
        if qrPage.opens, !openedDemoPage, let row = stack.first(where: { !$0.isOwn }) {
            openedDemoPage = true
            activeWeb = ActiveWeb(
                messageID: row.id,
                body: WebViewBody(html: DemoData.qrPage(remoteImage: qrPage.remoteImage)),
                pressed: qrPage.remoteImage != nil ? .show : .neither
            )
        }
        #endif
        // A mailing list's members change with every post, so its conversation
        // shows no notes of people joining or leaving.
        participantDeltas = newValue.mailingList != nil ? [:] : Dictionary(
            ParticipantChange.deltas(across: messages, excluding: model.account.trustAccount)
                .map { ($0.messageID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        reactionsByTarget = newValue.reactionsByTarget
        let cards = newValue.cards(account: model.account, draftsFolder: model.draftsFolder)
        self.cards = cards
        answerDetails = Dictionary(uniqueKeysWithValues: newValue.messages.compactMap { message in
            guard message.isInviteResponse, cards[message.id] != nil,
                  let body = message.bodyText?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty
            else { return nil }
            let visible = QuotedText.fold(body).visible
            return visible.isEmpty ? nil : (message.id, visible)
        })
        inviteResponses = InviteResponse.byPrecedingMessage(
            newValue.inviteResponses(cards: cards, account: model.account, names: trust.trust),
            visible: messages
        )
    }

    private func conversation(_ thread: ZirbeCore.Thread) -> some View {
        // Reactions are shown as badges on their target, not as bubbles, so the
        // stack, the run grouping, and the join/leave lines are all over the chat
        // messages alone. The whole layout comes from `stack` / `participantDeltas`
        // / `reactionsByTarget`, worked out once in `setThread`, so this render
        // stays cheap while the peek offset animates it every frame.
        let named = isGroup(thread)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(inviteResponses.alone) { response in
                        InviteResponseLine(response: response, details: answerDetails[response.messageID])
                            .padding(.top, 6)
                            .modifier(PeekShift(peek: peek))
                    }
                    ForEach(stack) { row in
                        VStack(spacing: 2) {
                            if let dayDate = row.daySeparator {
                                DaySeparatorView(date: dayDate)
                                    .padding(.vertical, 4)
                                    .modifier(PeekShift(peek: peek))
                            }
                            if let delta = participantDeltas[row.id] {
                                ParticipantChangeLine(delta: delta)
                                    .padding(.vertical, 8)
                                    .modifier(PeekShift(peek: peek))
                            }
                            let rowReactions = reactionsByTarget[row.message.messageID ?? ""] ?? []
                            let header = senderHeader(row, in: thread, named: named)
                            MessageBubble(
                                model: model,
                                message: row.message,
                                card: cards[row.message.id],
                                folded: row.folded,
                                isAwaitingBody: isFetchingBodies && row.message.bodyText == nil,
                                isOwn: row.isOwn,
                                hasTail: row.hasTail,
                                header: header.flatMap { header in
                                    row.showsAddress(warned: !header.banner.isEmpty, noted: !header.notes.isEmpty) ? header : nil
                                },
                                reactions: rowReactions,
                                pendingEmoji: reactions.pendingEmoji(for: row.message.messageID),
                                lockedEmoji: rowReactions.emoji(sentBy: model.account),
                                selfAddress: model.account.emailAddress,
                                isFlashed: flashedMessage == row.id,
                                peek: peek,
                                onReact: { emoji in react(emoji, to: row.message, in: thread) },
                                onUndoReaction: { row.message.messageID.map { reactions.undo($0) } },
                                onReply: { beginReply(to: row.message) },
                                imagesByDefault: row.message.hasHTML
                                    && trust.knownForImages(imagesFrom, messageID: row.id, in: thread, accountID: model.account.id),
                                onShowWeb: { body, showImages in
                                    activeWeb = ActiveWeb(messageID: row.id, body: body, pressed: showImages ? .show : .neither)
                                },
                                onForward: { forwardingMessage = row.message },
                                onRetry: { await retry(row.message, into: thread) },
                                onJoin: { follow($0.absoluteString, inMessage: row.id, offered: true) },
                                qrChip: { trust.linkSource(messageID: row.id, in: thread, accountID: model.account.id).marks.qrChip($0) },
                                onQRLink: { follow($0, inMessage: row.id) }
                            )
                            .padding(.top, row.needsRunSpacing ? 8 : 0)
                            if let responses = inviteResponses.underMessage[row.id] {
                                ForEach(responses) { response in
                                    InviteResponseLine(response: response, details: answerDetails[response.messageID])
                                        .padding(.top, 6)
                                        .modifier(PeekShift(peek: peek))
                                }
                            }
                        }
                        .onAppear { noteSeen(row.message, isOwn: row.isOwn) }
                    }
                }
                .padding()
                // Room for a reaction badge overhanging the newest bubble's top edge.
                .padding(.top, 6)
                .frame(maxWidth: readingWidth)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: heldPosition, initial: true) { _, position in
                scroll(proxy, to: position)
            }
            .onScrollGeometryChange(for: CGFloat.self, of: \.contentSize.height) { _, _ in
                if holdsPosition { scroll(proxy, to: heldPosition) }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { holdsPosition = false }
            }
            // A tapped search result scrolls its bubble to center; the flash it set
            // fades on its own shortly after.
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(target, anchor: .center)
                }
                scrollTarget = nil
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    if flashedMessage == target {
                        withAnimation { flashedMessage = nil }
                    }
                }
            }
            .simultaneousGesture(peekGesture)
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to position: StackPosition?) {
        switch position {
        case .top(let id): proxy.scrollTo(id, anchor: .top)
        case .bottom(let id): proxy.scrollTo(id, anchor: .bottom)
        case nil: break
        }
    }

    /// The timestamp-peek drag: a leftward, horizontal-dominant drag on the message
    /// stack slides every bubble left to reveal its send time, capped, and springs
    /// back on release. Simultaneous with the scroll so vertical scrolling still
    /// wins, and the opposite direction from the per-bubble reply swipe so the two
    /// never fight.
    private var peekGesture: some Gesture {
        DragGesture(minimumDistance: 15)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height),
                      value.translation.width < 0 else { return }
                peek.offset = max(value.translation.width, -TimestampPeek.width)
            }
            .onEnded { _ in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    peek.offset = 0
                }
            }
    }

    /// Add, change, or undo the user's reaction to a message. The badge updates at
    /// once; the queue emails it after the undo window. A reaction already sent
    /// is locked and ignored here.
    private func react(_ emoji: String, to message: Message, in thread: ZirbeCore.Thread) {
        guard let mid = message.messageID, !mid.isEmpty else { return }
        guard thread.myReaction(on: mid, as: model.account) == nil else { return }
        reactions.react(emoji, to: mid)
    }

    /// Send a reaction whose window has passed, then swap in the refreshed
    /// thread so the badge carries over from tentative to sent.
    private func commitReaction(_ emoji: String, to messageID: String) async {
        guard let thread else { return }
        if let refreshed = await model.sendReaction(emoji, to: messageID, in: thread) {
            holdsPosition = false
            setThread(refreshed)
        }
    }

    /// What goes above a message from someone else: its warnings, unless it is
    /// the post a private reply answers, then its address, then the notes. A
    /// message not yet judged shows neither warnings nor notes.
    private func senderHeader(_ row: StackedMessage, in thread: ZirbeCore.Thread, named: Bool) -> SenderHeader? {
        guard !row.isOwn else { return nil }
        let accountID = model.account.id
        let judged = trust.warnings(messageID: row.id, accountID: accountID)
        return SenderHeader(
            banner: row.id == thread.context?.id ? [] : judged ?? [],
            called: named ? called(row.message) : nil,
            address: row.shownAddress,
            notes: judged == nil ? [] : row.notes.notes(first: trust.isFirst(messageID: row.id, accountID: accountID) ?? false),
            open: row.message.from.map { from in
                {
                    senderPanel = SenderPanelRequest(
                        messageID: row.id,
                        accountID: accountID,
                        from: from,
                        own: row.isOwn,
                        answeredIn: row.id == thread.context?.id ? thread.id : nil
                    )
                }
            }
        )
    }

    private func called(_ message: Message) -> String? {
        if let organizer = MeetingCards.relayedOrganizer(of: message) {
            return "\(organizer.shown(in: trust)) via"
        }
        return message.from?.shownName(in: trust)
    }

    private func isGroup(_ thread: ZirbeCore.Thread) -> Bool {
        thread.mailingList != nil || thread.participants.filter { !model.account.owns($0.address) }.count > 1
    }

    /// The web view taking over the whole tray: a toggle bar across the top
    /// (switch back to the chat, show or hide images), the sender's header as
    /// above a bubble, and the message's HTML filling everything below.
    private func webTray(_ active: ActiveWeb) -> some View {
        let policy = imagePolicy(active)
        let allowing = policy.allows(images: active.seen.images)
        let offers = trust.imageOffers(messageID: active.messageID, in: thread, account: model.account, policy: policy, hosts: active.seen.hosts)
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 0) {
                    WebControlButton(title: "Chat View", systemImage: "text.alignleft", edge: .leading) {
                        activeWeb = nil
                    }
                    Divider().frame(height: 18)
                    WebControlButton(
                        title: allowing ? "Hide Images" : "Show Images",
                        systemImage: allowing ? "eye.slash" : "eye",
                        edge: .trailing
                    ) {
                        activeWeb?.pressed = ImagesPressed.toggled(policy, images: active.seen.images)
                    }
                    if !offers.isEmpty {
                        Divider().frame(height: 18)
                        ImageOffersMenu(offers: offers) { offer in
                            if trust.lists.allow(offer) {
                                activeWeb?.pressed = active.pressed.allowed(offer)
                            }
                        }
                    }
                }
                .foregroundStyle(.tint)
                TrackersLeftOut(count: active.seen.trackers)
                if active.seen.blocked {
                    ImagesBlocked()
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            if allowing, !active.pageCodes.isEmpty {
                pageCodeStrip(active)
                Divider()
            }
            if let thread, let row = stack.first(where: { $0.id == active.messageID }),
               let header = senderHeader(row, in: thread, named: false) {
                header
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                Divider()
            }
            if let message = attached(active.messageID), !message.attachments.isEmpty {
                webAttachmentRow(message)
                Divider()
            }
            MarkedEmailView(
                messageID: active.messageID,
                email: active.body,
                marks: marks(for: active.messageID),
                images: policy,
                onLink: { link in follow(link.url.absoluteString, text: link.text, inMessage: active.messageID) },
                onRefused: {
                    guard activeWeb?.messageID == active.messageID else { return }
                    activeWeb = nil
                    refusedPage = true
                },
                onPageCodes: { links in
                    if activeWeb?.messageID == active.messageID {
                        activeWeb?.pageCodes = links
                    }
                },
                onImages: { seen in
                    if activeWeb?.messageID == active.messageID, activeWeb?.seen != seen {
                        activeWeb?.seen = seen
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(active.messageID)
        }
    }

    private func pageCodeStrip(_ active: ActiveWeb) -> some View {
        let marks = marks(for: active.messageID)
        return VStack(alignment: .leading, spacing: 6) {
            Text("QR codes on this page")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    QRCodeChips(links: active.pageCodes, chip: marks.qrChip, hint: "A web address read from a QR code in a picture on this page") { link in
                        follow(link, inMessage: active.messageID)
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func marks(for messageID: String) -> LinkMarks {
        var marks = trust.linkSource(messageID: messageID, in: thread, accountID: model.account.id).marks
        marks.asAddresses = linksAsAddresses
        return marks
    }

    private func follow(_ href: String, text: String = "", inMessage messageID: String?, offered: Bool = false) {
        if let request = linkRequest(href, text: text, inMessage: messageID, offered: offered) {
            pendingLink = request
        }
    }

    private func linkRequest(_ href: String, text: String, inMessage messageID: String?, offered: Bool = false) -> LinkPanelRequest? {
        let trimmed = href.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("mailto:") {
            if let url = URL(string: trimmed) { openURL(url) }
            return nil
        }
        let source = trust.linkSource(messageID: messageID, in: thread, accountID: model.account.id)
        guard let link = source.marks.judge(href: href, text: text) else { return nil }
        let origin = offered ? source.origin.offeredOutsidePage : source.origin
        if LinkPanelButtons.opensAtOnce(link, from: origin) {
            if let url = URL(string: link.address) { openURL(url) }
            return nil
        }
        return LinkPanelRequest(link: link, origin: origin, sender: source.sender)
    }

    private func unsubscribe(_ request: Unsubscribe, from messageID: String) {
        if case let .web(url) = request {
            follow(url.absoluteString, inMessage: messageID, offered: true)
        } else {
            pendingUnsubscribe = request
        }
    }

    private func imagePolicy(_ active: ActiveWeb) -> ImagePolicy {
        trust.imagePolicy(imagesFrom, messageID: active.messageID, in: thread, account: model.account, pressed: active.pressed)
    }

    private func attached(_ messageID: String) -> Message? {
        stack.first { $0.id == messageID }?.message
    }

    private func webAttachmentRow(_ message: Message) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(message.attachments.indices, id: \.self) { index in
                    AttachmentChip(model: model, message: message, index: index, isOwn: false)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(Color.zirbeCanvas)
    }





    /// The reply-all recipients with the user's removals applied, for the header.
    private func activeTo(in thread: ZirbeCore.Thread) -> [Participant] {
        let (to, _) = ReplyBuilder.replyAllRecipients(to: thread, as: model.account, names: trust.trust)
        return to.filter { !removedAddresses.contains($0.address) }
    }

    private func activeCc(in thread: ZirbeCore.Thread) -> [Participant] {
        let (_, cc) = ReplyBuilder.replyAllRecipients(to: thread, as: model.account, names: trust.trust)
        return cc.filter { !removedAddresses.contains($0.address) }
    }

    /// How to leave the list this conversation's mail came through, from the
    /// newest message that offers a way.
    private var unsubscribeOffer: (request: Unsubscribe, messageID: String)? {
        thread?.messages.reversed().lazy.compactMap { message in
            Unsubscribe.request(from: message.unsubscribe).map { (request: $0, messageID: message.id) }
        }.first
    }

    /// The sender this conversation would block, from the loaded thread or, before
    /// it loads, the summary. Nil for a note-to-self thread, so the menu hides
    /// the item.
    private var blockableSender: Participant? {
        thread?.blockableSender(as: model.account) ?? summary.blockableSender(as: model.account)
    }

    private func favoriteRefusal(for sender: Participant) -> String? {
        let judged: Bool
        if let thread {
            judged = thread.messages
                .filter { $0.from?.address.caseInsensitiveCompare(sender.address) == .orderedSame }
                .allSatisfy { trust.warnings(messageID: $0.id, accountID: model.account.id) != nil }
        } else {
            guard trust.judged(summary) != nil else { return nil }
            judged = true
        }
        return SenderOffers.favoriteRefusal(
            sender.address,
            lists: trustLists.lists,
            warnings: judged ? trust.warningsFor(entry: sender.address) : nil
        )
    }

    /// Send the reply bar's draft. The bar clears the moment Send is tapped, the
    /// way Messages does, rather than after the round trip: clearing the focused
    /// field from the async continuation proved unreliable (the typed text stayed
    /// on screen after a send from the Web View). The outcome, a sent or an
    /// undelivered bubble, lands in the chat, so an open Web View steps aside to
    /// show it; otherwise the send would look like nothing happened. Only a nil
    /// return (not connected, or the model rejected the draft with a message)
    /// puts the draft back so nothing typed is lost.
    private func send(into thread: ZirbeCore.Thread) {
        let taken = draft.composer.take()
        guard undoSendSeconds > 0 else {
            deliver(taken, into: thread)
            return
        }
        let delay = TimeInterval(undoSendSeconds)
        heldReply = (taken, Date().addingTimeInterval(delay), thread)
        heldReplyTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            heldReply = nil
            deliver(taken, into: thread)
        }
    }

    /// Collect an unread bubble that came into view while Zirbe is in front, and
    /// mark what has been collected read after a short pause.
    private func noteSeen(_ message: Message, isOwn: Bool) {
        guard !isOwn, !message.isSeen, scenePhase == .active,
              !seenBubbles.contains(where: { $0.id == message.id })
        else { return }
        seenBubbles.append(message)
        seenTask?.cancel()
        seenTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let seen = seenBubbles
            seenBubbles = []
            await model.markSeen(seen)
        }
    }

    /// Send a reply still waiting out the undo delay at once, when the
    /// conversation is left or Zirbe goes to the background: like a pending
    /// reaction, it is cancelled only by an explicit Undo while it is on screen.
    private func sendHeldReplyNow() {
        guard let held = heldReply else { return }
        heldReplyTask?.cancel()
        heldReplyTask = nil
        heldReply = nil
        deliver(held.taken, into: held.thread)
    }

    /// Take back a reply still waiting out the undo delay: it goes back in the bar
    /// and is not sent.
    private func undoHeldReply() {
        heldReplyTask?.cancel()
        heldReplyTask = nil
        if let held = heldReply { draft.composer.restore(held.taken) }
        heldReply = nil
    }

    private func deliver(_ taken: ReplyComposer<StagedAttachment>, into thread: ZirbeCore.Thread) {
        isSending = true
        Task {
            let updated = await model.sendReply(
                to: thread,
                removing: removedAddresses,
                body: taken.text,
                attachments: taken.attachments.map(\.attachment),
                replyingToMessageID: taken.target?.messageID
            )
            isSending = false
            if let updated {
                setThread(updated)
                heldPosition = stack.last.map { .bottom($0.id) }
                holdsPosition = true
                activeWeb = nil
            } else {
                draft.composer.restore(taken)
            }
        }
    }

    /// Begin a reply aimed at a specific message (a swipe on its bubble, or its
    /// long-press Reply): remember it as the target and focus the reply bar.
    private func beginReply(to message: Message) {
        draft.composer.target = message
        focusReply = true
    }

    /// Resign the reply field's keyboard. Used when canceling a swipe-to-reply, so
    /// clearing the target also puts the keyboard away rather than leaving a stray
    /// cursor in the reply box.
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Retry a reply that failed to send, resending the held draft. The refreshed
    /// thread flips the bubble to sent on success, or leaves it undelivered to try
    /// again. A nil return (the draft was lost, or not connected) leaves the
    /// existing failed bubble as it was.
    private func retry(_ message: Message, into thread: ZirbeCore.Thread) async {
        guard let messageID = message.messageID else { return }
        if let updated = await model.retrySend(messageID: messageID, in: thread.id) {
            holdsPosition = false
            setThread(updated)
        }
    }
}

/// The conversation's own top bar, in place of the system navigation bar so the
/// subject can read on two left-justified lines (the inline bar is fixed-height,
/// centered, and single-line). The back chevron and trash sit on the first line
/// with the subject between them; a subject too long for one line wraps to a
/// second line below, still left-justified. When even two lines truncate, the
/// title turns tappable and the whole subject opens in a popover.
private struct ConversationTopBar: View {
    let title: String
    let isFlagged: Bool
    let onToggleFlag: () -> Void
    /// Nil hides the back button.
    let onBack: (() -> Void)?
    let onTrash: () -> Void
    let onArchive: () -> Void
    let onJunk: () -> Void
    let onMove: () -> Void
    let onFind: () -> Void
    /// The sender's label for the "Block …" menu item, or nil to hide it (a
    /// note-to-self thread has no one to block).
    let blockSenderLabel: String?
    let onBlock: () -> Void
    let alert: ConversationAlert
    let onSetAlert: (ConversationAlert) -> Void
    let notifyLabel: String?
    let notifiesAboutSender: Bool
    let notifyRefusal: String?
    let notifyWaits: Bool
    let onToggleNotifyAboutSender: () -> Void
    let onUnsubscribe: (() -> Void)?

    @State private var isTruncated = false
    @State private var showingFull = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let onBack {
                circleButton(systemName: "chevron.left", tint: .accentColor, action: onBack)
                    .accessibilityLabel("Back")
            }

            Button {
                // Only the truncated title has more to show; an untruncated one is
                // a no-op tap rather than a disabled (dimmed) control.
                if isTruncated { showingFull = true }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if isFlagged {
                        Image(systemName: "flag.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Flagged")
                    }
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(truncationProbe)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onPreferenceChange(SubjectTruncationKey.self) { isTruncated = $0 }
            .popover(isPresented: $showingFull) {
                ScrollView {
                    Text(title)
                        .font(.headline)
                        .multilineTextAlignment(.leading)
                        // A fixed width plus vertical fixedSize makes the popover
                        // text wrap to as many lines as it needs, not one long row.
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 280, alignment: .leading)
                        .padding()
                }
                .presentationCompactAdaptation(.popover)
            }

            #if targetEnvironment(macCatalyst)
            circleButton(systemName: "magnifyingglass", tint: .accentColor, action: onFind)
                .accessibilityLabel("Find in Conversation")
                .help("Find in Conversation")
                .keyboardShortcut("f")
            #endif
            Menu {
                Button(action: onFind) {
                    Label("Find in Conversation", systemImage: "magnifyingglass")
                }
                Button(action: onToggleFlag) {
                    Label(isFlagged ? "Unflag" : "Flag", systemImage: isFlagged ? "flag.slash" : "flag")
                }
                Button(action: onArchive) {
                    Label("Archive", systemImage: "archivebox")
                }
                Button(action: onMove) {
                    Label("Move to…", systemImage: "folder")
                }
                Button(role: .destructive, action: onJunk) {
                    Label("Move to Junk", systemImage: "xmark.bin")
                }
                Menu {
                    Picker("Notifications", selection: Binding(get: { alert }, set: onSetAlert)) {
                        ForEach(ConversationAlert.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } label: {
                    Label("Notifications", systemImage: alert == .mute ? "bell.slash" : "bell")
                }
                if let notifyLabel {
                    Button(action: onToggleNotifyAboutSender) {
                        Text(notifiesAboutSender ? "Stop Notifying Me About \(notifyLabel)" : "Notify Me About \(notifyLabel)")
                        if let notifyRefusal {
                            Text(notifyRefusal)
                        }
                        Image(systemName: notifiesAboutSender ? "star.slash" : "star")
                    }
                    .disabled(notifyRefusal != nil || notifyWaits)
                }
                if let onUnsubscribe {
                    Button(action: onUnsubscribe) {
                        Label("Unsubscribe…", systemImage: "envelope.badge.minus")
                    }
                }
                if let blockSenderLabel {
                    Button(role: .destructive, action: onBlock) {
                        Label("Block \(blockSenderLabel)", systemImage: "hand.raised")
                    }
                }
                Button(role: .destructive, action: onTrash) {
                    Label("Trash", systemImage: "trash")
                }
            } label: {
                circleLabel(systemName: "ellipsis", tint: .accentColor)
            }
            .alignmentGuide(.top) { dims in (dims.height - titleLineHeight) / 2 }
            .accessibilityLabel("More Actions")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// A round, tappable button matching the compose sheet's header circles, sized
    /// for a comfortable tap target. Its centre is pinned to the subject's first
    /// line (via the `.top` alignment guide) so a wrapped two-line subject doesn't
    /// drag it down to the block's middle.
    private func circleButton(
        systemName: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            circleLabel(systemName: systemName, tint: tint)
        }
        .alignmentGuide(.top) { dims in (dims.height - titleLineHeight) / 2 }
    }

    /// The round, tinted glyph shared by the bar's buttons and its actions menu,
    /// so a `Menu` (which can't use `circleButton`'s `Button`) sits the same as the
    /// tappable circles beside it.
    private func circleLabel(systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 40, height: 40)
            .background(Color(.secondarySystemFill), in: Circle())
    }

    /// One line of the title's height, used to centre the round buttons on the
    /// subject's first line.
    private var titleLineHeight: CGFloat {
        UIFont.preferredFont(forTextStyle: .headline).lineHeight
    }

    /// Invisible measurement behind the two-line title: it lays the full subject
    /// out at the title's exact width and compares its height to the displayed
    /// (two-line-capped) height, raising the truncation flag only when the full
    /// text is genuinely taller. Deterministic, so a one-line subject never reads
    /// as truncated.
    private var truncationProbe: some View {
        GeometryReader { shown in
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: shown.size.width, alignment: .leading)
                .background(
                    GeometryReader { full in
                        Color.clear.preference(
                            key: SubjectTruncationKey.self,
                            value: full.size.height > shown.size.height + 1
                        )
                    }
                )
                .hidden()
        }
    }
}

/// Raised when the full subject can't fit the title's two lines, so the title
/// turns into a tappable control that reveals the whole subject.
private struct SubjectTruncationKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// The slim, tappable strip above the conversation showing who a reply reaches.
/// Tapping opens the recipient editor where people can be dropped.
private struct RecipientHeader: View {
    let to: [Participant]
    let cc: [Participant]
    let isNoteToSelf: Bool
    let onTap: () -> Void
    @Environment(TrustCenter.self) private var trust

    var body: some View {
        if isNoteToSelf {
            // A note to self has no one to add or drop, so the header is a plain
            // label, not a button into the recipient editor.
            strip(showChevron: false)
        } else {
            Button(action: onTap) { strip(showChevron: true) }
                .buttonStyle(.plain)
        }
    }

    private func strip(showChevron: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isNoteToSelf ? "person" : "person.2")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(summaryText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    private var summaryText: String {
        if isNoteToSelf { return "Note to self" }
        let everyone = to + cc
        guard !everyone.isEmpty else { return "No recipients" }
        let names = everyone.prefix(2).map { $0.shown(in: trust) }.joined(separator: ", ")
        let extra = everyone.count - min(2, everyone.count)
        return extra > 0 ? "To: \(names) +\(extra)" : "To: \(names)"
    }
}

/// A subtle, centered line marking who joined or left the conversation at this
/// point, the way a group chat notes membership changes.
/// The centered caption marking a change of day between bubbles: "Today",
/// "Yesterday", a weekday within the past week, then a short date.
private struct DaySeparatorView: View {
    let date: Date

    var body: some View {
        Text(DayLabel.text(for: date, now: Date()))
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }
}

private struct ParticipantChangeLine: View {
    let delta: ParticipantChange.Delta
    @Environment(TrustCenter.self) private var trust

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
    }

    private var text: String {
        var parts: [String] = []
        if !delta.added.isEmpty {
            parts.append("\(names(delta.added)) joined")
        }
        if !delta.removed.isEmpty {
            parts.append("\(names(delta.removed)) left")
        }
        return parts.joined(separator: " · ")
    }

    private func names(_ people: [Participant]) -> String {
        people.map { $0.shown(in: trust) }.joined(separator: ", ")
    }
}

struct ReplyBar: View {
    @Binding var text: String
    @Binding var attachments: [StagedAttachment]
    let isSending: Bool
    /// The field's empty-state prompt: "Reply" in a thread, "Message" for a new
    /// conversation.
    var placeholder: String = "Reply"
    /// An external requirement beyond having something to send (a new conversation
    /// needs a recipient). A reply has its recipients already, so this defaults on.
    var canSend: Bool = true
    /// A one-shot request to focus the field, flipped true by the caller (a
    /// swipe-to-reply focuses the bar). The bar takes focus and resets it. Nil for
    /// callers that don't drive focus, like the new-conversation composer.
    var focusRequest: Binding<Bool>? = nil
    let onSend: () -> Void

    @FocusState private var fieldFocused: Bool
    @State private var recorder = VoiceRecorder()
    @State private var showVideoCamera = false
    @State private var preparingVideos = 0
    @State private var videoProblem: String?

    private var isPreparingVideo: Bool { preparingVideos > 0 }

    /// Nothing to send: no typed text and no picked files.
    private var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AttachmentTray(attachments: $attachments)
            if isPreparingVideo {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Preparing video…")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            }
            if recorder.phase == .idle {
                HStack(alignment: .bottom, spacing: 8) {
                    AttachButton(attachments: $attachments, onVideo: prepareVideo)
                    if VideoCamera.isAvailable {
                        Button {
                            fieldFocused = false
                            showVideoCamera = true
                        } label: {
                            Image(systemName: "video.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, height: 34)
                                .background(Color(.secondarySystemFill), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Record video message")
                    }
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(1...5)
                        .focused($fieldFocused)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    trailingButton
                }
            } else {
                VoiceStrip(recorder: recorder, canSend: canSend && !isSending && !recorder.isTranscribing, onSend: sendVoice)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .fullScreenCover(isPresented: $showVideoCamera) {
            VideoCamera(onCapture: prepareVideo)
                .ignoresSafeArea()
        }
        .alert("Can't Send This Video", isPresented: Binding(
            get: { videoProblem != nil },
            set: { if !$0 { videoProblem = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(videoProblem ?? "")
        }
        // A swipe-to-reply asks the bar to take focus; consume the request so it
        // fires once per swipe.
        .onChange(of: focusRequest?.wrappedValue ?? false) { _, want in
            if want {
                fieldFocused = true
                focusRequest?.wrappedValue = false
            }
        }
    }

    @ViewBuilder
    private var trailingButton: some View {
        if isSending {
            ProgressView()
                .frame(width: 30, height: 30)
        } else if isEmpty && !isPreparingVideo {
            Button {
                fieldFocused = false
                recorder.start()
            } label: {
                Image(systemName: "mic.circle.fill")
                    .font(.system(size: 30))
            }
            .accessibilityLabel("Record voice message")
        } else {
            Button(action: onSend) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
            }
            .disabled(!canSend || isPreparingVideo)
            .accessibilityLabel("Send")
        }
    }

    private func prepareVideo(_ source: URL) {
        preparingVideos += 1
        Task {
            defer { try? FileManager.default.removeItem(at: source) }
            do {
                let compressed = try await VideoExport.compressed(source)
                defer { try? FileManager.default.removeItem(at: compressed) }
                let staged = StagedAttachment(attachment: AttachmentLoader.videoDraft(try Data(contentsOf: compressed)))
                attachments.append(staged)
                preparingVideos -= 1
                guard let words = try? await Transcriber.transcribeVideo(compressed), !words.isEmpty,
                      attachments.contains(where: { $0.id == staged.id }),
                      text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                text = words
            } catch VideoExport.Failure.tooLarge {
                preparingVideos -= 1
                videoProblem = "Zirbe couldn't make this video small enough to send by email. Try a shorter one."
            } catch {
                preparingVideos -= 1
                videoProblem = "Zirbe couldn't read this video."
            }
        }
    }

    private func sendVoice() {
        guard let voice = recorder.makeAttachment() else { return }
        text = recorder.finishedTranscript ?? ""
        attachments.append(StagedAttachment(attachment: voice))
        recorder.reset()
        onSend()
    }
}

@Observable
final class ReplyDraft {
    var composer = ReplyComposer<StagedAttachment>()

    /// Each conversation's draft while Zirbe runs, so leaving a conversation and
    /// coming back finds what was typed.
    @MainActor private static var drafts: [ThreadKey: ReplyDraft] = [:]

    @MainActor static func kept(for key: ThreadKey) -> ReplyDraft {
        if let draft = drafts[key] { return draft }
        let draft = ReplyDraft()
        drafts[key] = draft
        return draft
    }
}

/// Reads the draft itself, so typing redraws this and not the conversation.
private struct ReplyArea: View {
    @Bindable var draft: ReplyDraft
    let isSending: Bool
    @Binding var focusRequest: Bool
    let onClearTarget: () -> Void
    let onSend: () -> Void

    var body: some View {
        if let target = draft.composer.target {
            ReplyTargetChip(message: target) {
                draft.composer.target = nil
                onClearTarget()
            }
        }
        ReplyBar(
            text: $draft.composer.text,
            attachments: $draft.composer.attachments,
            isSending: isSending,
            focusRequest: $focusRequest,
            onSend: onSend
        )
    }
}

/// The strip above the reply bar naming the earlier message a swipe-to-reply is
/// answering: a reply arrow, who wrote it, a one-line glance of its text, and an
/// ✕ to cancel and return to a normal reply into the thread.
private struct ReplyTargetChip: View {
    let message: Message
    let onClear: () -> Void
    @Environment(TrustCenter.self) private var trust

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.caption)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(message.from?.shown(in: trust) ?? "the sender")")
                    .font(.caption.weight(.semibold))
                if !snippet.isEmpty {
                    Text(snippet)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button(action: onClear) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
    }

    private var snippet: String {
        QuotedText.snippet(message.bodyText ?? "", maxLength: 64)
    }
}

/// One message bubble: the sender's name for incoming messages, the text body,
/// and the time. Outgoing messages are tinted and right-aligned. The quoted
/// history is folded behind a "Show quoted text" control so the reply reads
/// first, with the original one tap away.
private struct MessageBubble: View {
    @Environment(TrustCenter.self) private var trust
    @Environment(AttachmentVerdicts.self) private var verdicts
    let model: InboxModel
    let message: Message
    let card: MeetingCard?
    let folded: QuotedText.Folded?
    let isAwaitingBody: Bool
    let isOwn: Bool
    /// Whether this bubble ends a run, so it gets the tail and the timestamp.
    let hasTail: Bool
    /// The warnings, address and notes above an incoming bubble, when they show.
    let header: SenderHeader?
    /// The reactions sent on this message, from everyone, drawn as a badge cluster
    /// on the bubble's corner.
    let reactions: [Reaction]
    /// The user's just-added emoji still inside its undo window, shown tentatively
    /// with an Undo affordance; nil when they have no pending reaction here.
    let pendingEmoji: String?
    /// The emoji the user has already sent on this message, which locks the picker
    /// (a sent reaction can't be changed); nil when they haven't reacted.
    let lockedEmoji: String?
    /// The account's own address, to tell the user's reactions from others' in the
    /// cluster.
    let selfAddress: String
    /// True while this bubble is the just-jumped-to search result, drawing a brief
    /// accent outline so the eye finds where the jump landed.
    let isFlashed: Bool
    /// The shared timestamp-peek offset (0 at rest, negative while the stack is
    /// dragged left). The bubble slides left by this and reveals its send time at
    /// the trailing edge, iMessage-style.
    let peek: PeekDrag
    /// Add, change, or remove the user's reaction to this message.
    let onReact: (String) -> Void
    /// Pull back the pending reaction before its window passes.
    let onUndoReaction: () -> Void
    /// Answer this message specifically (a swipe on the bubble, or Reply from the
    /// long-press menu): the conversation targets it and focuses the reply bar.
    let onReply: () -> Void
    let imagesByDefault: Bool
    /// Hand the fetched body up so the conversation can take over its tray with
    /// the web view: the HTML plus inline images, and whether Show Images was
    /// pressed.
    let onShowWeb: (_ body: WebViewBody, _ showImages: Bool) -> Void
    /// Forward this message: the conversation presents the forward composer.
    let onForward: () -> Void
    /// Retry a failed send: the conversation resends the held draft and refreshes.
    /// Awaited so the footer can drop its in-flight state once the retry resolves,
    /// whether it succeeded or failed again.
    let onRetry: () async -> Void
    let onJoin: (URL) -> Void
    let qrChip: (String) -> QRChip?
    let onQRLink: (String) -> Void

    /// True from the moment a retry is tapped until the thread refreshes, so the
    /// failed footer reads "Retrying…" and can't be tapped twice.
    @State private var isRetrying = false
    /// The invitation being added to the calendar, presenting the system editor.
    @State private var addingToCalendar: InviteToAdd?
    @State private var showsDetails = false
    /// Whether the reaction picker popover is showing for this bubble.
    @State private var showingReactionPicker = false
    /// The live horizontal offset while swiping the bubble to reply; springs back
    /// to zero on release.
    @State private var replyDragOffset: CGFloat = 0
    @State private var quoteExpanded = false
    @State private var signatureExpanded = false
    /// Which action is fetching, so only the tapped button shows a spinner: nil
    /// when idle, true for Show Images, false for Web View.
    @State private var loadingWithImages: Bool?

    /// The sender avatar's diameter and the gap to the bubble. The leading inset
    /// for the name and timestamp is derived from these so they line up over the
    /// bubble whether or not an avatar is drawn.
    private let avatarSize: CGFloat = 30
    private let avatarGap: CGFloat = 6
    private var gutter: CGFloat { avatarSize + avatarGap }

    var body: some View {
        // A pinned send-time sits at the trailing edge, revealed as the row slides
        // left under the timestamp-peek drag. Only bubbles that don't already show
        // a time below (the mid-run ones) reveal it, filling the gaps.
        PeekReveal(peek: peek, time: canPeekTime ? message.date : nil) {
            row
        }
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: avatarGap) {
            if !isOwn { avatarGutter }
            VStack(alignment: isOwn ? .trailing : .leading, spacing: 3) {
                if let header {
                    header
                        .padding(.leading, 12)
                        .padding(.trailing, 40)
                }
                HStack(spacing: 0) {
                    if isOwn { Spacer(minLength: 40) }
                    bubble
                    if !isOwn { Spacer(minLength: 40) }
                }
                if message.didFailToSend {
                    failedFooter
                    if let reason = model.sendFailure(messageID: message.messageID ?? "") {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(isOwn ? .trailing : .leading)
                            .padding(isOwn ? .trailing : .leading, 22)
                            .padding(isOwn ? .leading : .trailing, 40)
                    }
                } else if showsFooterTime, let date = message.date {
                    Text(date, format: .dateTime.month().day().hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        // Inset from the screen edge, on the side the bubble hugs.
                        .padding(isOwn ? .trailing : .leading, 22)
                }
                if pendingEmoji != nil {
                    undoPill
                        .padding(isOwn ? .trailing : .leading, 22)
                }
            }
        }
    }

    /// Whether this bubble already shows its send time below (a run-ending bubble),
    /// so the peek needn't reveal one.
    private var showsFooterTime: Bool {
        !message.didFailToSend && hasTail && message.date != nil
    }

    /// Whether this bubble should reveal its time on the peek: it has a date and
    /// doesn't already show one below.
    private var canPeekTime: Bool {
        message.date != nil && !showsFooterTime
    }

    /// The Undo affordance shown while the user's reaction is inside its window:
    /// tapping it pulls the reaction back before any email is sent. It disappears
    /// on its own once the window passes and the reaction is on its way.
    private var undoPill: some View {
        Button(action: onUndoReaction) {
            HStack(spacing: 3) {
                Text(pendingEmoji ?? "")
                Text("Undo").fontWeight(.semibold)
            }
            .font(.caption2)
            .foregroundStyle(.tint)
        }
        .buttonStyle(.plain)
    }

    /// The undelivered marker shown under a failed own-bubble, in place of the
    /// timestamp: a red "Not Delivered" that, while this session still holds the
    /// draft, doubles as a retry button. A bubble left undelivered by a relaunch
    /// has no held draft, so it reads "Not Delivered" alone and the user composes
    /// the reply again.
    @ViewBuilder
    private var failedFooter: some View {
        let retryable = model.canRetry(messageID: message.messageID ?? "")
        Button {
            guard retryable, !isRetrying else { return }
            isRetrying = true
            // Clear the in-flight flag when the retry resolves either way. On
            // success the footer stops rendering; on a repeat failure the bubble
            // stays undelivered and becomes tappable again rather than sticking
            // on "Retrying…".
            Task {
                await onRetry()
                isRetrying = false
            }
        } label: {
            HStack(spacing: 3) {
                if isRetrying {
                    ProgressView().controlSize(.mini)
                    Text("Retrying…")
                } else {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text(retryable ? "Not Delivered · Tap to Retry" : "Not Delivered")
                }
            }
            .font(.caption2)
            .foregroundStyle(.red)
            .padding(isOwn ? .trailing : .leading, 22)
        }
        .buttonStyle(.plain)
        .disabled(!retryable || isRetrying)
    }

    /// The leading column for an incoming bubble: the sender's avatar beside the
    /// last bubble of a run, bottom-aligned with the whole stack so it sits level
    /// with the timestamp line; an empty reservation of the same width on the
    /// other bubbles of a run so they stay aligned.
    @ViewBuilder
    private var avatarGutter: some View {
        if hasTail, let from = message.from {
            SenderAvatar(participant: from, size: avatarSize)
        } else {
            Color.clear.frame(width: avatarSize, height: 0)
        }
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let card, let invite = message.invite {
                InviteCard(
                    invite: invite,
                    card: card,
                    relayedBy: relayedOrganizer == nil ? nil : message.from.map { Hosts.shownAddress($0.address) },
                    mainAddress: selfAddress,
                    isOwn: isOwn,
                    details: hasDetails ? $showsDetails : nil,
                    onJoin: onJoin
                ) { addingToCalendar = InviteToAdd(invite: invite, title: InviteCard.title(of: card)) }
            }
            if showsBody && message.hasHTML { webViewControls }
            // Let an attachment or an invite card carry the bubble on its own when
            // there's no visible text to show above it: a photo or voice message
            // sent with no words, or a bare invitation, whether the body is truly
            // empty or nothing but a folded reply quote. The "(no text content)" /
            // "(quoted message)" placeholder would just clutter the bubble, and
            // the quote stays reachable below either way.
            if showsBody && (hasVisibleBody || (message.attachments.isEmpty && card == nil)) {
                if isAwaitingBody {
                    Text("Loading…")
                        .foregroundStyle(.secondary)
                } else if let folded {
                    Text(folded.visible.isEmpty ? folded.signature ?? "(quoted message)" : folded.visible)
                        .foregroundStyle(folded.visible.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(isOwn ? .white : .primary))
                } else {
                    Text("(no text content)")
                        .foregroundStyle(isOwn ? .white : .primary)
                }
            }
            if showsBody, hasVisibleBody, let signature = folded?.signature {
                foldControl("Signature", isExpanded: $signatureExpanded)
                if signatureExpanded { subdued(signature, font: .footnote) }
            }
            if !message.attachments.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(imageAttachments, id: \.self) { index in
                        InlineAttachmentImage(
                            model: model,
                            message: message,
                            index: index,
                            isOwn: isOwn,
                            qrChip: qrChip,
                            onQRLink: onQRLink
                        )
                    }
                    ForEach(videoAttachments, id: \.self) { index in
                        let first = index == videoAttachments.first && audioAttachments.isEmpty
                        InlineAttachmentVideo(
                            model: model,
                            message: message,
                            index: index,
                            isOwn: isOwn,
                            transcript: first ? message.transcript : nil,
                            transcribes: first && !hasVisibleBody
                        )
                    }
                    ForEach(audioAttachments, id: \.self) { index in
                        let first = index == audioAttachments.first
                        InlineAttachmentAudio(
                            model: model,
                            message: message,
                            index: index,
                            isOwn: isOwn,
                            transcript: first ? message.transcript : nil,
                            transcribes: first && !hasVisibleBody
                        )
                    }
                    ForEach(fileAttachments, id: \.self) { index in
                        AttachmentChip(model: model, message: message, index: index, isOwn: isOwn)
                    }
                }
                .padding(.top, 2)
            }
            if showsBody, let quoted = folded?.quoted {
                foldControl(quoteExpanded ? "Hide quoted text" : "Show quoted text", isExpanded: $quoteExpanded)
                if quoteExpanded { subdued(quoted, font: .callout) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            isOwn ? Color.accentColor : Color.zirbeReceived,
            in: BubbleShape(isOwn: isOwn, hasTail: hasTail)
        )
        // The search-jump flash: a brief accent outline on the landed-on bubble.
        .overlay {
            BubbleShape(isOwn: isOwn, hasTail: hasTail)
                .stroke(Color.accentColor, lineWidth: 2)
                .opacity(isFlashed ? 1 : 0)
        }
        // The tail droops below the bottom edge. When a timestamp follows it
        // reserves the row's bottom space (and clears the tail horizontally), so
        // explicit clearance is only needed for a tailed bubble with no date.
        .padding(.bottom, (hasTail && message.date == nil) ? BubbleShape.tailDrop : 0)
        // The reaction cluster overhangs the bubble's top inner corner, the way a
        // tapback sits in Messages: on the leading side of the user's own bubble,
        // the trailing side of everyone else's. Display-only; Undo lives below.
        .overlay(alignment: isOwn ? .topLeading : .topTrailing) {
            if !reactions.isEmpty || pendingEmoji != nil {
                ReactionCluster(reactions: reactions, pendingEmoji: pendingEmoji, selfAddress: selfAddress)
                    .offset(x: isOwn ? -8 : 8, y: -12)
                    .allowsHitTesting(false)
            }
        }
        // Long-press opens the reaction bar (and the bubble's actions), replacing
        // the plain context menu.
        .onLongPressGesture(minimumDuration: 0.35) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showingReactionPicker = true
        }
        .popover(isPresented: $showingReactionPicker) {
            ReactionMenu(
                selected: pendingEmoji ?? lockedEmoji,
                locked: lockedEmoji != nil,
                onReact: { emoji in
                    showingReactionPicker = false
                    onReact(emoji)
                },
                onReply: {
                    showingReactionPicker = false
                    onReply()
                },
                onForward: {
                    showingReactionPicker = false
                    onForward()
                },
                // Copy what the reader sees: the folded body, not the quoted
                // history under it. A bubble with no text offers no item.
                onCopy: message.copyableText.map { text in
                    {
                        showingReactionPicker = false
                        UIPasteboard.general.string = text
                    }
                }
            )
            .presentationCompactAdaptation(.popover)
        }
        .sheet(item: $addingToCalendar) { item in
            CalendarEventEditor(invite: item.invite, title: item.title, organizer: item.invite.organizer?.shown(in: trust))
                .ignoresSafeArea()
        }
        // Swipe the bubble right to reply to it: it slides under the finger,
        // revealing a reply arrow, and passing the threshold on release starts a
        // reply aimed at this message. Right is the common reply direction (as in
        // WhatsApp, Signal, Telegram) and leaves the left drag free for the
        // timestamp peek. Simultaneous so vertical scrolling still wins; the
        // gesture only engages on a rightward, horizontal-dominant drag.
        .offset(x: replyDragOffset)
        .overlay(alignment: .leading) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .foregroundStyle(.secondary)
                .opacity(replyRevealProgress)
                .offset(x: -30)
        }
        .simultaneousGesture(replyDragGesture)
    }

    /// How far the reply arrow has faded in, 0…1, tracking the rightward drag up
    /// to the trigger threshold.
    private var replyRevealProgress: Double {
        Double(min(replyDragOffset, 55) / 55)
    }

    /// The swipe-to-reply drag: track a rightward, horizontal-dominant drag as a
    /// bubble offset, fire the reply on release past the threshold, and spring
    /// back either way.
    private var replyDragGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height),
                      value.translation.width > 0 else { return }
                replyDragOffset = min(value.translation.width, 70)
            }
            .onEnded { value in
                let horizontal = abs(value.translation.width) > abs(value.translation.height)
                if horizontal, value.translation.width > 55 {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onReply()
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                    replyDragOffset = 0
                }
            }
    }

    /// The "Web View" affordances, shown when the message carries an HTML
    /// alternative: two buttons spanning the bubble's top, one opening the HTML
    /// with images as the Images setting loads them and one opening it with
    /// images already shown, so the reader who wants them needn't ask twice.
    private var webViewControls: some View {
        HStack(spacing: 0) {
            WebControlButton(
                title: "Web View", systemImage: "safari", edge: .leading,
                isLoading: loadingWithImages == false
            ) { openWebView(showImages: false) }
            // When the message is known for images the second button would just
            // repeat the first.
            if !imagesByDefault {
                Divider().frame(height: 18)
                WebControlButton(
                    title: "Show Images", systemImage: "eye", edge: .trailing,
                    isLoading: loadingWithImages == true
                ) { openWebView(showImages: true) }
            }
        }
        .disabled(loadingWithImages != nil)
        // Same size as the email body, in a tone sitting between the faint
        // accessory color and the full-strength body text.
        .foregroundStyle(isOwn ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
    }

    /// Fetch the message's HTML and inline images, then hand them up so the
    /// conversation takes over its tray with the web view, noting whether Show
    /// Images was tapped. A failure is left to the model (it sets
    /// `errorMessage`); nothing happens here.
    private func openWebView(showImages: Bool) {
        loadingWithImages = showImages
        Task {
            let body = await model.htmlBody(for: message.id)
            loadingWithImages = nil
            if let body { onShowWeb(body, showImages) }
        }
    }

    private func foldControl(_ title: LocalizedStringKey, isExpanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: isExpanded.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                Text(title)
                    .font(.system(size: 11))
            }
            .foregroundStyle(isOwn ? AnyShapeStyle(Color.white.opacity(0.6)) : AnyShapeStyle(.tertiary))
        }
        .buttonStyle(.plain)
    }

    private func subdued(_ text: String, font: Font) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(isOwn ? Color.white.opacity(0.85) : .secondary)
    }

    /// Whether there's real text to show above the attachments: not a blank body,
    /// and not one that folds to nothing but a reply quote. False for a photo or
    /// voice message sent with no words, so the attachment stands alone.
    private var hasVisibleBody: Bool {
        !(folded?.visible.isEmpty ?? true)
    }

    private var relayedOrganizer: Invite.Attendee? { MeetingCards.relayedOrganizer(of: message) }

    private var hasDetails: Bool { folded != nil || message.hasHTML }

    private var showsBody: Bool { card == nil || showsDetails }

    private func inline(_ index: Int) -> String? {
        guard verdicts.verdict(account: model.account.id, message: message, index: index).group == .ordinary else { return nil }
        let type = message.attachments[index].mimeType.lowercased()
        return ["image/", "audio/", "video/"].first { type.hasPrefix($0) }
    }

    private func attachments(_ kind: String?) -> [Int] {
        message.attachments.indices.filter { inline($0) == kind }
    }

    private var imageAttachments: [Int] { attachments("image/") }

    private var audioAttachments: [Int] { attachments("audio/") }

    private var videoAttachments: [Int] { attachments("video/") }

    private var fileAttachments: [Int] { attachments(nil) }
}

struct AttachmentChip: View {
    let model: InboxModel
    let message: Message
    let index: Int
    let isOwn: Bool

    @Environment(AttachmentVerdicts.self) private var verdicts
    @Environment(\.openAttachmentPage) private var openPage
    @State private var isLoading = false
    @State private var preview: QuickLookItem?
    @State private var panel: ProgramPanelRequest?

    private var attachment: MessageAttachment { message.attachments[index] }

    private var verdict: AttachmentVerdict {
        verdicts.verdict(account: model.account.id, message: message, index: index)
    }

    private var desktopOnly: Bool {
        verdict.group != .program && AttachmentPage.opensOnDesktopOnly(attachment.judgedName)
    }

    private var hint: String {
        let hidden = Attachments.hiddenType(attachment.filename).map { [$0] } ?? []
        let warned = [.program, .risky].contains(verdict.group) ? [verdict.text] : []
        return (hidden + warned).joined(separator: " ")
    }

    private var caption: String? {
        if verdict.group == .program { return verdict.text }
        return desktopOnly ? AttachmentText.desktopOnly : nil
    }

    var body: some View {
        let group = verdict.group
        Button(action: open) {
            HStack(spacing: 5) {
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else if let mark = group.mark {
                    Image(systemName: mark)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, group.markColor)
                } else {
                    Image(systemName: AttachmentSymbol.symbol(for: attachment.mimeType))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: Attachments.shownName(attachment.filename))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let caption {
                        Text(verbatim: caption)
                            .font(.caption2)
                            .lineLimit(2)
                    }
                }
            }
            .font(.footnote)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isOwn ? AnyShapeStyle(Color.white.opacity(0.18)) : AnyShapeStyle(Color(.tertiarySystemFill)),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .foregroundStyle(isOwn ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isLoading || desktopOnly || (attachment.partID.isEmpty && group != .program))
        .accessibilityHint(Text(verbatim: hint))
        .quickLook($preview)
        .sheet(item: $panel) { request in
            ProgramPanel(request: request)
        }
        #if DEBUG
        .task {
            if DemoMode.opensAttachment == attachment.filename { open() }
        }
        #endif
    }

    private func open() {
        guard !isLoading, !desktopOnly else { return }
        if verdict.group == .program {
            panel = ProgramPanelRequest(attachment: attachment, verdict: verdict)
            return
        }
        guard !attachment.partID.isEmpty else { return }
        isLoading = true
        let attachment = attachment
        let message = message
        Task {
            defer { isLoading = false }
            guard let data = await model.attachmentData(messageID: message.id, partID: attachment.partID) else { return }
            let judged = await verdicts.judged(data, account: model.account.id, message: message, index: index)
            switch judged.group {
            case .program:
                panel = ProgramPanelRequest(attachment: attachment, verdict: judged)
            case .webPage:
                guard !AttachmentPage.opensOnDesktopOnly(attachment.judgedName) else { return }
                let html = await Task.detached(priority: .userInitiated) {
                    AttachmentPage.html(name: attachment.judgedName, data: data)
                }.value
                openPage?(AttachmentPageRequest(messageID: message.id, index: index, attachment: attachment, html: html))
            case .risky, .ordinary:
                let entry = AttachmentCache.Entry(accountID: model.account.id, message: message, index: index)
                guard let url = await Task.detached(priority: .userInitiated, operation: {
                    AttachmentCache.save(data, as: entry)
                }).value else { return }
                preview = QuickLookItem(url: url, attachment: attachment, risky: judged.group == .risky ? judged : nil)
            }
        }
    }
}

private struct SenderHeader: View {
    let banner: [SenderWarning]
    let called: String?
    let address: String?
    let notes: [String]
    let open: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !banner.isEmpty {
                WarningBanner(warnings: banner)
                    .padding(.bottom, 3)
            }
            if let open {
                Button(action: open) { line }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the name it gives and its warnings")
            } else {
                line
            }
            ForEach(notes, id: \.self) { note in
                Text(note)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let called {
                Text(called)
            }
            Text(address ?? "Unknown")
        }
    }
}

private struct WarningBanner: View {
    let warnings: [SenderWarning]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(warnings, id: \.self) { warning in
                Text(warning.text)
            }
        }
        .font(.footnote)
        .foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.red.opacity(0.06), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Warning: \(warnings.map(\.text).joined(separator: " "))")
    }
}

/// A Messages-style bubble drawn as one continuous outline so the fill is always
/// clean. The last bubble of a run grows a small tail off its bottom outer corner
/// (trailing for your own messages, leading for others): a curved crescent that
/// hooks down off the bottom edge with a rounded tip and an inward curl, matching
/// the current-iOS tail rather than the older side-tail. The tip dips `tailDrop`
/// below the bottom edge and the bubble reserves that much clearance so it stays
/// clear of the timestamp. The curve was dialed in visually; the constants are
/// the locked values (see git history for the tuning round).
private struct BubbleShape: Shape {
    let isOwn: Bool
    let hasTail: Bool

    /// Bubble corner radius (every corner except the tail-side bottom one).
    static let radius: CGFloat = 16
    /// Clearance reserved below the bubble so the tail clears the timestamp.
    static let tailDrop: CGFloat = 10

    /// How far the tail is pasted toward the outer corner. The tail keeps its
    /// shape exactly; this only translates it, and the tail-side bottom corner
    /// tightens by the same amount to make room (`radius - slide`).
    private static let slide: CGFloat = 8.5

    func path(in rect: CGRect) -> Path {
        let r = Self.radius
        guard hasTail else { return Path(roundedRect: rect, cornerRadius: r) }

        let minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        let slide = Self.slide
        let brc = r - slide   // tightened tail-side bottom corner
        var p = Path()

        if isOwn {
            // Tail at the bottom-right, attached at rx; the bottom-right corner is
            // tightened to brc so the (rigid) tail sits further toward the edge.
            let rx = maxX - r + slide
            p.move(to: CGPoint(x: minX + r, y: maxY))
            p.addQuadCurve(to: CGPoint(x: minX, y: maxY - r), control: CGPoint(x: minX, y: maxY))
            p.addLine(to: CGPoint(x: minX, y: minY + r))
            p.addQuadCurve(to: CGPoint(x: minX + r, y: minY), control: CGPoint(x: minX, y: minY))
            p.addLine(to: CGPoint(x: maxX - r, y: minY))
            p.addQuadCurve(to: CGPoint(x: maxX, y: minY + r), control: CGPoint(x: maxX, y: minY))
            p.addLine(to: CGPoint(x: maxX, y: maxY - brc))
            p.addQuadCurve(to: CGPoint(x: rx, y: maxY), control: CGPoint(x: maxX, y: maxY))
            // The tail: outer edge to the rounded tip, the tip cap, then the curl.
            p.addQuadCurve(to: CGPoint(x: rx - 0.5, y: maxY + 8), control: CGPoint(x: rx - 4, y: maxY + 5))
            p.addQuadCurve(to: CGPoint(x: rx - 5.5, y: maxY + 8), control: CGPoint(x: rx - 1.75, y: maxY + 10.5))
            p.addQuadCurve(to: CGPoint(x: rx - 14, y: maxY), control: CGPoint(x: rx - 8, y: maxY + 7))
            p.addLine(to: CGPoint(x: minX + r, y: maxY))
        } else {
            // Mirror: tail at the bottom-left, attached at lx.
            let lx = minX + r - slide
            p.move(to: CGPoint(x: maxX - r, y: maxY))
            p.addQuadCurve(to: CGPoint(x: maxX, y: maxY - r), control: CGPoint(x: maxX, y: maxY))
            p.addLine(to: CGPoint(x: maxX, y: minY + r))
            p.addQuadCurve(to: CGPoint(x: maxX - r, y: minY), control: CGPoint(x: maxX, y: minY))
            p.addLine(to: CGPoint(x: minX + r, y: minY))
            p.addQuadCurve(to: CGPoint(x: minX, y: minY + r), control: CGPoint(x: minX, y: minY))
            p.addLine(to: CGPoint(x: minX, y: maxY - brc))
            p.addQuadCurve(to: CGPoint(x: lx, y: maxY), control: CGPoint(x: minX, y: maxY))
            p.addQuadCurve(to: CGPoint(x: lx + 0.5, y: maxY + 8), control: CGPoint(x: lx + 4, y: maxY + 5))
            p.addQuadCurve(to: CGPoint(x: lx + 5.5, y: maxY + 8), control: CGPoint(x: lx + 1.75, y: maxY + 10.5))
            p.addQuadCurve(to: CGPoint(x: lx + 14, y: maxY), control: CGPoint(x: lx + 8, y: maxY + 7))
            p.addLine(to: CGPoint(x: maxX - r, y: maxY))
        }
        p.closeSubpath()
        return p
    }
}

/// One of a pair of web controls: an icon and label that hugs the given outer
/// edge, so two of them span a row with symmetric outside padding. Shared by the
/// text bubble (open the web view, show images) and the web view's own top bar
/// (back to text, show or hide images), so both rows look and sit the same.
private struct WebControlButton: View {
    let title: String
    let systemImage: String
    let edge: HorizontalEdge
    var isLoading: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                }
                Text(title)
                    // Keep the label on one line; the bubble widens to fit it
                    // rather than wrapping "Show Images" in a narrow bubble.
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            // Half the width each for a big tap target, label hugging the outer
            // edge so the row's outside padding is symmetric and the leading icon
            // lines up under the body text's left margin.
            .frame(maxWidth: .infinity, alignment: edge == .leading ? .leading : .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }
}
