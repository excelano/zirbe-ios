// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeMail
import ZirbeTrust
@testable import ZirbeCore

final class BackgroundRefreshTests: XCTestCase {
    private let work = Account(emailAddress: "me@work.com", imapHost: "imap.work.com", smtpHost: "smtp.work.com")
    private let home = Account(
        emailAddress: "me@home.com", displayName: "Sam Home", imapHost: "imap.home.com", smtpHost: "smtp.home.com",
        aliases: ["sam@alias.example"]
    )

    private var store: MailStore!
    private var servers: [String: FakeMailServer] = [:]
    private var defaults: UserDefaults!
    private var suite = ""
    private var contacts = FakeContacts()

    override func setUp() async throws {
        store = try MailStore()
        servers = [work.id: FakeMailServer(), home.id: FakeMailServer()]
        try await store.upsert(work)
        try await store.upsert(home)
        suite = "BackgroundRefreshTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func poll(_ credentials: FakeCredentials, junk: JunkFilterStore = JunkFilterStore()) async -> BackgroundRefreshResult {
        await BackgroundRefresh.run(
            store: store, credentials: credentials, oauth: OAuthClient(), book: contacts, defaults: defaults, junk: junk
        ) { [store, servers] account in
            SyncService(account: account, store: store!, engine: servers[account.id]!, sender: FakeMailSender())
        }
    }

    private func deliver(_ subject: String, id: String, to account: Account) async {
        _ = await servers[account.id]!.add(MailEnvelope(
            subject: subject, from: "Pat <pat@x.com>", to: [account.emailAddress],
            date: Date(timeIntervalSince1970: 60), messageID: id
        ))
    }

