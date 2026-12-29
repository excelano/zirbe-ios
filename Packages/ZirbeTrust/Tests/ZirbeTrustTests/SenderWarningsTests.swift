// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import XCTest
@testable import ZirbeTrust

extension Runners {
    static let oneEdit: Runner = { testCase, check in
        check.equal("one_edit", ZirbeTrust.oneEdit(try testCase.string("a"), try testCase.string("b")))
    }

    static let lookAlike: Runner = { testCase, check in
        let targets = try targetSet(testCase)
        check.equal("like", targets.lookAlike(try testCase.string("domain")))
    }

    static let nameWarnings: Runner = { testCase, check in
        let found = ZirbeTrust.nameWarnings(name: try testCase.string("name"), address: try testCase.string("address"))
        check.equal("warnings", found.map(warningJSON))
    }

    static let warningTexts: Runner = { testCase, check in
        let warning = try senderWarning(.object(testCase.fields), in: testCase)
        check.equal("text", warning.text)
        check.equal("kind", warning.kind)
    }

    static let subjects: Runner = { testCase, check in
        let subject = try testCase.string("subject")
        check.equal("normalized", Subject.normalized(subject))
        check.equal("is_reply", Subject.isReply(subject))
    }

    static let senderWarnings: Runner = { testCase, check in
        guard try testCase.string("mine") == "in_sent" else {
            throw CaseError(description: "\(testCase.name) judges mine by a rule the runner does not know")
        }
        let own = try testCase.strings("own")
        let known = try testCase.strings("known")
        let account = try testCase.string("account")
        let inputs = try testCase.field("messages").array ?? []
        let found = home(account: TrustAccount(address: account, name: ""), messages: try inputs.map { try trustMessage($0, in: testCase) })
        check.equal("homes", found.map { [account: $0] } ?? [:])
        let judge = Judge(
            known: { address in known.contains { Hosts.same($0, address) } },
            own: { address in own.contains { TrustAccount(address: $0, name: "").owns(address) } },
            mine: \.inSent,
            writtenTo: try testCase.strings("written_to"),
            targets: try targetSet(testCase),
            home: { _ in found }
        )
        let held = try testCase.field("conversation")
        guard let described = held.object else {
            check.equal("conversation", JSON.null)
            return
        }
        let messageJSON = described["messages"]?.array ?? []
        for message in messageJSON {
            var input = message.object ?? [:]
            input["mine"] = nil
            input["warnings"] = nil
            guard inputs.contains(.object(input)) else {
                throw CaseError(description: "\(testCase.name) threads a message its input does not have")
            }
        }
        let conversation = TrustConversation(
            id: testCase.name,
            members: try (described["members"]?.array ?? []).map { TrustPerson(address: try string($0, in: testCase)) },
            messages: try messageJSON.map { try trustMessage($0, in: testCase) }
        )
        let judgedWarnings = judge.warnings(in: conversation)
        var judged = described
        judged["messages"] = .array(zip(messageJSON, zip(conversation.messages, judgedWarnings)).map { message, pair in
            var fields = message.object ?? [:]
            fields["mine"] = .bool(pair.0.inSent)
            fields["warnings"] = pair.1.map(warningJSON).json
            return .object(fields)
        })
        check.equal("conversation", JSON.object(judged))
    }

    static let receipts: Runner = { testCase, check in
        check.equal("receipt", Received.receipt(try testCase.strings("received"))?.rawValue)
    }

    static let homes: Runner = { testCase, check in
        let account = TrustAccount(address: try testCase.string("address"), name: "", aliases: try testCase.strings("aliases"))
        let messages = try (try testCase.field("messages").array ?? []).map { try trustMessage($0, in: testCase) }
        check.equal("home", home(account: account, messages: messages))
    }

    private static let targetSets = Vectors.shared.targetSets.mapValues { Targets($0) }

