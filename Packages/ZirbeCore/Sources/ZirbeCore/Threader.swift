// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The client-side threading pass. Given a flat list of messages, group them
// into conversations using their RFC 5322 Message-ID / In-Reply-To / References
// headers, following Jamie Zawinski's message-threading algorithm
// (https://www.jwz.org/doc/threading.html). The output is what the inbox shows:
// one Thread per conversation, each a flat, time-ordered list of messages, with
// private replies out of a thread split into conversations of their own.
//
// Why JWZ and not the IMAP THREAD extension: SwiftMail does not expose
// server-side THREAD, and a single client pass behaves identically across every
// provider, which is simpler and more predictable than a server-or-client
// split. Why subject merging is off by default: JWZ's subject-grouping step is
// the part prone to false merges (two unrelated "Re: lunch" threads collapsing
// into one). For a named-group-chat UI a false merge is worse than a missed
// one, so v1 threads on headers alone and leaves subject merging as a toggle.

import Foundation
import ZirbeTrust

public enum Threader {
    /// Raise whenever a grouping rule changes, so the next launch regroups what is cached.
    public static let rules = 3

    /// Group the messages held, every copy of each, into conversations.
    ///
    /// - Parameters:
    ///   - mergeBySubject: when true, runs JWZ's final subject-grouping step to
    ///     also merge root threads that share a normalized subject. Off by
    ///     default; see the file note on false merges.
    ///   - account: the account whose really sent messages, the copies in Sent
    ///     from its own addresses, never give a list: every copy of one joins a
    ///     list only by its recipients.
    ///   - people: the lowercased addresses the user knows, which no list can
    ///     claim as its posting address, as no address the account holds a plain
    ///     message from can.
    /// - Returns: one `Thread` per conversation, each with its messages oldest
    ///   first. Thread order is unspecified; callers sort (typically by
    ///   `lastActivity`).
    public static func thread(
        _ held: [Message],
        mergeBySubject: Bool = false,
        sentMailbox: String? = nil,
        account: TrustAccount,
        people: Set<String>
    ) -> [Thread] {
        let ids = Set(held.compactMap(\.messageID))
        let sent = SentByUser(
            held.map { trustMessage($0, sentMailbox: sentMailbox) },
            account: account
        )
        let unsent = held.filter { message in
            !message.isReaction || message.inReplyTo.map(ids.contains) == true
        }.map { message in
            var message = message
            if sent.contains(message.messageID) { message.mailingList = nil }
            return message
        }
        let held = refusingPostingAddresses(of: people, in: unsent, sent: sent)
        let messages = withoutDuplicates(held, sentMailbox: sentMailbox)
        let (lists, rest, events) = partitionLists(messages, events: meetingEvents(messages), held: held)
        let listed = Set(lists.values.joined().compactMap(\.messageID))
        let forest = buildForest(rest, events: events, listed: listed)
        var roots = prune(forest, isRoot: true)
        if mergeBySubject {
            roots = mergeRootsBySubject(roots)
        }
        let posted = Dictionary(
            lists.values.joined().compactMap { message in message.messageID.map { ($0, message) } },
            uniquingKeysWith: { first, _ in first }
        )
        let threads = joinMeetings(roots).flatMap {
            makeThreads($0, account: account, sentMailbox: sentMailbox)
        }.map { thread in
            guard thread.context == nil,
                  let first = thread.messages.first,
                  let answered = ([first.inReplyTo].compactMap { $0 } + first.references.reversed())
                      .lazy.compactMap({ posted[$0] }).first
            else { return thread }
            var answering = thread
            answering.context = answered
            return answering
        }
        var heldIn: [String: [Message]] = [:]
        var listOf: [String: String] = [:]
        for (list, messages) in lists {
            for message in messages {
                if let id = message.messageID, !id.isEmpty {
                    listOf[id] = list
                } else {
                    heldIn[list, default: []].append(message)
                }
            }
        }
        for message in held {
            guard let list = message.messageID.flatMap({ listOf[$0] }) else { continue }
            heldIn[list, default: []].append(message)
        }
        return joinOrphans(threads, held: Set(messages.compactMap(\.messageID)), account: account, sentMailbox: sentMailbox)
            + lists.map { list, messages in
                makeListThread(
                    listID: list,
                    messages: messages,
                    held: heldIn[list] ?? [],
                    account: account,
                    sentMailbox: sentMailbox
                )
            }
    }

