// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import XCTest
@testable import ZirbeTrust

extension Runners {
    static let listTitles: Runner = { testCase, check in
        let sender = { (json: JSON) throws -> TrustMessage in
            guard json == .null || json.string != nil else {
                throw CaseError(description: "\(testCase.name) holds \(json.text) where a sender belongs")
            }
            return TrustMessage(from: json.string.map { TrustPerson(address: $0) })
        }
        let deciding = try testCase.field("deciding")
        let posted = try testCase.field("posted_from").array ?? []
        check.equal("title", listTitle(
            name: try testCase.string("name"),
            id: try testCase.string("id"),
            deciding: deciding == .null ? nil : try sender(deciding["from"]),
            listed: try posted.map(sender)
        ))
    }

    static let listConversations: Runner = { testCase, check in
        let messages = try (testCase.field("messages").array ?? []).map { try trustMessage($0, in: testCase) }
        guard !messages.contains(where: \.isReaction) else {
            throw CaseError(description: "\(testCase.name) holds a reaction, which the runner does not place")
        }
        let account = TrustAccount(address: try testCase.string("account"), name: "")
        let people = Set(try testCase.strings("people").map(TrustText.addressKey))
        let found = listConversationsFound(messages, account: account, people: people)
        check.equal("titles", found.map(\.title))
        check.equal("lists", found.map { list in
            JSON.object(["title": list.title.json, "post": list.post.json, "messages": list.messages.json])
        })
    }
}

struct ListConversation {
    var title: String
    var post: String?
    var messages: Int
}

func listConversationTitles(_ messages: [TrustMessage], account: TrustAccount) -> [String] {
    listConversationsFound(messages, account: account, people: []).map(\.title)
}

func listConversationsFound(_ messages: [TrustMessage], account: TrustAccount, people: Set<String>) -> [ListConversation] {
    let sent = SentByUser(messages, account: account)
    var messages = messages.map { message in
        var message = message
        if sent.contains(message.id) { message.mailingList = nil }
        return message
    }
    let listedIDs = Set(messages.filter { $0.mailingList != nil }.compactMap(\.id))
    let writers = Set(messages.compactMap { message -> String? in
        guard message.mailingList == nil, let from = message.from,
              message.id.map({ !sent.contains($0) && !listedIDs.contains($0) }) ?? true else { return nil }
        return TrustText.addressKey(from.address)
    })
    for index in messages.indices {
        if let post = messages[index].mailingList?.post, people.contains(TrustText.addressKey(post)) || writers.contains(TrustText.addressKey(post)) {
            messages[index].mailingList?.post = nil
        }
    }
    var posts: [(post: String, id: String)] = []
    for list in messages.compactMap(\.mailingList) {
        guard let post = list.post else { continue }
        posts.removeAll { Hosts.same($0.post, post) }
        posts.append((post, list.id))
    }
    var placed = messages.map { message in
        message.mailingList?.id ?? (message.to + message.cc).lazy.compactMap { person in
            posts.first { Hosts.same($0.post, TrustText.lowercased(person.address)) }?.id
        }.first
    }
    let sameID = { (a: TrustMessage, b: TrustMessage) in a.id.map { Array($0.utf8) } == b.id.map { Array($0.utf8) } }
    for (index, message) in messages.enumerated() where sent.contains(message.id) {
        if let copy = messages.indices.last(where: { messages[$0].inSent && sameID(messages[$0], message) }) {
            placed[index] = placed[copy]
        }
    }
    var lists: [(id: String, held: [TrustMessage])] = []
    for (message, id) in zip(messages, placed) {
        guard let id else { continue }
        if let at = lists.firstIndex(where: { Hosts.same($0.id, id) }) {
            lists[at].held.append(message)
        } else {
            lists.append((id, [message]))
        }
    }
    let latest = { (held: [TrustMessage]) in newest(held)?.date ?? 0 }
    return lists
        .sorted { latest($0.held) != latest($1.held) ? latest($0.held) > latest($1.held) : TrustText.precedes($0.id, $1.id) }
        .map { list in
            ListConversation(
                title: listTitle(held: list.held, id: list.id, account: account),
                post: newest(list.held.filter { $0.mailingList != nil })?.mailingList?.post,
                messages: Set(list.held.compactMap(\.id)).count + list.held.filter { $0.id == nil }.count
            )
        }
}

private let me = "me@example.org"
private let account = TrustAccount(address: me, name: "")

private func message(_ id: String, _ refs: [String], _ from: String, _ minute: Double) -> TrustMessage {
    TrustMessage(
        id: "<\(id)>",
        from: TrustPerson(address: from),
        to: [TrustPerson(address: me)],
        subject: refs.isEmpty ? "Lunch" : "Re: Lunch",
        date: minute * 60
    )
}