    static func targetSet(_ testCase: Case) throws -> Targets {
        let name = try testCase.string("targets")
        guard let targets = targetSets[name] else { throw CaseError(description: "\(testCase.name) names an unknown target set \(name)") }
        return targets
    }

    static func warningJSON(_ warning: SenderWarning) -> JSON {
        var fields: [String: JSON] = ["kind": .string(warning.kind), "text": .string(warning.text)]
        switch warning {
        case .brand(let brand, let domain):
            fields["brand"] = .string(brand)
            fields["domain"] = .string(domain)
        case .invisible, .fakeReply:
            break
        case .addressInName(let domain):
            fields["domain"] = .string(domain)
        case .lookAlike(let domain, let like):
            fields["domain"] = .string(domain)
            fields["like"] = .string(like)
        case .mixedScript(let from):
            fields["from"] = .string(from)
        case .ownDomain(let domain):
            fields["domain"] = .string(domain)
        }
        return .object(fields)
    }

    private static func senderWarning(_ json: JSON, in testCase: Case) throws -> SenderWarning {
        let field = { (key: String) throws -> String in try string(json[key], in: testCase) }
        switch try field("kind") {
        case "Brand": return .brand(brand: try field("brand"), domain: try field("domain"))
        case "Invisible": return .invisible
        case "AddressInName": return .addressInName(domain: try field("domain"))
        case "FakeReply": return .fakeReply
        case "LookAlike": return .lookAlike(domain: try field("domain"), like: try field("like"))
        case "MixedScript": return .mixedScript(from: try field("from"))
        case "OwnDomain": return .ownDomain(domain: try field("domain"))
        case let kind: throw CaseError(description: "\(testCase.name) names no warning \(kind)")
        }
    }

    static func trustMessage(_ json: JSON, in testCase: Case) throws -> TrustMessage {
        let people = { (key: String) throws -> [TrustPerson] in
            try (json[key].array ?? []).map { TrustPerson(address: try string($0, in: testCase)) }
        }
        let from = json["from"].object.map { from in
            TrustPerson(address: from["address"]?.string ?? "", name: from["name"]?.string, claimed: from["claimed"]?.string)
        }
        let list = json["mailing_list"].object.map { list in
            TrustMailingList(id: list["id"]?.string ?? "", name: list["name"]?.string ?? "", post: list["post"]?.string)
        }
        return TrustMessage(
            id: json["message_id"].string,
            from: from,
            to: try people("to"),
            cc: try people("cc"),
            subject: try string(json["subject"], in: testCase),
            date: try date(json["date"], in: testCase),
            isReaction: json["reaction"] != .null,
            isListMail: json["list"].bool ?? false,
            mailingList: list,
            inSent: json["in_sent"].bool ?? false,
            receipt: try json["receipt"].string.map { name in
                guard let receipt = Receipt(rawValue: name) else {
                    throw CaseError(description: "\(testCase.name) names no receipt \(name)")
                }
                return receipt
            }
        )
    }

    private static func date(_ json: JSON, in testCase: Case) throws -> Double {
        guard let text = json.string, let date = ISO8601DateFormatter().date(from: text) else {
            throw CaseError(description: "\(testCase.name) holds \(json.text) where a date belongs")
        }
        return date.timeIntervalSince1970
    }

    static func string(_ json: JSON, in testCase: Case) throws -> String {
        guard let value = json.string else { throw CaseError(description: "\(testCase.name) holds \(json.text) where a string belongs") }
        return value
    }

}

private let me = "me@example.org"

private func message(_ id: String, _ refs: [String], _ from: String, _ minute: Double) -> TrustMessage {
    TrustMessage(
        id: "<\(id)>",
        from: TrustPerson(address: from),
        to: [TrustPerson(address: me)],
        subject: refs.isEmpty ? "Lunch" : "Re: Lunch",
        date: minute * 60
    )
}

private func from(_ name: String, _ address: String) -> TrustMessage {
    var message = message("a", [], address, 1)
    message.from?.name = name
    return message
}