    private static func refusingPostingAddresses(of people: Set<String>, in held: [Message], sent: SentByUser) -> [Message] {
        func id(_ message: Message) -> String? {
            message.messageID.flatMap { $0.isEmpty ? nil : $0 }
        }
        let listed = Set(held.filter { $0.mailingList != nil }.compactMap(id))
        let writers = Set(held.compactMap { message -> String? in
            guard message.mailingList == nil, let from = message.from,
                  id(message).map({ !sent.contains($0) && !listed.contains($0) }) ?? true
            else { return nil }
            return TrustText.addressKey(from.address)
        })
        return held.map { message in
            var message = message
            if let post = message.mailingList?.post {
                let key = TrustText.addressKey(post)
                if people.contains(key) || writers.contains(key) { message.mailingList?.post = nil }
            }
            return message
        }
    }

    /// The copy shown and judged: Sent, then INBOX, then the first held.
    private static func withoutDuplicates(_ messages: [Message], sentMailbox: String?) -> [Message] {
        func rank(_ message: Message) -> Int {
            switch message.mailboxName {
            case let name? where name == sentMailbox: 0
            case let name? where name.caseInsensitiveCompare("INBOX") == .orderedSame: 1
            default: 2
            }
        }
        var kept: [String: Int] = [:]
        for (index, message) in messages.enumerated() {
            guard let id = message.messageID, !id.isEmpty else { continue }
            if let held = kept[id], rank(messages[held]) <= rank(message) { continue }
            kept[id] = index
        }
        return messages.enumerated().compactMap { index, message in
            guard let id = message.messageID, !id.isEmpty else { return message }
            return kept[id] == index ? message : nil
        }
    }

    private static func meetingEvents(_ messages: [Message]) -> [String?] {
        var earliest: [String: Message] = [:]
        for message in messages {
            guard let uid = message.invite?.uid, !uid.isEmpty else { continue }
            if let known = earliest[uid], !earlier(message, known) { continue }
            earliest[uid] = message
        }
        return messages.map { message in
            guard let invite = message.invite,
                  let first = earliest[invite.uid]?.invite,
                  belongs(invite, from: message.from, to: first) else { return nil }
            return "calendar:\(invite.uid)"
        }
    }

    private static func belongs(_ invite: Invite, from sender: Participant?, to first: Invite) -> Bool {
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        let organizers = (first.organizer?.address, invite.organizer?.address)
        guard invite.isAnswer else {
            guard case let (a?, b?) = organizers else { return false }
            return same(a, b)
        }
        if case let (a?, b?) = organizers, !same(a, b) { return false }
        guard let sender else { return false }
        return first.attendees.contains { same($0.address, sender.address) }
    }

    private static func earlier(_ a: Message, _ b: Message) -> Bool {
        func key(_ message: Message) -> (Double, Int, String, Int, String, Int64) {
            (message.date?.timeIntervalSince1970 ?? .infinity,
             message.messageID == nil ? 0 : 1, message.messageID ?? "",
             message.mailboxName == nil ? 0 : 1, message.mailboxName ?? "",
             message.uid.map(Int64.init) ?? -1)
        }
        return key(a) < key(b)
    }

    private static func joinMeetings(_ roots: [Container]) -> [[Container]] {
        var parent = Array(roots.indices)
        func find(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { index = parent[index] }
            return index
        }
        var owner: [String: Int] = [:]
        for (index, root) in roots.enumerated() {
            for event in events(under: root) {
                if let other = owner[event] {
                    let (joining, into) = (find(index), find(other))
                    parent[joining] = into
                } else {
                    owner[event] = index
                }
            }
        }
        var groups: [Int: [Container]] = [:]
        var order: [Int] = []
        for index in roots.indices {
            let group = find(index)
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append(roots[index])
        }
        return order.map { groups[$0] ?? [] }
    }