private func addressed(_ message: TrustMessage, _ to: [String]) -> TrustMessage {
    var message = message
    message.to = to.map { TrustPerson(address: $0) }
    return message
}

private func listed(_ message: TrustMessage) -> TrustMessage {
    var message = message
    message.mailingList = TrustMailingList(id: "hiking.example.org", name: "Hiking Club", post: "hiking@example.org")
    return message
}

private func posted(_ id: String, _ from: String, _ minute: Double, _ name: String, _ listID: String) -> TrustMessage {
    var message = message(id, [], from, minute)
    message.mailingList = TrustMailingList(id: listID, name: name, post: "list@\(listID)")
    return message
}

private func sent(_ message: TrustMessage) -> TrustMessage {
    var message = message
    message.inSent = true
    return message
}

private func delivered(_ message: TrustMessage) -> TrustMessage {
    var message = message
    message.inSent = false
    return message
}

private func titles(_ messages: [TrustMessage]) -> [String] {
    listConversationTitles(messages, account: account)
}

private func title(from: String, name: String, id: String) -> String {
    var message = message("a", [], from, 1)
    message.mailingList = TrustMailingList(id: id, name: name)
    return titles([message])[0]
}

final class ListTitleTests: XCTestCase {
    func testAMailingListReadsAsOneConversationNamedForTheList() {
        let first = addressed(listed(message("a", [], "ana@example.com", 1)), ["hiking@example.org"])
        let unrelated = addressed(listed(message("b", [], "ben@example.com", 2)), ["hiking@example.org"])
        let mine = addressed(message("c", ["a"], me, 3), ["hiking@example.org"])
        XCTAssertEqual(titles([first, unrelated, mine]), ["Hiking Club"])
    }

    func testAListCallingItselfABrandIsTitledByItsSendersDomain() {
        XCTAssertEqual(title(from: "alerts@mail.evil.example", name: "DocuSign", id: "alerts.evil.example"), "evil.example")
        XCTAssertEqual(title(from: "alerts@evil.example", name: "DocuSign", id: "docusign.com"), "evil.example")
        XCTAssertEqual(title(from: "alerts@xn--bcher-kva.example", name: "DocuSign", id: "docusign.com"), "b\u{FC}cher.example")
        XCTAssertEqual(title(from: "news@docusign.com", name: "DocuSign", id: "news.docusign.com"), "DocuSign")
    }

    func testAListWithoutANameIsTitledByItsIDShownReadable() {
        XCTAssertEqual(
            title(from: "news@xn--bcher-kva.example", name: "news.xn--bcher-kva.example", id: "news.xn--bcher-kva.example"),
            "news.b\u{FC}cher.example"
        )
    }

    func testABrandNamedListIsJudgedByItsNewestPosterOtherThanTheUser() {
        let other = posted("a", "ana@contoso.example", 1, "Outlook Users", "outlook.groups.example")
        let copy = sent(addressed(message("b", [], me, 2), ["list@outlook.groups.example"]))
        let arrived = delivered(posted("b", me, 2, "Outlook Users", "outlook.groups.example"))
        XCTAssertEqual(titles([other, copy, arrived]), ["contoso.example"])
    }

    func testABrandNamedListKeepsItsNameOnceTheBrandPostedToIt() {
        XCTAssertEqual(
            titles([
                posted("a", "news@microsoft.com", 1, "Outlook Users", "outlook.groups.example"),
                posted("b", "ana@gmail.com", 2, "Outlook Users", "outlook.groups.example"),
            ]),
            ["Outlook Users"]
        )
    }

    func testAListNamingTwoBrandsKeepsItsNameOnlyOnceBothPostedToIt() {
        let poster = { (id: String, from: String, minute: Double) in
            posted(id, from, minute, "Microsoft PayPal", "deals.groups.example")
        }
        XCTAssertEqual(titles([poster("a", "news@microsoft.com", 1), poster("b", "ana@gmail.com", 2)]), ["gmail.com"])
        XCTAssertEqual(
            titles([poster("a", "news@microsoft.com", 1), poster("b", "service@paypal.com", 2), poster("c", "ana@gmail.com", 3)]),
            ["Microsoft PayPal"]
        )
        XCTAssertEqual(titles([poster("a", "news@microsoft.com", 1), poster("b", "service@paypal.com", 2)]), ["Microsoft PayPal"])
    }

    func testABrandNamedListKeepsItsNameOnlyForASenderWhoseAddressDrawsNoWarning() {
        let title = { (from: String) in
            titles([
                posted("a", "service@paypal.com", 1, "PayPal Deals", "deals.example"),
                posted("b", from, 2, "PayPal Deals", "deals.example"),
            ])[0]
        }
        XCTAssertEqual(title("ana@gmail.com"), "PayPal Deals")
        XCTAssertEqual(title("ana@pay\u{200B}pal.com"), "pay<U+200B>pal.com")
        XCTAssertEqual(title("ana@paypa1.com"), "paypa1.com")
        XCTAssertEqual(title("ana@xn--ktzen-4ve.com"), "xn--ktzen-4ve.com")
        XCTAssertEqual(title("j\u{043E}e@example.com"), "example.com")
    }