private func stranger() -> TrustMessage {
    var reply = message("b", ["a"], "sam@example.com", 2)
    reply.from?.name = "Sam"
    return reply
}

private let standardTargets = Targets(Brand.all.flatMap(\.domains) + ["example.org", "gmail.com", "mel.org", "b\u{00FC}cher.de"])

private func judged(_ messages: [TrustMessage], known: [String] = [], writtenTo: [String] = [], home: [String]? = nil) -> [SenderWarning] {
    var members: [TrustPerson] = []
    for person in messages.flatMap({ [$0.from].compactMap { $0 } + $0.to + $0.cc }) where person.address != me {
        if !members.contains(where: { $0.address == person.address }) {
            members.append(TrustPerson(address: person.address))
        }
    }
    let judge = Judge(
        known: { known.contains($0) },
        own: { $0 == me },
        mine: \.inSent,
        writtenTo: writtenTo,
        targets: standardTargets,
        home: { _ in home }
    )
    let conversation = TrustConversation(id: "c", members: members, messages: messages)
    return judge.warnings(in: conversation).last ?? []
}

private func judgeOne(_ message: TrustMessage) -> [SenderWarning] {
    judged([message])
}

private func brand(_ brand: String, _ domain: String) -> SenderWarning {
    .brand(brand: brand, domain: domain)
}

private func lookAlike(_ domain: String, _ like: String) -> SenderWarning {
    .lookAlike(domain: domain, like: like)
}

private func mixedScript(_ from: String) -> SenderWarning {
    .mixedScript(from: from)
}

final class SenderWarningsTests: XCTestCase {
    func testMailFromTheOwnDomainReceivedFromOutsideIsWarnedThoughTheSenderIsKnown() {
        var spoof = from("DocuSign", "it@example.org")
        spoof.receipt = .unauthenticated
        let ownDomain = SenderWarning.ownDomain(domain: "example.org")
        XCTAssertEqual(judged([spoof], home: ["example.org"]), [ownDomain, brand("DocuSign", "example.org")])
        XCTAssertEqual(judged([spoof], known: ["it@example.org"], home: ["example.org"]), [ownDomain])
        XCTAssertEqual(judged([spoof]), [brand("DocuSign", "example.org")])
        spoof.receipt = .authenticated
        XCTAssertEqual(judged([spoof], home: ["example.org"]), [brand("DocuSign", "example.org")])
        XCTAssertFalse(ownDomain.clearedByKnowing)
    }

    func testTheOwnDomainIsKnownOnlyOnceTheServerShowsItRecordsSignIns() {
        let account = TrustAccount(address: "me@example.org", name: "", aliases: ["me@gmail.com"])
        var own = from("Me", "me@example.org")
        XCTAssertNil(home(account: account, messages: [own]))
        own.receipt = .authenticated
        XCTAssertEqual(home(account: account, messages: [own]), ["example.org"])
    }

    func testAHiddenCharacterInTheDomainDoesNotMakeItTheBrands() {
        let found = judgeOne(from("PayPal", "x@pay\u{200B}pal.com"))
        XCTAssertTrue(found.contains(brand("PayPal", "pay\u{200B}pal.com")), "\(found)")
        XCTAssertTrue(found.contains(.invisible), "\(found)")
    }

    func testANameIsJudgedOnItsOwnWhoeverSendsIt() {
        XCTAssertEqual(nameWarnings(name: "DocuSign", address: "docs.signing@gmail.com"), [brand("DocuSign", "gmail.com")])
        XCTAssertEqual(nameWarnings(name: "Ana\u{200B} Lopez", address: "ana@example.com"), [.invisible])
        XCTAssertEqual(
            nameWarnings(name: "notices@glenmoor-pay.example", address: "mail@quillmoor.example"),
            [.addressInName(domain: "glenmoor-pay.example")]
        )
        XCTAssertTrue(nameWarnings(name: "Ana Lopez", address: "a\u{200B}na@example.com").isEmpty)
        XCTAssertTrue(nameWarnings(name: "Chase Lee", address: "chase@chase.com").isEmpty)
        XCTAssertTrue(nameWarnings(name: "Ana Lopez", address: "ana@example.com").isEmpty)
    }