    private static func events(under container: Container) -> [String] {
        [container.event].compactMap { $0 } + container.children.flatMap(events(under:))
    }

    // MARK: - Replies that lost their threading headers

    /// How far back a conversation's last message may be for a reply that lost
    /// its threading headers to join it.
    static let orphanWindow: TimeInterval = 30 * 24 * 60 * 60

    /// Join each conversation that begins with a reply whose threading headers
    /// name nothing held to the conversation it most likely answers: the one
    /// whose title equals the reply's subject without prefixes, whose members
    /// are exactly the reply's people (the account's own addresses aside), and
    /// which had a message in the 30 days before it. A forward, or a message
    /// with no reply prefix, starts a conversation of its own.
    private static func joinOrphans(_ threads: [Thread], held: Set<String>, account: TrustAccount, sentMailbox: String?) -> [Thread] {
        func people(_ thread: Thread) -> Set<String> {
            Set(thread.participants.map { $0.address.lowercased() }.filter { !account.owns($0) })
        }
        var joined = threads
        while let (orphan, target) = joined.indices.lazy.compactMap({ index -> (Int, Int)? in
            let thread = joined[index]
            guard thread.context == nil,
                  let first = thread.messages.first,
                  let date = first.date,
                  Subject.isReply(first.subject ?? ""),
                  ([first.inReplyTo].compactMap { $0 } + first.references).allSatisfy({ !held.contains($0) })
            else { return nil }
            let name = Subject.normalized(first.subject ?? "")
            guard !name.isEmpty else { return nil }
            let since = date.addingTimeInterval(-orphanWindow)
            let candidates = joined.indices.filter { other in
                other != index
                    && joined[other].subject.caseInsensitiveCompare(name) == .orderedSame
                    && people(joined[other]) == people(thread)
            }
            let best = candidates.compactMap { other -> (Date, Int)? in
                let newest = joined[other].messages.compactMap(\.date).filter { $0 >= since && $0 <= date }.max()
                return newest.map { ($0, other) }
            }.max { $0.0 < $1.0 }
            return best.map { (index, $0.1) }
        }).first {
            let into = joined[target]
            let merged = makeThread(
                id: into.id,
                messages: (into.messages + joined[orphan].messages).chronological(sentMailbox: sentMailbox),
                context: into.context
            )
            joined[target] = merged
            joined.remove(at: orphan)
        }
        return joined
    }

    // MARK: - Mailing lists

    private static func partitionLists(
        _ messages: [Message],
        events: [String?],
        held: [Message]
    ) -> (lists: [String: [Message]], rest: [Message], restEvents: [String?]) {
        var posts: [String: String] = [:]
        for message in held {
            if let list = message.mailingList, let post = list.post { posts[post] = list.id }
        }
        func directList(_ message: Message) -> String? {
            message.mailingList?.id
                ?? (message.to + message.cc).lazy.compactMap({ posts[$0.address.lowercased()] }).first
        }
        var eventLists: [String: (message: Message, list: String)] = [:]
        for (message, event) in zip(messages, events) {
            guard let event, let list = directList(message) else { continue }
            if let known = eventLists[event], !earlier(message, known.message) { continue }
            eventLists[event] = (message, list)
        }
        var placed = zip(messages, events).map { message, event in
            directList(message) ?? event.flatMap { eventLists[$0]?.list }
        }
        var listed: [String: String] = [:]
        for (message, list) in zip(messages, placed) {
            if let id = message.messageID, let list { listed[id] = list }
        }
        // A reaction goes to the post's author, not the list, but stays with the post.
        for (index, message) in messages.enumerated() where placed[index] == nil && message.isReaction {
            placed[index] = message.inReplyTo.flatMap { listed[$0] }
        }
        var lists: [String: [Message]] = [:]
        var rest: [Message] = []
        var restEvents: [String?] = []
        for ((message, event), list) in zip(zip(messages, events), placed) {
            if let listID = list {
                lists[listID, default: []].append(message)
            } else {
                rest.append(message)
                restEvents.append(event)
            }
        }
        return (lists, rest, restEvents)
    }

