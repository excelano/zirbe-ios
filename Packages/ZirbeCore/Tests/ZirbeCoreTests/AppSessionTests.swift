// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import GRDB
import ZirbeMail
import ZirbeTrust
@testable import ZirbeCore

@MainActor
final class AppSessionTests: XCTestCase {
    private let work = Account(emailAddress: "me@work.com", imapHost: "imap.work.com", smtpHost: "smtp.work.com")
    private let home = Account(emailAddress: "me@home.com", imapHost: "imap.home.com", smtpHost: "smtp.home.com")

    private var store: MailStore!
    private var credentials: FakeCredentials!
    private var servers: [String: FakeMailServer] = [:]
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        store = try MailStore()
        credentials = FakeCredentials()
        servers = [work.id: FakeMailServer(), home.id: FakeMailServer()]
        suite = "AppSessionTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeSession(oauth: OAuthClient = OAuthClient()) -> AppSession {
        AppSession(
            credentials: credentials,
            oauth: oauth,
            openStore: { [store] in store! },
            makeModel: { [servers] account, store in
                let sync = SyncService(account: account, store: store, engine: servers[account.id]!, sender: FakeMailSender())
                return InboxModel(account: account, store: store, sync: sync)
            },
            defaults: defaults
        )
    }

    private func envelope(_ subject: String, id: String, to: String) -> MailEnvelope {
        MailEnvelope(subject: subject, from: "Pat <pat@x.com>", to: [to], date: Date(timeIntervalSince1970: 60), messageID: id)
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    private func connectBoth(_ session: AppSession) async throws {
        _ = await servers[work.id]!.add(envelope("Standup", id: "<w@x>", to: work.emailAddress))
        _ = await servers[home.id]!.add(envelope("Dinner", id: "<h@x>", to: home.emailAddress))
        try await session.connect(account: work, password: "work-pw")
        try await session.connect(account: home, password: "home-pw")
    }

    func testConnectingASecondAccountKeepsTheFirstAndSwitchesToTheNew() async throws {
        let session = makeSession()
        try await connectBoth(session)

        XCTAssertEqual(session.accounts.map(\.id), [work.id, home.id])
        XCTAssertEqual(session.model?.account.id, home.id)
        XCTAssertTrue(session.models.allSatisfy(\.isConnected))
        XCTAssertEqual(credentials.stored, [work.id: .password("work-pw"), home.id: .password("home-pw")])
    }

    func testARefusedPasswordIsForgottenSoNothingTriesItAgain() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await session.select(work.id)
        await servers[work.id]!.rejectPassword()

        await session.model?.refresh()

        XCTAssertNil(credentials.stored[work.id], "a relaunch or background poll would log in with it again")
        XCTAssertEqual(credentials.stored[home.id], .password("home-pw"))
        XCTAssertEqual(session.restoredAccount?.id, work.id)
    }

    func testEachAccountsSyncIsJudgedAcrossEveryAccount() async throws {
        let session = makeSession()
        _ = await servers[work.id]!.add(
            MailEnvelope(subject: "Re: Plans", from: "Bob <bob@vendor.example>", to: [work.emailAddress], date: Date(timeIntervalSince1970: 600), messageID: "<w@x>")
        )
        _ = await servers[home.id]!.add(
            MailEnvelope(subject: "Plans", from: home.emailAddress, to: ["bob@vendor.example"], date: Date(timeIntervalSince1970: 60), messageID: "<h@x>"),
            to: "Sent"
        )

        try await session.connect(account: work, password: "work-pw")
        let workSettled = await eventually { session.trust.isSettled }
        XCTAssertTrue(workSettled)
        XCTAssertEqual(session.trust.warnings(messageID: "mid:<w@x>", accountID: work.id), [.fakeReply])
        let summary = try XCTUnwrap(session.models.first { $0.account.id == work.id }?.summaries.first)
        XCTAssertEqual(session.trust.judged(summary)?.warned, true)

        try await session.connect(account: home, password: "home-pw")
        let homeSettled = await eventually { session.trust.isSettled }
        XCTAssertTrue(homeSettled)
        XCTAssertEqual(session.trust.warnings(messageID: "mid:<w@x>", accountID: work.id), [])
    }

    func testSelectingAnAccountSwitchesTheModel() async throws {
        let session = makeSession()
        try await connectBoth(session)

        await session.select(work.id)

        XCTAssertEqual(session.model?.account.id, work.id)
        XCTAssertEqual(session.model?.summaries.map(\.subject), ["Standup"])
    }

    func testSwitchingDoesNotWaitForTheOldWatchToClose() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await servers[home.id]!.holdNextStopIdle()

        let switching = Task { await session.select(work.id) }
        let held = await eventually { await self.servers[self.home.id]!.isHoldingStopIdle }

        XCTAssertTrue(held)
        XCTAssertEqual(session.model?.account.id, work.id)
        await servers[home.id]!.release()
        await switching.value
    }

    func testAFolderPickedOnAnotherAccountOpensWhileTheOldWatchCloses() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await servers[home.id]!.holdNextStopIdle()
        let workModel = try XCTUnwrap(session.models.first { $0.account.id == work.id })
        let archive = Mailbox(accountID: work.id, name: "Archive", role: .archive)

        let picking = Task {
            await session.select(self.work.id)
            await workModel.selectMailbox(archive)
        }
        let opened = await eventually { workModel.currentMailbox == archive }

        XCTAssertTrue(opened)
        await servers[home.id]!.release()
        await picking.value
    }

    func testRestoreResumesEveryAccountAndReturnsToTheLastViewed() async throws {
        let first = makeSession()
        try await connectBoth(first)
        await first.select(work.id)

        let restored = makeSession()
        await restored.restore()

        XCTAssertEqual(restored.accounts.map(\.id), [work.id, home.id])
        XCTAssertTrue(restored.models.allSatisfy(\.isConnected))
        XCTAssertEqual(restored.model?.account.id, work.id)
        XCTAssertEqual(restored.model?.summaries.map(\.subject), ["Standup"])
    }

    func testRestoreKeepsAnAccountWithNoPasswordForReentry() async throws {
        try await connectBoth(makeSession())
        credentials = FakeCredentials([work.id: "work-pw"])

        let restored = makeSession()
        await restored.restore()

        XCTAssertEqual(restored.restoredAccount?.id, home.id)
        await restored.select(work.id)
        XCTAssertNil(restored.restoredAccount)
        XCTAssertTrue(restored.isConnected)
    }

    func testReconnectingAnAccountReplacesItsSession() async throws {
        let session = makeSession()
        try await connectBoth(session)
        let before = session.models.first { $0.account.id == work.id }

        try await session.connect(account: work, password: "new-pw")

        XCTAssertEqual(session.models.count, 2)
        XCTAssertFalse(session.models.contains { $0 === before })
        XCTAssertEqual(credentials.stored[work.id], .password("new-pw"))
    }

    func testRemovingOneAccountKeepsTheOthersMail() async throws {
        let session = makeSession()
        try await connectBoth(session)

        await session.remove(home.id)

        XCTAssertEqual(session.accounts.map(\.id), [work.id])
        XCTAssertEqual(session.model?.account.id, work.id)
        XCTAssertNil(credentials.stored[home.id])
        let accounts = try await store.accounts()
        XCTAssertEqual(accounts.map(\.id), [work.id])
        let homeMail = try await store.threadSummaries(accountID: home.id)
        let workMail = try await store.threadSummaries(accountID: work.id)
        XCTAssertTrue(homeMail.isEmpty)
        XCTAssertEqual(workMail.map(\.subject), ["Standup"])
    }

    func testBlockedSendersGatherEveryAccountEachLineNamingItsAccount() async throws {
        let session = makeSession()
        try await connectBoth(session)
        try await store.setBlocked(true, address: "x@spam.example", accountID: work.id)
        try await store.setBlocked(true, address: "x@spam.example", accountID: home.id)
        try await store.setBlocked(true, address: "deals@shop.example", accountID: home.id)

        await session.loadBlockedSenders()

        XCTAssertEqual(session.blockedSenders, [
            BlockedSender(accountID: work.id, account: "me@work.com", address: "x@spam.example"),
            BlockedSender(accountID: home.id, account: "me@home.com", address: "deals@shop.example"),
            BlockedSender(accountID: home.id, account: "me@home.com", address: "x@spam.example"),
        ])
    }

    func testUnblockingActsOnTheAccountItsLineNames() async throws {
        let session = makeSession()
        try await connectBoth(session)
        try await store.setBlocked(true, address: "x@spam.example", accountID: work.id)
        try await store.setBlocked(true, address: "x@spam.example", accountID: home.id)
        await session.loadBlockedSenders()

        await session.unblock(BlockedSender(accountID: home.id, account: "me@home.com", address: "x@spam.example"))

        let workBlocked = try await store.blockedSenders(accountID: work.id)
        let homeBlocked = try await store.blockedSenders(accountID: home.id)
        XCTAssertEqual(workBlocked, ["x@spam.example"])
        XCTAssertEqual(homeBlocked, [])
        XCTAssertEqual(session.blockedSenders, [
            BlockedSender(accountID: work.id, account: "me@work.com", address: "x@spam.example"),
        ])
    }

    func testUnblockingALineForAnAccountNoLongerThereChangesNothing() async throws {
        let session = makeSession()
        try await connectBoth(session)
        try await store.setBlocked(true, address: "x@spam.example", accountID: work.id)
        await session.loadBlockedSenders()

        await session.unblock(BlockedSender(accountID: "gone", account: "me@gone.example", address: "x@spam.example"))

        let workBlocked = try await store.blockedSenders(accountID: work.id)
        XCTAssertEqual(workBlocked, ["x@spam.example"])
    }

    func testTheSessionsListsAreReadFromItsDefaults() throws {
        defaults.set("mom@family.example", forKey: TrustListsStore.favoritesKey)

        let session = makeSession()
        try session.trustLists.lists.favor("news.example")

        XCTAssertEqual(session.trustLists.lists.favorites, ["mom@family.example", "news.example"])
        XCTAssertEqual(defaults.string(forKey: TrustListsStore.favoritesKey), "mom@family.example\nnews.example")
    }

    func testRemovingTheLastAccountWipesTheStore() async throws {
        let session = makeSession()
        try await connectBoth(session)

        await session.remove(home.id)
        await session.remove(work.id)

        XCTAssertNil(session.model)
        XCTAssertTrue(credentials.stored.isEmpty)
        let accounts = try await store.accounts()
        XCTAssertTrue(accounts.isEmpty)
    }

    func testRemovingTheLastAccountErasesTheJunkFilterAndOnlyThen() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = makeSession()
        let junk = JunkFilterStore(url: url)
        session.trust.junk = junk
        try await junk.train([JunkTraining(key: "id:<j@x>", tokens: ["prize"], junkClass: .junk)])
        try await connectBoth(session)

        await session.remove(home.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let kept = await junk.trained(key: "id:<j@x>")
        XCTAssertEqual(kept, .junk)

        await session.remove(work.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let erased = await junk.trained(key: "id:<j@x>")
        XCTAssertNil(erased)
    }

    func testEachNewAccountGetsAColourNotYetInUse() async throws {
        let session = makeSession()
        try await connectBoth(session)

        XCTAssertEqual(session.accounts.map(\.color), [.blue, .green])
    }

    func testALabelAndColourSurviveASyncAndARestore() async throws {
        let session = makeSession()
        try await connectBoth(session)

        await session.setAppearance(label: "Work", color: .purple, accountID: work.id)
        await session.select(work.id)
        await session.model?.refresh()

        XCTAssertEqual(session.model?.account.title, "Work")
        let restored = makeSession()
        await restored.restore()
        let account = restored.accounts.first { $0.id == work.id }
        XCTAssertEqual(account?.label, "Work")
        XCTAssertEqual(account?.color, .purple)
    }

    func testReconnectingKeepsTheLabelAndColour() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await session.setAppearance(label: "Work", color: .purple, accountID: work.id)

        try await session.connect(account: work, password: "new-pw")

        let account = session.accounts.first { $0.id == work.id }
        XCTAssertEqual(account?.label, "Work")
        XCTAssertEqual(account?.color, .purple)
    }

    func testAnUnlabelledAccountIsTitledByItsAddress() {
        XCTAssertEqual(work.title, "me@work.com")
        var labelled = work
        labelled.label = "  "
        XCTAssertEqual(labelled.title, "me@work.com")
    }

    func testTheInboxUnreadCountSumsEveryAccount() async throws {
        let session = makeSession()
        try await connectBoth(session)

        XCTAssertEqual(session.inboxUnreadCount, 2)
    }

    // MARK: OAuth

    func testAnOAuthSignInSyncsOverTheTokenAndRestoresWithoutTheNetwork() async throws {
        _ = await servers[work.id]!.add(envelope("Standup", id: "<w@x>", to: work.emailAddress))
        let http = FakeOAuthHTTP([(200, #"{"access_token":"a1","refresh_token":"r1","expires_in":3600}"#)])
        let session = makeSession(oauth: OAuthClient(http: http))
        let authorization = OAuthAuthorization(provider: .microsoft, loginHint: work.emailAddress)
        let callback = URL(string: "msauth.com.excelano.zirbe://auth?code=c1&state=\(authorization.state)")!

        try await session.connect(account: work, authorization: authorization, callback: callback)

        XCTAssertEqual(session.model?.summaries.map(\.subject), ["Standup"])
        let secret = await servers[work.id]!.session?.password
        XCTAssertEqual(secret, "a1", "the IMAP login carried the access token")
        guard case .oauth(let stored)? = credentials.stored[work.id] else { return XCTFail("tokens not stored") }
        XCTAssertEqual(stored.refreshToken, "r1")

        let restored = makeSession(oauth: OAuthClient(http: http))
        await restored.restore()
        XCTAssertTrue(restored.isConnected)
        XCTAssertEqual(http.posts.count, 1, "an unexpired token restores without a refresh")
    }

    // MARK: Regrouping after an update

    private func seedUngroupedMail() async throws {
        try await store.upsert(work)
        let root = Message(messageID: "<root@x>", uid: 1, subject: "Renewal", from: Participant(address: "pat@x.com"), to: [Participant(address: work.emailAddress)], date: Date(timeIntervalSince1970: 60))
        let reply = Message(messageID: "<r@x>", uid: 2, inReplyTo: "<root@x>", references: ["<root@x>"], subject: "Re: Renewal", from: Participant(address: work.emailAddress), to: [Participant(address: "pat@x.com")], date: Date(timeIntervalSince1970: 120))
        try await store.save([root, reply], accountID: work.id, mailboxName: "INBOX")
    }

    func testAnUpgradeRethreadsBeforeTheFirstSync() async throws {
        try await seedUngroupedMail()
        credentials = FakeCredentials([work.id: "work-pw"])
        let before = try await store.threadSummaries(accountID: work.id)
        XCTAssertTrue(before.isEmpty)

        let session = makeSession()
        await session.restore()

        XCTAssertEqual(session.model?.summaries.map(\.subject), ["Renewal"])
        XCTAssertEqual(session.model?.summaries.first?.messageCount, 2)
        XCTAssertEqual(defaults.integer(forKey: "session.threaderRules"), Threader.rules)
    }

    func testRethreadRunsOncePerRulesVersion() async throws {
        try await seedUngroupedMail()
        await makeSession().restore()
        try await store.save(
            [Message(messageID: "<new@x>", uid: 3, subject: "Lunch", from: Participant(address: "pat@x.com"), to: [Participant(address: work.emailAddress)], date: Date(timeIntervalSince1970: 180))],
            accountID: work.id, mailboxName: "INBOX"
        )

        await makeSession().restore()
        let unchanged = try await store.threadSummaries(accountID: work.id).map(\.subject)
        XCTAssertEqual(unchanged, ["Renewal"])

        defaults.set(Threader.rules - 1, forKey: "session.threaderRules")
        await makeSession().restore()
        let regrouped = try await store.threadSummaries(accountID: work.id).map(\.subject)
        XCTAssertEqual(Set(regrouped), ["Renewal", "Lunch"])
    }

    func testAFailedRethreadIsTriedAgain() async throws {
        let dbPath = NSTemporaryDirectory() + "zirbe-rethread-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: dbPath) }
        store = try MailStore(path: dbPath)
        try await seedUngroupedMail()
        let database = try DatabaseQueue(path: dbPath)
        try await database.write { try $0.execute(sql: "ALTER TABLE thread RENAME TO thread_away") }

        let failed = makeSession()
        await failed.restore()

        XCTAssertEqual(failed.accounts.map(\.id), [work.id], "launch goes on")
        XCTAssertNil(defaults.object(forKey: "session.threaderRules"))

        try await database.write { try $0.execute(sql: "ALTER TABLE thread_away RENAME TO thread") }
        await makeSession().restore()

        XCTAssertEqual(defaults.integer(forKey: "session.threaderRules"), Threader.rules)
        let summaries = try await store.threadSummaries(accountID: work.id)
        XCTAssertEqual(summaries.map(\.subject), ["Renewal"])
    }

    func testAddingAKnownSenderRegroupsTheVisibleListWithNoSync() async throws {
        try await store.upsert(work)
        let claimed = MailingList(id: "evil.example", name: "Evil", post: "carol@example.com")
        try await store.save([
            Message(messageID: "<e@x>", uid: 1, subject: "join", from: Participant(address: "evil@example.net"),
                    to: [Participant(address: work.emailAddress)], date: Date(timeIntervalSince1970: 60), mailingList: claimed),
            Message(messageID: "<d@x>", uid: 2, subject: "hello", from: Participant(address: "dan@example.net"),
                    to: [Participant(address: "carol@example.com")], date: Date(timeIntervalSince1970: 120)),
        ], accountID: work.id, mailboxName: "INBOX")
        credentials = FakeCredentials([work.id: "work-pw"])
        let session = makeSession()
        await session.restore()
        let judged = await eventually { session.trust.isSettled }
        XCTAssertTrue(judged)
        XCTAssertEqual(session.model?.summaries.count, 1)

        session.trust.lists.lists.knownSenders.append(KnownSender(entry: "Carol@Example.com", name: nil))

        let regrouped = await eventually { session.trust.isSettled && session.model?.summaries.count == 2 }
        XCTAssertTrue(regrouped)
        let summaries = try XCTUnwrap(session.model?.summaries)
        XCTAssertTrue(summaries.allSatisfy { session.trust.judged($0) != nil })
        let calls = await servers[work.id]!.calls
        XCTAssertEqual(calls, [], "the list regrouped from the cache, with no sync")
    }

    // MARK: All Inboxes

    func testRestoringSeveralAccountsOpensAllInboxesMergedByRecency() async throws {
        _ = await servers[work.id]!.add(MailEnvelope(subject: "Standup", from: "Pat <pat@x.com>", to: [work.emailAddress],
                                                     date: Date(timeIntervalSince1970: 120), messageID: "<w@x>"))
        _ = await servers[home.id]!.add(envelope("Dinner", id: "<h@x>", to: home.emailAddress))
        let first = makeSession()
        try await first.connect(account: work, password: "work-pw")
        try await first.connect(account: home, password: "home-pw")
        XCTAssertFalse(first.isViewingAllInboxes, "adding an account shows that account")

        let restored = makeSession()
        await restored.restore()

        let scope = try XCTUnwrap(restored.scope)
        XCTAssertTrue(scope.isAllInboxes)
        XCTAssertEqual(scope.summaries.map(\.subject), ["Standup", "Dinner"])
        XCTAssertEqual(scope.summaries.map(\.accountID), [work.id, home.id])
    }

    func testOneAccountNeverOpensAllInboxes() async throws {
        let session = makeSession()
        try await session.connect(account: work, password: "work-pw")

        await session.selectAllInboxes()

        XCTAssertFalse(session.isViewingAllInboxes)
        XCTAssertEqual(session.scope?.isAllInboxes, false)
    }

    func testAllInboxesReturnsEveryAccountToItsInboxAndSelectingOneLeaves() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await session.model?.selectMailbox(Mailbox(accountID: home.id, name: "Archive", role: .archive))

        await session.selectAllInboxes()

        XCTAssertTrue(session.models.allSatisfy(\.isViewingInbox))
        XCTAssertEqual(session.scope?.summaries.count, 2)
        await session.select(work.id)
        XCTAssertFalse(session.isViewingAllInboxes)
        XCTAssertEqual(session.scope?.summaries.map(\.subject), ["Standup"])
    }

    func testAnActionOnMergedRowsReachesEachRowsOwnAccount() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await session.selectAllInboxes()
        let scope = try XCTUnwrap(session.scope)

        await scope.perform(on: scope.summaries) { model, ids in await model.trash(threadIDs: ids) }

        let workTrash = await servers[work.id]!.calls(.trash)
        let homeTrash = await servers[home.id]!.calls(.trash)
        XCTAssertEqual(workTrash.count, 1)
        XCTAssertEqual(homeTrash.count, 1)
        XCTAssertTrue(scope.summaries.isEmpty)
    }

    func testSendingFromAllInboxesMakesThatAccountTheNextDefault() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await session.selectAllInboxes()

        session.noteSent(from: work.id)

        XCTAssertEqual(session.currentAccountID, work.id)
        XCTAssertTrue(session.isViewingAllInboxes)
        await session.select(home.id)
        session.noteSent(from: work.id)
        XCTAssertEqual(session.currentAccountID, home.id, "a single account's view stays put")
    }

    func testRemovingDownToOneAccountLeavesAllInboxes() async throws {
        let session = makeSession()
        try await connectBoth(session)
        await session.selectAllInboxes()

        await session.remove(home.id)

        XCTAssertFalse(session.isViewingAllInboxes)
        XCTAssertEqual(session.scope?.isAllInboxes, false)
    }

    func testSetupRunsOnceAndSkippingItChangesNothing() async throws {
        let session = makeSession()
        XCTAssertTrue(session.isSettingUp)
        try await connectBoth(session)
        let before = session.trustLists.lists

        await session.finishSetup()

        XCTAssertFalse(session.isSettingUp)
        XCTAssertEqual(session.trustLists.lists, before)
        XCTAssertFalse(makeSession().isSettingUp)
        session.runSetupAgain()
        XCTAssertTrue(session.isSettingUp)
    }

    func testSetupReviewsHeldMailAndFinishingAppliesOnlyWhatWasChosen() async throws {
        let session = makeSession()
        for index in 0..<5 {
            _ = await servers[work.id]!.add(MailEnvelope(
                subject: "News \(index)", from: "Shop <news@shop.example>", to: [work.emailAddress],
                date: Date(timeIntervalSince1970: Double(index)), messageID: "<n\(index)@x>", flags: ["\\Seen"]
            ))
        }
        for id in ["fake", "other"] {
            _ = await servers[work.id]!.add(MailEnvelope(
                subject: "Pay \(id)", from: "PayPal <\(id)@\(id).example>", to: [work.emailAddress],
                date: Date(timeIntervalSince1970: 100), messageID: "<\(id)@x>"
            ))
        }
        try await session.connect(account: work, password: "work-pw")

        var review = await session.setupReview()
        XCTAssertEqual(review.organizations.map(\.domain), ["shop.example"])
        XCTAssertEqual(review.organizations.map(\.isOn), [true])
        XCTAssertEqual(review.spam.map(\.title).sorted(), ["Pay fake", "Pay other"])
        XCTAssertTrue(session.trustLists.lists.knownSenders.isEmpty)

        let fake = try XCTUnwrap(review.spam.firstIndex { $0.title == "Pay fake" })
        review.spam[fake].isOn = true
        await session.finishSetup(review.choices)

        XCTAssertEqual(session.trustLists.lists.knownSenders.map(\.entry), ["shop.example"])
        XCTAssertEqual(session.model?.blockedSenders, ["fake@fake.example"])
        let subjects = session.model?.summaries.map(\.subject) ?? []
        XCTAssertFalse(subjects.contains("Pay fake"))
        XCTAssertTrue(subjects.contains("Pay other"))
        XCTAssertNil(session.model?.errorMessage)
    }
}