    func testANamedListWhoseSenderIsUnknownIsTitledByItsID() {
        var message = posted("a", "x@evil.example", 1, "PayPal", "x.evil.example")
        message.from = nil
        XCTAssertEqual(titles([message]), ["x.evil.example"])
    }

    func testAListKeepsItsNameWhenTheUsersSentCopyIsTheOneShown() {
        let other = addressed(listed(message("z", [], "ana@example.com", 0)), ["hiking@example.org"])
        let copy = sent(addressed(message("a", [], me, 1), ["hiking@example.org"]))
        XCTAssertEqual(titles([other, copy, delivered(listed(copy))]), ["Hiking Club"])
    }

    func testTheUsersOwnPostIsTheDecidingMessageUntilItsSentCopyIsHeld() {
        let post = posted("a", me, 1, "PayPal", "x.evil.example")
        XCTAssertEqual(titles([post]), ["example.org"])
        XCTAssertEqual(titles([sent(post)]), [])
        var otherID = sent(addressed(message("b", [], me, 1), ["list@x.evil.example"]))
        otherID.id = "<other>"
        XCTAssertEqual(titles([post, otherID]), ["example.org"])
        var noID = post
        noID.id = nil
        XCTAssertEqual(titles([sent(noID)]), ["example.org"])
    }

    func testTheDecidingMessageIsTheLastOfTheNewestWhenTwoShareADate() {
        let first = posted("a", "ana@gmail.com", 1, "PayPal Deals", "deals.example")
        let second = posted("b", "service@paypal.com", 1, "PayPal Deals", "deals.example")
        XCTAssertEqual(newest(listMessages([first, second], account: account))?.id, "<b>")
        XCTAssertEqual(newest(listMessages([second, first], account: account))?.id, "<a>")
    }

    func testAMessageIDMatchesItsSentCopyByItsBytes() {
        let post = posted("caf\u{E9}", me, 1, "PayPal", "x.evil.example")
        var copy = sent(addressed(message("cafe\u{301}", [], me, 1), ["list@x.evil.example"]))
        XCTAssertEqual(newest(listMessages([post, copy], account: account))?.id, "<caf\u{E9}>")
        copy.id = post.id
        XCTAssertNil(newest(listMessages([post, copy], account: account)))
    }

    func testANameEqualToItsIDOnlyByCanonicalEquivalenceIsAName() {
        let deciding = TrustMessage(from: TrustPerson(address: "ana@example.com"))
        let kelvin = "\u{212A}elvin"
        XCTAssertEqual(Array(listTitle(name: kelvin, id: "Kelvin", deciding: deciding, listed: [deciding]).utf8), Array(kelvin.utf8))
        XCTAssertEqual(listTitle(name: "Kelvin", id: "Kelvin", deciding: deciding, listed: [deciding]), "kelvin")
    }

    func testABrandTheSenderOwnsNeedsNoPostOfItsOwn() {
        let deciding = TrustMessage(from: TrustPerson(address: "service@paypal.com"))
        let microsoft = TrustMessage(from: TrustPerson(address: "news@microsoft.com"))
        XCTAssertEqual(listTitle(name: "Microsoft PayPal", id: "deals.example", deciding: deciding, listed: [microsoft]), "Microsoft PayPal")
        XCTAssertEqual(listTitle(name: "Microsoft PayPal", id: "deals.example", deciding: deciding, listed: []), "paypal.com")
    }

    func testNoCopyOfAMessageTheUserSentGivesAList() {
        let post = posted("a", "ana@evil.example", 1, "PayPal", "x.evil.example")
        let copy = sent(addressed(message("a", [], me, 1), ["list@x.evil.example"]))
        XCTAssertEqual(titles([post, copy]), [])
        let other = posted("b", "ana@example.com", 0, "Hiking Club", "x.evil.example")
        XCTAssertEqual(titles([other, post, copy]), ["Hiking Club"])
    }

    func testAHeldListIsNamedByTheLastOfItsNewestPosts() {
        let first = posted("a", "news@garden.example", 2, "Garden Club", "garden.example")
        let second = posted("b", "news@garden.example", 2, "Garden News", "garden.example")
        let older = posted("c", "news@garden.example", 1, "Old Name", "garden.example")
        XCTAssertEqual(listTitle(held: [first, second, older], id: "garden.example", account: account), "Garden News")
        XCTAssertEqual(listTitle(held: [delivered(message("d", [], "x@garden.example", 3))], id: "garden.example", account: account), "garden.example")
    }
}