    /// One conversation for one list: every message in time order, titled by
    /// `listTitle` over every copy held, with the posting address left out of
    /// its members.
    private static func makeListThread(
        listID: String,
        messages: [Message],
        held: [Message],
        account: TrustAccount,
        sentMailbox: String?
    ) -> Thread {
        let ordered = messages.chronological(sentMailbox: sentMailbox)
        let list = held.chronological(sentMailbox: sentMailbox).reversed().lazy.compactMap(\.mailingList).first
            ?? MailingList(id: listID, name: listID)
        var thread = makeThread(id: "list:\(listID)", messages: ordered, context: nil)
        thread.subject = listTitle(
            held: held.map { trustMessage($0, sentMailbox: sentMailbox) },
            id: listID,
            account: account
        )
        if let post = list.post {
            thread.participants.removeAll { $0.address.lowercased() == post }
        }
        return thread
    }

    private static func trustMessage(_ message: Message, sentMailbox: String?) -> TrustMessage {
        TrustMessage(
            id: message.messageID.flatMap { $0.isEmpty ? nil : $0 },
            from: message.from.map { TrustPerson(address: $0.address) },
            date: message.date?.timeIntervalSince1970 ?? 0,
            mailingList: message.mailingList.map { TrustMailingList(id: $0.id, name: $0.name, post: $0.post) },
            inSent: message.inSent || (sentMailbox != nil && message.mailboxName == sentMailbox)
        )
    }

    // MARK: - JWZ container tree

    /// A node in the threading tree. May hold a real message or stand in for one
    /// we only know about because something referenced it.
    private final class Container {
        var message: Message?
        var event: String?
        weak var parent: Container?
        var children: [Container] = []
        /// The id this container is keyed by. For keyed containers it is a real
        /// Message-ID (possibly of a message we never received); for anonymous
        /// ones it is a synthetic, non-shared marker.
        let key: String
        /// Whether `key` is a real, shareable Message-ID.
        let keyed: Bool

        init(key: String, keyed: Bool) {
            self.key = key
            self.keyed = keyed
        }
    }

    /// Is `ancestor` somewhere above `node` in the tree? Used to refuse links
    /// that would create a cycle.
    private static func isAncestor(_ ancestor: Container, of node: Container) -> Bool {
        var p = node.parent
        while let cur = p {
            if cur === ancestor { return true }
            p = cur.parent
        }
        return false
    }

    /// Step 1: build the container forest from the messages.
    private static func buildForest(_ messages: [Message], events: [String?], listed: Set<String>) -> [Container] {
        var idTable: [String: Container] = [:]
        var all: [Container] = []
        var anonCounter = 0

        func keyedContainer(_ id: String) -> Container {
            if let existing = idTable[id] { return existing }
            let c = Container(key: id, keyed: true)
            idTable[id] = c
            all.append(c)
            return c
        }

        func anonContainer(_ reason: String) -> Container {
            let c = Container(key: "\(reason):\(anonCounter)", keyed: false)
            anonCounter += 1
            all.append(c)
            return c
        }

        for (message, event) in zip(messages, events) {
            // 1A: find or make the container for this message.
            let this: Container
            if let mid = message.messageID, !mid.isEmpty {
                if let existing = idTable[mid] {
                    existing.message = message
                    this = existing
                } else {
                    let c = keyedContainer(mid)
                    c.message = message
                    this = c
                }
            } else {
                let c = anonContainer("anon")
                c.message = message
                this = c
            }

            this.event = event

            // 1B: link the ancestry chain together, oldest -> newest.
            let chain = ancestry(of: message, after: listed)
            var prev: Container?
            for refID in chain {
                let rc = keyedContainer(refID)
                if let prev,
                   rc.parent == nil,
                   rc !== prev,
                   !isAncestor(rc, of: prev) {
                    rc.parent = prev
                    prev.children.append(rc)
                }
                prev = rc
            }

            // 1C: the last ancestry element is this message's parent. Trust the
            // real message over any parent we presumed earlier, unless that
            // would form a cycle.
            if let newParent = prev, newParent !== this, !isAncestor(this, of: newParent) {
                this.parent?.children.removeAll { $0 === this }
                this.parent = newParent
                newParent.children.append(this)
            }
        }

        return all.filter { $0.parent == nil }
    }