    func testAPollNeverTrainsTheJunkFilter() async throws {
        let training = FakeMailServer()
        await deliver("Plan", id: "<a@x>", to: work)
        _ = await BackgroundRefresh.run(
            store: store, credentials: FakeCredentials([work.id: "pw"]), oauth: OAuthClient(), book: contacts, defaults: defaults,
            junk: JunkFilterStore()
        ) { [store, servers] account in
            SyncService(
                account: account, store: store!, engine: servers[account.id]!, sender: FakeMailSender(),
                trainingEngine: { training }
            )
        }

        let calls = await training.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testAPollNotifiesForNewMailInEveryAccount() async throws {
        await deliver("Standup", id: "<w@x>", to: work)
        await deliver("Dinner", id: "<h@x>", to: home)

        let result = await poll(FakeCredentials([work.id: "pw", home.id: "pw"]))

        guard case let .newMail(arrivals, unread, _) = result else { return XCTFail("expected new mail") }
        XCTAssertEqual(Set(arrivals.map(\.accountID)), [work.id, home.id])
        XCTAssertEqual(Set(arrivals.compactMap(\.subject)), ["Standup", "Dinner"])
        XCTAssertEqual(Set(unread.compactMap(\.subject)), ["Standup", "Dinner"])
    }

    private func readyFilter() async throws -> JunkFilterStore {
        let junk = JunkFilterStore()
        var items: [JunkTraining] = []
        for index in 0..<20 {
            items.append(JunkTraining(key: "junk-\(index)", tokens: ["from:pat@x.com", "subject:standup", "junk\(index)"], junkClass: .junk))
            items.append(JunkTraining(key: "good-\(index)", tokens: ["from:ann@x.com", "subject:dinner", "good\(index)"], junkClass: .good))
        }
        try await junk.train(items)
        return junk
    }

    func testALikelyJunkArrivalIsMarkedAndCountsForNothing() async throws {
        await deliver("Standup", id: "<w@x>", to: work)
        await deliver("Dinner", id: "<h@x>", to: home)
        let junk = try await readyFilter()

        let result = await poll(FakeCredentials([work.id: "pw", home.id: "pw"]), junk: junk)

        guard case let .newMail(arrivals, unread, trust) = result else { return XCTFail("expected new mail") }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: arrivals.map { ($0.subject, $0.likelyJunk) }), ["Standup": true, "Dinner": false])
        XCTAssertEqual(unread.filter(\.likelyJunk).compactMap(\.subject), ["Standup"])
        XCTAssertEqual(NewMailNotification.plan(for: arrivals, trust: trust).bannerSubjects, ["Dinner"])
        XCTAssertEqual(NotificationRules().badge(unread, by: trust), 1)
    }

    func testWithoutAReadyFilterNothingIsMarked() async throws {
        await deliver("Standup", id: "<w@x>", to: work)

        let result = await poll(FakeCredentials([work.id: "pw"]))

        guard case let .newMail(arrivals, _, _) = result else { return XCTFail("expected new mail") }
        XCTAssertEqual(arrivals.map(\.likelyJunk), [false])
    }

    func testTheNextPollIsUpToDate() async throws {
        await deliver("Standup", id: "<w@x>", to: work)
        let credentials = FakeCredentials([work.id: "pw", home.id: "pw"])
        _ = await poll(credentials)

        guard case .upToDate = await poll(credentials) else { return XCTFail("expected nothing new") }
    }

    func testAPasswordTheServerRefusesIsForgotten() async throws {
        await servers[work.id]!.rejectPassword()
        let credentials = FakeCredentials([work.id: "pw", home.id: "pw"])

        _ = await poll(credentials)

        XCTAssertNil(credentials.stored[work.id], "every later poll would log in with it again")
        XCTAssertEqual(credentials.stored[home.id], .password("pw"))
    }

    func testAPasswordIsKeptWhenTheServerIsBusy() async throws {
        await servers[work.id]!.refuseConnections()
        let credentials = FakeCredentials([work.id: "pw", home.id: "pw"])

        _ = await poll(credentials)

        XCTAssertEqual(credentials.stored[work.id], .password("pw"))
    }

    func testAnAccountWithNoPasswordIsSkipped() async throws {
        await deliver("Standup", id: "<w@x>", to: work)
        await deliver("Dinner", id: "<h@x>", to: home)

        let result = await poll(FakeCredentials([work.id: "pw"]))

        guard case let .newMail(arrivals, _, _) = result else { return XCTFail("expected new mail") }
        XCTAssertEqual(arrivals.map(\.accountID), [work.id])
        let homeCalls = await servers[home.id]!.calls(.connect)
        XCTAssertTrue(homeCalls.isEmpty)
    }

    func testOneUnreachableAccountDoesNotStopTheOthers() async throws {
        await deliver("Dinner", id: "<h@x>", to: home)
        await servers[work.id]!.rejectPassword()

        let result = await poll(FakeCredentials([work.id: "pw", home.id: "pw"]))

        guard case let .newMail(arrivals, _, _) = result else { return XCTFail("expected new mail") }
        XCTAssertEqual(arrivals.map(\.accountID), [home.id])
    }

    func testAPollWithNoPasswordsFails() async throws {
        guard case .failed = await poll(FakeCredentials()) else { return XCTFail("expected a failed poll") }
    }

    func testAPollGroupsBySavedKnownAddressesSoAListCannotClaimThem() async throws {
        defaults.set(#"{"known_senders":[{"entry":"Carol@Example.com"}]}"#, forKey: TrustListsStore.listsKey)
        contacts = FakeContacts([TrustPerson(address: "zed@example.com", name: "Zed")])
        let claimed = MailingList(id: "evil.example", name: "Evil", post: "carol@example.com")
        try await store.save([
            Message(messageID: "<e@x>", subject: "join", from: Participant(address: "evil@example.net"),
                    to: [Participant(address: work.emailAddress)], date: Date(timeIntervalSince1970: 60), mailingList: claimed),
            Message(messageID: "<d@x>", subject: "hello", from: Participant(address: "dan@example.net"),
                    to: [Participant(address: "carol@example.com")], date: Date(timeIntervalSince1970: 120)),
        ], accountID: work.id, mailboxName: "INBOX")
        await deliver("Standup", id: "<w@x>", to: work)

        _ = await poll(FakeCredentials([work.id: "pw"]))

        let threads = try await store.threadSummaries(accountID: work.id)
        XCTAssertEqual(threads.count, 3, "the list and Dan's mail stay in separate conversations")
        XCTAssertEqual(contacts.reads, 1)
    }

    func testAPollThatCannotReadContactsKeepsThePeopleTheStoreHolds() async throws {
        contacts = FakeContacts([], access: .none)
        try await store.setPeople(["carol@example.com"])
        let claimed = MailingList(id: "evil.example", name: "Evil", post: "carol@example.com")
        try await store.save([
            Message(messageID: "<e@x>", subject: "join", from: Participant(address: "evil@example.net"),
                    to: [Participant(address: work.emailAddress)], date: Date(timeIntervalSince1970: 60), mailingList: claimed),
            Message(messageID: "<d@x>", subject: "hello", from: Participant(address: "dan@example.net"),
                    to: [Participant(address: "carol@example.com")], date: Date(timeIntervalSince1970: 120)),
        ], accountID: work.id, mailboxName: "INBOX")
        await deliver("Standup", id: "<w@x>", to: work)

        _ = await poll(FakeCredentials([work.id: "pw"]))

        let kept = try await store.knownPeople()
        let threads = try await store.threadSummaries(accountID: work.id)
        XCTAssertEqual(kept, ["carol@example.com"])
        XCTAssertEqual(threads.count, 3, "the list and Dan's mail stay in separate conversations")
    }

    private func saveLists() {
        defaults.set(#"{"known_senders":[{"entry":"pat@x.com","name":"Pat Lee"}]}"#, forKey: TrustListsStore.listsKey)
        defaults.set("family.example\ngmail.com", forKey: TrustListsStore.favoritesKey)
    }

    func testTheBackgroundJudgesSendersByTheSavedListsTheBookAndTheAccounts() {
        saveLists()
        contacts = FakeContacts([TrustPerson(address: "ben@x.com", name: "Ben Ode")])

        let trust = BackgroundRefresh.trust(accounts: [work, home], defaults: defaults, book: BackgroundRefresh.readBook(contacts))

        XCTAssertTrue(trust.knows("pat@x.com"))
        XCTAssertTrue(trust.knows("ben@x.com"))
        XCTAssertTrue(trust.knows("mom@family.example"))
        XCTAssertFalse(trust.knows("bob@gmail.com"))
        XCTAssertTrue(trust.isFavorite("mom@family.example"))
        XCTAssertFalse(trust.isFavorite("bob@gmail.com"))
        XCTAssertEqual(trust.shown("pat@x.com"), "Pat Lee")
        XCTAssertEqual(trust.shown("ben@x.com"), "Ben Ode")
        XCTAssertEqual(trust.shown("sam@alias.example"), "Sam Home")
    }

    func testTheBackgroundReadsNoBookWithoutAccess() {
        contacts = FakeContacts([TrustPerson(address: "ben@x.com", name: "Ben Ode")], access: .none)

        let trust = BackgroundRefresh.trust(accounts: [work], defaults: defaults, book: BackgroundRefresh.readBook(contacts))

        XCTAssertEqual(contacts.reads, 0)
        XCTAssertFalse(trust.knows("ben@x.com"))
    }

    func testAPollHandsBackTheJudgmentItsBannersAndBadgeUse() async throws {
        saveLists()
        await deliver("Standup", id: "<w@x>", to: work)
        _ = await servers[home.id]!.add(MailEnvelope(
            subject: "Dinner", from: "Cy <cy@x.com>", to: [home.emailAddress],
            date: Date(timeIntervalSince1970: 60), messageID: "<h@x>"
        ))

        let result = await poll(FakeCredentials([work.id: "pw", home.id: "pw"]))

        guard case let .newMail(arrivals, unread, trust) = result else { return XCTFail("expected new mail") }
        let rules = NotificationRules(who: Dictionary(uniqueKeysWithValues: MessageKind.allCases.map { ($0, NotifyWho.knownSenders) }))
        guard case let .items(banners) = NewMailNotification.plan(for: arrivals, rules: rules, trust: trust) else {
            return XCTFail("expected a banner for the known sender")
        }
        XCTAssertEqual(banners.map(\.title), ["Pat Lee"])
        XCTAssertEqual(banners.map(\.body), ["Standup"])
        XCTAssertEqual(rules.badge(unread, by: trust), 1)
    }

    func testAPollWithNothingNewStillHandsBackTheBadgeUnderTodaysLists() async throws {
        await deliver("Standup", id: "<w@x>", to: work)
        let credentials = FakeCredentials([work.id: "pw", home.id: "pw"])
        _ = await poll(credentials)
        saveLists()

        guard case let .upToDate(unread, trust) = await poll(credentials) else { return XCTFail("expected nothing new") }
        let rules = NotificationRules(who: Dictionary(uniqueKeysWithValues: MessageKind.allCases.map { ($0, NotifyWho.knownSenders) }))
        XCTAssertEqual(unread.compactMap(\.subject), ["Standup"])
        XCTAssertEqual(rules.badge(unread, by: trust), 1)
    }
}

private extension NewMailNotification.Plan {
    var bannerSubjects: [String] {
        switch self {
        case .none, .summary: []
        case .items(let banners): banners.map(\.body)
        }
    }
}