    func testABrandWritingFromItsOwnDomainRaisesNothing() {
        XCTAssertTrue(judgeOne(from("Chase", "alerts@alerts.chase.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Chase Lee", "chase@chase.com")).isEmpty)
    }

    func testABrandWritingFromAnotherDomainIsABrandWarning() {
        XCTAssertEqual(judgeOne(from("Chase Lee", "chase@example.com")), [brand("Chase", "example.com")])
        XCTAssertEqual(judgeOne(from("DocuSign", "docs.signing@gmail.com")), [brand("DocuSign", "gmail.com")])
        XCTAssertEqual(judgeOne(from("Office 365 Admin", "admin@example.com")), [brand("Office 365", "example.com")])
        XCTAssertEqual(judgeOne(from("AT&T Billing", "billing@example.com")), [brand("AT&T", "example.com")])
    }

    func testABrandCountsOnlyAsAWholeWord() {
        XCTAssertTrue(judgeOne(from("Purchase Desk", "desk@example.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Upstairs", "up@example.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Chat&Talk", "talk@example.com")).isEmpty)
        XCTAssertEqual(judgeOne(from("PayPal&Co", "co@example.com")), [brand("PayPal", "example.com")])
    }

    func testABrandNameInLookAlikeLettersIsStillTheBrand() {
        for name in ["P\u{0430}yPal", "\u{FF30}\u{FF41}\u{FF59}\u{FF30}\u{FF41}\u{FF4C}", "Pay\u{200D}Pal", "PAYPAI", "PayPaI"] {
            let found = judgeOne(from(name, "billing@evil.example"))
            XCTAssertTrue(found.contains(brand("PayPal", "evil.example")), "\(name): \(found)")
        }
        XCTAssertTrue(judgeOne(from("Paypal Holdings", "news@paypal.com")).isEmpty)
    }

    func testABrandNameMatchesInAnyCase() {
        for (name, named) in [("NETFLIX", "Netflix"), ("COINBASE", "Coinbase"), ("irs", "IRS"), ("PAYPAI", "PayPal"), ("AMAZON", "Amazon")] {
            XCTAssertEqual(judgeOne(from(name, "billing@evil.example")), [brand(named, "evil.example")], name)
        }
        XCTAssertTrue(judgeOne(from("Paypal Holdings", "news@paypal.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Modern Times", "news@evil.example")).isEmpty)
    }