    /// The ancestry chain for a message: its References, with In-Reply-To
    /// appended when it adds a parent References omitted (some mailers send
    /// In-Reply-To but no References), newer than the last mailing-list message
    /// it names. An answer sent off a list is private to the post it answers, so
    /// the list's own thread never joins it to other off-list answers.
    private static func ancestry(of message: Message, after listed: Set<String>) -> [String] {
        var chain = message.references.filter { !$0.isEmpty }
        if let irt = message.inReplyTo, !irt.isEmpty, chain.last != irt {
            chain.append(irt)
        }
        if let last = chain.lastIndex(where: listed.contains) {
            chain.removeFirst(last + 1)
        }
        return chain
    }

    // MARK: - Pruning

    /// Step 4: drop containers that hold no message and contribute no structure,
    /// promoting real children up so threads don't gain phantom levels.
    private static func prune(_ containers: [Container], isRoot: Bool) -> [Container] {
        var result: [Container] = []
        for c in containers {
            c.children = prune(c.children, isRoot: false)

            if c.message == nil && c.children.isEmpty {
                continue // empty and childless: gone.
            }
            if c.message == nil && !isRoot {
                // Empty interior node: splice its children into this level.
                for child in c.children { child.parent = c.parent }
                result.append(contentsOf: c.children)
                continue
            }
            // Keep: has a message, or is an empty root standing in for a
            // conversation whose original message we never received. We keep
            // empty roots (rather than promoting a child, as JWZ does for tree
            // display) so the thread's identity stays anchored to the referenced
            // Message-ID and never shifts if that root message arrives later.
            result.append(c)
        }
        return result
    }

    // MARK: - Optional subject grouping

    /// Step 5 (opt-in): merge root threads that share a normalized subject under
    /// a synthetic parent. Conservative is still imperfect; see the file note.
    private static func mergeRootsBySubject(_ roots: [Container]) -> [Container] {
        var bySubject: [String: Container] = [:]
        var order: [String] = []
        var merged: [Container] = []

        for root in roots {
            let subject = Subject.normalized(rootSubject(root) ?? "")
            guard !subject.isEmpty else { merged.append(root); continue }
            if let group = bySubject[subject] {
                root.parent = group
                group.children.append(root)
            } else {
                let group = Container(key: "subj:\(subject)", keyed: false)
                group.children.append(root)
                root.parent = group
                bySubject[subject] = group
                order.append(subject)
            }
        }
        for subject in order {
            let group = bySubject[subject]!
            // A lone group is just its single child; unwrap it.
            merged.append(group.children.count == 1 ? group.children[0] : group)
        }
        for m in merged where m.parent != nil { m.parent = nil }
        return merged
    }

    // MARK: - Thread assembly

    private static func makeThreads(_ roots: [Container], account: TrustAccount, sentMailbox: String?) -> [Thread] {
        let held = roots.map { root -> [Message] in
            var collected: [Message] = []
            collect(root, into: &collected)
            return collected.chronological(sentMailbox: sentMailbox)
        }
        let messages = held.joined().chronological(sentMailbox: sentMailbox)
        let earliest = held.firstIndex { $0.contains { $0.id == messages.first?.id } } ?? 0
        let mainID = threadID(for: roots[earliest], messages: held[earliest])
        let branches = Branches(messages, account: account)
        return branches.order.map { branch in
            let own = messages.indices.filter { branches.resolved[$0] == branch }.map { messages[$0] }
            switch branch {
            case .main:
                return makeThread(id: mainID, messages: own, context: nil)
            case .from(let start):
                let context = branches.parents[start].map { messages[$0] }
                return makeThread(id: "\(mainID)/\(messages[start].id)", messages: own, context: context)
            }
        }
    }