    func testALocalPartInMixedAlphabetsIsWarned() {
        XCTAssertEqual(judgeOne(from("Joe", "j\u{043E}e@example.com")), [mixedScript("j\u{043E}e@example.com")])
        XCTAssertTrue(judgeOne(from("Joe", "joe@example.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("\u{0418}\u{0432}\u{0430}\u{043D}", "\u{0438}\u{0432}\u{0430}\u{043D}@example.com")).isEmpty)
    }

    func testTheClaimedNameIsJudgedWhenTheViewHasReplacedTheName() {
        var message = from("chase@example.com", "chase@example.com")
        message.from?.claimed = "Chase Bank"
        XCTAssertEqual(judgeOne(message), [brand("Chase", "example.com")])
    }

    func testFormatCharactersInTheNameOrAddressAreInvisible() {
        XCTAssertEqual(judgeOne(from("Ana\u{200B} Lopez", "ana@example.com")), [.invisible])
        XCTAssertEqual(judgeOne(from("Ana Lopez", "ana\u{202E}@example.com")), [.invisible])
        XCTAssertTrue(TrustText.invisible("x\u{E0041}"))
        XCTAssertFalse(TrustText.invisible("Ana L\u{00F3}pez"))
    }

    func testAnAddressAtAnotherDomainInTheNameIsFlagged() {
        XCTAssertEqual(judgeOne(from("support@billing.example.net", "x@example.com")), [.addressInName(domain: "example.net")])
        XCTAssertTrue(judgeOne(from("ana@example.com", "ana@example.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Ana (ana@mail.example.com)", "ana@example.com")).isEmpty)
    }

    func testAReplyInAConversationTheUserNeverWroteInIsAFakeReply() {
        XCTAssertEqual(judgeOne(stranger()), [.fakeReply])
        var subjectOnly = from("Sam", "sam@example.com")
        subjectOnly.subject = "RE: Invoice"
        XCTAssertEqual(judgeOne(subjectOnly), [.fakeReply])
    }

    func testAReactionIsNeverWarned() {
        let post = from("Sam", "sam@example.com")
        var reaction = message("b", ["a"], "sam@example.com", 2)
        reaction.from?.name = "DocuSign"
        reaction.isReaction = true
        XCTAssertTrue(judged([post, reaction]).isEmpty)
    }

    func testAReplyToTheSendersOwnEarlierMessageSentToTheUserIsAFakeReply() {
        let first = message("a", [], "sam@example.com", 1)
        XCTAssertEqual(judged([first, stranger()]), [.fakeReply])
    }

    func testAGroupReplyThatDoesNotNameTheUserIsNotAFakeReply() {
        var group = stranger()
        group.to = [TrustPerson(address: "parents@example.net")]
        XCTAssertTrue(judgeOne(group).isEmpty)
    }

    func testThreadingHeadersWithoutAReplySubjectAreNotAFakeReply() {
        var forward = stranger()
        forward.subject = "Fwd: Lunch"
        XCTAssertTrue(judgeOne(forward).isEmpty)
        var fresh = stranger()
        fresh.subject = "Lunch"
        XCTAssertTrue(judgeOne(fresh).isEmpty)
    }

    func testAReplyIsNotFakeWhenTheUserWroteInTheConversation() {
        var mine = message("a", [], me, 1)
        mine.inSent = true
        mine.to = [TrustPerson(address: "sam@example.com")]
        XCTAssertTrue(judged([mine, stranger()]).isEmpty)
    }

    func testAReplyIsNotFakeWhenAMemberWasWrittenToOrIsKnown() {
        XCTAssertTrue(judged([stranger()], writtenTo: ["sam@example.com"]).isEmpty)
        XCTAssertTrue(judged([stranger()], known: ["sam@example.com"]).isEmpty)
    }

    func testListMailIsNeverAFakeReply() {
        var listed = stranger()
        listed.isListMail = true
        XCTAssertTrue(judgeOne(listed).isEmpty)
        var posted = stranger()
        posted.mailingList = TrustMailingList(id: "dev.example.com", name: "dev", post: nil)
        XCTAssertTrue(judgeOne(posted).isEmpty)
    }

    func testPunctuationAfterAnAddressInTheNameIsNotPartOfItsDomain() {
        XCTAssertTrue(judgeOne(from("write service@paypal.com!", "x@paypal.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("(ana@example.com).", "ana@example.com")).isEmpty)
    }

    func testTheUsersOwnMailRaisesNoWarning() {
        var mine = from("DocuSign\u{200B} ana@example.net", me)
        mine.subject = "Re: Lunch"
        mine.inSent = true
        XCTAssertTrue(judgeOne(mine).isEmpty)
    }

    func testMailFromTheUsersAddressWithoutACopyInSentIsJudged() {
        XCTAssertEqual(judgeOne(from("DocuSign", me)), [brand("DocuSign", "example.org")])
    }

    func testAKnownSenderRaisesNoWarning() {
        let message = from("DocuSign", "docs.signing@gmail.com")
        XCTAssertTrue(judged([message], known: ["docs.signing@gmail.com"]).isEmpty)
    }

    func testEachWarningReadsAsASentence() {
        XCTAssertEqual(
            brand("DocuSign", "selfiexmedia.com").text,
            "Calls itself DocuSign, but writes from selfiexmedia.com, which is not DocuSign's."
        )
        XCTAssertEqual(SenderWarning.invisible.text, "Its name or address hides invisible characters.")
        XCTAssertEqual(
            SenderWarning.addressInName(domain: "example.net").text,
            "Its name holds an address at example.net, not the address it writes from."
        )
        XCTAssertEqual(SenderWarning.fakeReply.text, "Looks like a reply, but you never wrote in this conversation.")
    }

    func testADomainOneEditFromATargetLooksLikeIt() {
        XCTAssertEqual(judgeOne(from("Billing", "service@paypa1.com")), [lookAlike("paypa1.com", "paypal.com")])
        XCTAssertEqual(judgeOne(from("Billing", "service@mail.paypai.com")), [lookAlike("paypai.com", "paypal.com")])
        XCTAssertEqual(judgeOne(from("Billing", "service@papyal.com")), [lookAlike("papyal.com", "paypal.com")])
        XCTAssertEqual(judgeOne(from("Billing", "service@paypall.com")), [lookAlike("paypall.com", "paypal.com")])
        XCTAssertEqual(judgeOne(from("Ana", "ana@exampl.org")), [lookAlike("exampl.org", "example.org")])
    }

    func testAConfusableOrMixedScriptDomainLooksLikeItsTarget() {
        XCTAssertEqual(
            judgeOne(from("Billing", "billing@xn--pple-43d.com")),
            [lookAlike("xn--pple-43d.com", "apple.com"), mixedScript("xn--pple-43d.com")]
        )
        XCTAssertEqual(judgeOne(from("Billing", "billing@rnicrosoft.com")), [lookAlike("rnicrosoft.com", "microsoft.com")])
    }

    func testADomainThatMixesAlphabetsUnlikeAnyTargetIsOnlyMixedScript() {
        XCTAssertEqual(judgeOne(from("Ana", "ana@xn--ktzen-4ve.com")), [mixedScript("xn--ktzen-4ve.com")])
        XCTAssertEqual(judgeOne(from("Ana", "ana@k\u{0430}tzen.com")), [mixedScript("xn--ktzen-4ve.com")])
        XCTAssertTrue(judgeOne(from("Anna", "anna@xn--caf-dma.de")).isEmpty)
    }

    func testAConfusableDomainLooksAlikeHoweverShortItsName() {
        XCTAssertEqual(judgeOne(from("Mel", "mel@rnel.org")), [lookAlike("rnel.org", "mel.org")])
    }

    func testATargetWrittenInUnicodeIsMatchedInEitherForm() {
        XCTAssertTrue(judgeOne(from("Anna", "anna@xn--bcher-kva.de")).isEmpty)
        XCTAssertTrue(judgeOne(from("Anna", "anna@b\u{00FC}cher.de")).isEmpty)
        XCTAssertEqual(judgeOne(from("Anna", "anna@bucher.de")), [lookAlike("bucher.de", "xn--bcher-kva.de")])
    }

    func testShortNamesOtherSuffixesAndTargetsNeverLookAlike() {
        XCTAssertTrue(judgeOne(from("Shipping", "track@aps.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Shipping", "track@ups.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Billing", "service@paypal.com")).isEmpty)
        XCTAssertTrue(judgeOne(from("Billing", "service@paypa1.org")).isEmpty)
        XCTAssertTrue(judgeOne(from("Ana", "ana@example.org")).isEmpty)
    }

    func testAFreeMailDomainNeverLooksLikeAnother() {
        XCTAssertTrue(judgeOne(from("Ana", "ana@ymail.com")).isEmpty)
        XCTAssertEqual(judgeOne(from("Ana", "ana@gmai1.com")), [lookAlike("gmai1.com", "gmail.com")])
    }

    func testTargetsNameTheDomainAnotherLooksLike() {
        let targets = Targets(["paypal.com", "ana@example.org"])
        XCTAssertEqual(targets.lookAlike("paypa1.com"), "paypal.com")
        XCTAssertEqual(targets.lookAlike("exampl.org"), "example.org")
        XCTAssertNil(targets.lookAlike("paypal.com"))
        XCTAssertNil(targets.lookAlike("unrelated.com"))
    }

    func testALookAlikeReadsAsASentence() {
        XCTAssertEqual(lookAlike("xn--pple-43d.com", "apple.com").text, "Writes from xn--pple-43d.com, which looks like apple.com.")
        XCTAssertEqual(mixedScript("xn--ktzen-4ve.com").text, "Writes from xn--ktzen-4ve.com, whose name mixes alphabets.")
        XCTAssertEqual(mixedScript("j\u{043E}e@example.com").text, "Writes from j<U+043E>e@example.com, whose name mixes alphabets.")
    }

    func testVisibleSpellsOutEachFormatCharacter() {
        XCTAssertEqual(TrustText.visible("A\u{200B}B"), "A<U+200B>B")
        XCTAssertEqual(TrustText.visible("\u{FEFF}x\u{E0041}"), "<U+FEFF>x<U+E0041>")
    }

    func testABrandMatchIsFoundAmongNonOverlappingMatchesOnly() {
        XCTAssertTrue(Folded("PayPal").names(Folded("PayPal")))
        XCTAssertFalse(holdsWord(Array("aaa".unicodeScalars), Array("aa".unicodeScalars)))
        XCTAssertTrue(holdsWord(Array("aa aa".unicodeScalars), Array("aa".unicodeScalars)))
        XCTAssertTrue(holdsWord(Array("".unicodeScalars), Array("".unicodeScalars)))
        XCTAssertFalse(holdsWord(Array("x".unicodeScalars), Array("".unicodeScalars)))
    }

    func testWarningsCompareScalarByScalar() {
        XCTAssertNotEqual(SenderWarning.addressInName(domain: "caf\u{00E9}.de"), .addressInName(domain: "cafe\u{0301}.de"))
        XCTAssertEqual(Set([SenderWarning.invisible, .invisible, .fakeReply]).count, 2)
    }

    func testAnAddressDrawsAWarningOfItsOwn() {
        XCTAssertTrue(addressDrawsWarning("x@pay\u{200B}pal.com"))
        XCTAssertTrue(addressDrawsWarning("j\u{043E}e@example.com"))
        XCTAssertTrue(addressDrawsWarning("billing@k\u{0430}tzen.com"))
        XCTAssertTrue(addressDrawsWarning("service@paypa1.com"))
        XCTAssertFalse(addressDrawsWarning("service@paypal.com"))
        XCTAssertFalse(addressDrawsWarning("ana@example.com"))
    }

    func testAReplySubjectStartsWithAReplyPrefix() {
        XCTAssertTrue(Subject.isReply("Re: Lunch"))
        XCTAssertTrue(Subject.isReply("SV: M\u{00F6}te"))
        XCTAssertTrue(Subject.isReply("Antw: Afspraak"))
        XCTAssertFalse(Subject.isReply("Fwd: Re: Lunch"))
        XCTAssertFalse(Subject.isReply("Lunch"))
        XCTAssertFalse(Subject.isReply("Review: draft"))
        XCTAssertEqual(Subject.normalized("SV: VS: M\u{00F6}te"), "M\u{00F6}te")
        XCTAssertEqual(Subject.normalized("Re: RE: Fwd: Lunch"), "Lunch")
        XCTAssertEqual(Subject.normalized("Re[2]: Lunch"), "Lunch")
        XCTAssertEqual(Subject.normalized("AW: Termin"), "Termin")
        XCTAssertEqual(Subject.normalized("Review: draft"), "Review: draft")
        XCTAssertEqual(Subject.normalized("Fwd lunch"), "Fwd lunch")
        XCTAssertEqual(Subject.normalized("   "), "")
    }
}