    private static func makeThread(id: String, messages: [Message], context: Message?) -> Thread {
        let subject = Subject.normalized(
            (messages + [context].compactMap { $0 }).first { ($0.subject?.isEmpty == false) }?.subject ?? ""
        )
        // A reaction shouldn't bump the conversation in the inbox: sort by the
        // newest chat message. Fall back to all messages so a thread that is
        // somehow only reactions (its target arrived outside the synced window)
        // still gets a date rather than sinking to the bottom.
        let chatDates = messages.filter { !$0.isReaction }.compactMap(\.date)
        let lastActivity = chatDates.max() ?? messages.compactMap(\.date).max()

        var seen = Set<String>()
        var participants: [Participant] = []
        for message in messages {
            for p in ([message.from].compactMap { $0 } + message.to + message.cc) where seen.insert(p.address).inserted {
                participants.append(p)
            }
        }

        return Thread(
            id: id,
            subject: subject,
            messages: messages,
            participants: participants,
            lastActivity: lastActivity,
            context: context
        )
    }

    // MARK: - Private replies

    /// Which conversation each message of a thread belongs to. A reply starts its
    /// own when it shares no one with the message it answers (a reply to a Bcc'd
    /// or relayed message), or when it narrows a group down to one person; the
    /// account's own addresses don't count. Its replies follow it by the same
    /// rule, and everything else stays in the thread, as do reactions and
    /// messages about a meeting.
    private struct Branches {
        enum Branch: Hashable {
            case main
            case from(Int)
        }

        let parents: [Int?]
        private(set) var resolved: [Branch?]
        private(set) var order: [Branch] = []

        init(_ messages: [Message], account: TrustAccount) {
            var position: [String: Int] = [:]
            for (index, message) in messages.enumerated() {
                if let mid = message.messageID, !mid.isEmpty, position[mid] == nil { position[mid] = index }
            }
            parents = messages.enumerated().map { index, message in
                ([message.inReplyTo].compactMap { $0 } + message.references.reversed())
                    .compactMap { position[$0] }
                    .first { $0 != index }
            }
            resolved = Array(repeating: nil, count: messages.count)
            let audiences = messages.map { Self.audience(of: $0, account: account) }
            for index in messages.indices {
                var visiting: Set<Int> = []
                _ = resolve(index, messages: messages, audiences: audiences, visiting: &visiting)
            }
            for branch in resolved.compactMap({ $0 }) where !order.contains(branch) {
                order.append(branch)
            }
        }

        private mutating func resolve(
            _ index: Int,
            messages: [Message],
            audiences: [Set<String>],
            visiting: inout Set<Int>
        ) -> Branch {
            if let known = resolved[index] { return known }
            let branch: Branch
            if let parent = parents[index], !visiting.contains(parent) {
                let message = messages[index]
                if !message.isReaction, message.invite?.isAnswer != true,
                   Self.splitsOff(audiences[index], from: audiences[parent]) {
                    branch = .from(index)
                } else {
                    visiting.insert(index)
                    branch = resolve(parent, messages: messages, audiences: audiences, visiting: &visiting)
                }
            } else {
                branch = .main
            }
            resolved[index] = branch
            return branch
        }

        private static func splitsOff(_ reply: Set<String>, from parent: Set<String>) -> Bool {
            !reply.isEmpty && (reply.isDisjoint(with: parent) || (reply.count == 1 && parent.count > 1))
        }

        private static func audience(of message: Message, account: TrustAccount) -> Set<String> {
            Set(([message.from].compactMap { $0 } + message.to + message.cc).map(\.address).filter { !account.owns($0) })
        }
    }

    private static func collect(_ c: Container, into messages: inout [Message]) {
        if let m = c.message { messages.append(m) }
        for child in c.children { collect(child, into: &messages) }
    }

    /// Stable thread identity. Prefer the root's real Message-ID, even if the
    /// root message itself was never received (its key is the id everything
    /// references), then the earliest message's id.
    private static func threadID(for root: Container, messages: [Message]) -> String {
        if let mid = root.message?.messageID, !mid.isEmpty { return "mid:\(mid)" }
        if root.keyed { return "mid:\(root.key)" }
        return messages.first?.id ?? root.key
    }

    private static func rootSubject(_ root: Container) -> String? {
        if let s = root.message?.subject { return s }
        var stack = root.children
        while let c = stack.popLast() {
            if let s = c.message?.subject { return s }
            stack.append(contentsOf: c.children)
        }
        return nil
    }
}
