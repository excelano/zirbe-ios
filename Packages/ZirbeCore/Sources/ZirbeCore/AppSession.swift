// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The app's session owner. It holds the one store and the connected InboxModel,
// and sits above InboxModel as the credential-persistence layer: InboxModel
// still keeps the password in memory for the run, while this object reads and
// writes it to the Keychain so a returning user lands in the inbox without
// retyping. Restore on launch, connect on first sign-in, and a full forget on
// sign-out all live here, keeping the views thin.

import Foundation
import Logging
import Observation
import ZirbeMail
import ZirbeTrust

@MainActor
@Observable
public final class AppSession {
    public private(set) var models: [InboxModel] = []
    public private(set) var currentAccountID: String?
    public private(set) var isViewingAllInboxes = false
    /// The last restore/connect error, in a form a view can show.
    public private(set) var errorMessage: String?
    /// True until the first restore attempt finishes, so the UI can hold a
    /// launch view instead of flashing onboarding before a silent auto-connect.
    public private(set) var isRestoring = true
    public private(set) var isSettingUp: Bool
    public let trust: TrustCenter
    public var trustLists: TrustListsStore { trust.lists }

    private var store: MailStore?
    private let credentials: any CredentialStore
    private let oauth: OAuthClient
    private let openStore: () throws -> MailStore
    private let makeModel: (Account, MailStore) -> InboxModel
    private let defaults: UserDefaults

    private static let currentAccountKey = "session.currentAccountID"
    private static let setupDoneKey = "session.setupDone"
    private static let threaderRulesKey = "session.threaderRules"
    private static let log = Logger(label: "zirbe.session")

    public convenience init() {
        self.init(
            credentials: KeychainStore(),
            oauth: OAuthClient(),
            openStore: { try MailStore(path: StoreLocation.databasePath()) },
            makeModel: { InboxModel(account: $0, store: $1) },
            defaults: .standard
        )
    }

    init(
        credentials: any CredentialStore,
        oauth: OAuthClient = OAuthClient(),
        openStore: @escaping () throws -> MailStore,
        makeModel: @escaping (Account, MailStore) -> InboxModel,
        defaults: UserDefaults
    ) {
        self.credentials = credentials
        self.oauth = oauth
        self.openStore = openStore
        self.makeModel = makeModel
        self.defaults = defaults
        isSettingUp = !defaults.bool(forKey: Self.setupDoneKey)
        trust = TrustCenter(lists: TrustListsStore(defaults: defaults), book: NoAddressBook())
        trust.onRegrouped = { [weak self] in
            for model in self?.models ?? [] {
                await model.loadCached()
            }
        }
    }

    public var model: InboxModel? {
        models.first { $0.account.id == currentAccountID } ?? models.first
    }

    public var accounts: [Account] { models.map(\.account) }

    public var isConnected: Bool { model?.isConnected == true }

    public var scope: InboxScope? {
        let connected = models.filter(\.isConnected)
        if isViewingAllInboxes, connected.count > 1 { return .allInboxes(connected) }
        guard let model, model.isConnected else { return nil }
        return .account(model)
    }

    /// An account found persisted but not connected: no stored password, or the
    /// server rejected it. The onboarding screen prefills from it so the user
    /// only re-enters the password.
    public var restoredAccount: Account? {
        model.flatMap { $0.isConnected ? nil : $0.account }
    }

    public var firstConnectedAccountID: String? {
        models.first(where: \.isConnected)?.account.id
    }

    public var inboxUnreadCount: Int {
        models.reduce(0) { $0 + ($1.unreadCounts["INBOX"] ?? 0) }
    }

    public var unreadInbox: [NewMailItem] {
        models.flatMap(\.unreadInbox).map { item in
            var item = item
            item.likelyJunk = trust.isLikelyJunk(accountID: item.accountID, threadID: item.threadID)
            return item
        }
    }

    public var blockedSenders: [BlockedSender] {
        models.flatMap { model in
            model.blockedSenders.map { BlockedSender(accountID: model.account.id, account: model.account.emailAddress, address: $0) }
        }
    }

    public func loadBlockedSenders() async {
        for model in models {
            await model.loadBlockedSenders()
        }
    }

    public func unblock(_ line: BlockedSender) async {
        await models.first { $0.account.id == line.accountID }?.unblock(address: line.address)
    }

    public func restore() async {
        guard models.isEmpty else { isRestoring = false; return }
        defer { isRestoring = false }
        #if DEBUG
        if DemoMode.isActive {
            await enterDemo()
            return
        }
        #endif
        do {
            let store = try ensureStore()
            let accounts = try await store.accounts()
            await regroupConversations(of: accounts, in: store)
            for account in accounts {
                let candidate = model(for: account, store)
                do {
                    if let credential = try credentials.credential(for: account.id) {
                        await candidate.resume(login: login(for: credential, accountID: account.id))
                    }
                } catch {
                    errorMessage = ErrorText.readable(error)
                }
                models.append(candidate)
            }
            let remembered = defaults.string(forKey: Self.currentAccountKey)
            currentAccountID = models.contains { $0.account.id == remembered } ? remembered : models.first?.account.id
            isViewingAllInboxes = models.count > 1
            rejudge()
        } catch {
            errorMessage = ErrorText.readable(error)
        }
    }

    private func regroupConversations(of accounts: [Account], in store: MailStore) async {
        guard defaults.integer(forKey: Self.threaderRulesKey) < Threader.rules else { return }
        do {
            for account in accounts {
                try await store.rethread(accountID: account.id)
            }
            defaults.set(Threader.rules, forKey: Self.threaderRulesKey)
        } catch {
            Self.log.error("Regrouping conversations failed: \(String(describing: error))")
        }
    }

    public func connect(account: Account, password: String) async throws {
        try await connect(account: account, credential: .password(password))
    }

    public func connect(account: Account, authorization: OAuthAuthorization, callback: URL) async throws {
        let code = try authorization.code(from: callback)
        let tokens = try await oauth.redeem(code, for: authorization)
        try await connect(account: account, credential: .oauth(tokens))
    }

    /// Connect a freshly entered account: sign in (which syncs and persists the
    /// account row), then save the credential to the Keychain so the next launch
    /// is silent. Throws back to the onboarding screen on failure; nothing is
    /// written to the Keychain unless the sign-in succeeds.
    public func connect(account: Account, credential: Credential) async throws {
        let store = try ensureStore()
        var account = account
        if let existing = models.first(where: { $0.account.id == account.id })?.account {
            account.label = existing.label
            account.color = existing.color
        } else {
            account.color = nextColor()
        }
        let candidate = model(for: account, store)
        try await candidate.signIn(login: login(for: credential, accountID: account.id))
        try credentials.save(credential, for: account.id)
        errorMessage = nil
        if let index = models.firstIndex(where: { $0.account.id == account.id }) {
            let replaced = models[index]
            models[index] = candidate
            await replaced.stopLiveRefresh()
            replaced.signOut()
        } else {
            models.append(candidate)
        }
        rejudge()
        await select(account.id)
    }

    /// A model for `account` that forgets the stored credential when the server
    /// refuses it.
    private func model(for account: Account, _ store: MailStore) -> InboxModel {
        let model = makeModel(account, store)
        model.onCredentialRejected = { [credentials] in
            try? credentials.delete(for: account.id)
        }
        model.onListReloaded = { [weak self] in
            self?.rejudge()
        }
        model.trust = trust
        return model
    }

    private func rejudge() {
        guard let store else { return }
        trust.judge(models.map(\.account), in: store)
    }

    private func login(for credential: Credential, accountID: String) -> MailLogin {
        credential.login(accountID: accountID, store: credentials, client: oauth)
    }

    public func runSetupAgain() {
        isSettingUp = true
    }

    public func setupReview() async -> SetupReview {
        while models.contains(where: \.isSyncing) {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return SetupReview() }
        }
        return await trust.setupReview()
    }

    public func finishSetup(_ choices: SetupReview.Choices = .init()) async {
        isSettingUp = false
        let byAccount = Dictionary(grouping: choices.junk, by: \.account)
        for model in models {
            if let junked = byAccount[model.account.emailAddress] {
                await model.junk(threadIDs: junked.map(\.conversation))
            }
        }
        var lists = trustLists.lists
        choices.apply(to: &lists)
        if lists != trustLists.lists {
            trustLists.lists = lists
        }
        #if DEBUG
        if !DemoMode.isActive { defaults.set(true, forKey: Self.setupDoneKey) }
        #else
        defaults.set(true, forKey: Self.setupDoneKey)
        #endif
        for model in models {
            let blocked = Set((byAccount[model.account.emailAddress] ?? []).compactMap(\.block))
            if !blocked.isEmpty {
                await model.block(addresses: blocked.sorted())
            }
        }
    }

    public func setAppearance(label: String?, color: AccountColor, accountID: String) async {
        guard let model = models.first(where: { $0.account.id == accountID }) else { return }
        do {
            try await store?.setAppearance(label: label, color: color, accountID: accountID)
            model.account.label = label
            model.account.color = color
        } catch {
            errorMessage = ErrorText.readable(error)
        }
    }

    private func nextColor() -> AccountColor {
        let used = Set(models.map(\.account.color))
        return AccountColor.allCases.first { !used.contains($0) }
            ?? AccountColor.allCases[models.count % AccountColor.allCases.count]
    }

    public func select(_ accountID: String) async {
        guard models.contains(where: { $0.account.id == accountID }) else { return }
        isViewingAllInboxes = false
        remember(accountID)
        for other in models where other.account.id != accountID {
            Task { await other.stopLiveRefresh() }
        }
    }

    public func selectAllInboxes() async {
        guard models.count > 1 else { return }
        isViewingAllInboxes = true
        for model in models { await model.showInbox() }
    }

    public func noteSent(from accountID: String) {
        guard isViewingAllInboxes else { return }
        remember(accountID)
    }

    private func remember(_ accountID: String) {
        currentAccountID = accountID
        defaults.set(accountID, forKey: Self.currentAccountKey)
    }

    public func remove(_ accountID: String) async {
        guard let index = models.firstIndex(where: { $0.account.id == accountID }) else { return }
        let removed = models.remove(at: index)
        await removed.stopLiveRefresh()
        removed.signOut()
        await removed.cancelFirstTraining()
        try? credentials.delete(for: accountID)
        AttachmentCache.removeAll()
        if models.isEmpty {
            try? await store?.eraseAll()
            await trust.junk.erase()
            trust.storeWasErased()
        } else {
            try? await store?.eraseAccount(accountID)
        }
        if models.count < 2 { isViewingAllInboxes = false }
        rejudge()
        if currentAccountID == accountID {
            currentAccountID = models.first?.account.id
            defaults.set(currentAccountID, forKey: Self.currentAccountKey)
        }
    }

    #if DEBUG
    /// Enter demo/screenshot mode: build an isolated in-memory store, seed it with
    /// sample conversations, and connect a demo model to it, all without touching
    /// the signed-in account, its Keychain password, or the on-disk cache. The gate
    /// in RootView then shows the inbox as if signed in.
    private func enterDemo() async {
        do {
            let demoStore = try MailStore()
            try await DemoData.seed(into: demoStore)
            let candidate = DemoData.model(store: demoStore)
            await candidate.loadCached()
            var demoModels = [candidate]
            if DemoMode.hasSecondAccount {
                try await DemoData.seedSecondAccount(into: demoStore)
                let second = DemoData.model(for: DemoData.secondAccount, store: demoStore)
                await second.loadCached()
                demoModels.append(second)
            }
            for model in demoModels {
                model.onListReloaded = { [weak self] in self?.rejudge() }
                model.trust = trust
            }
            isSettingUp = DemoMode.setupStep != nil
            store = demoStore
            models = demoModels
            trust.lists = DemoData.trustListsStore()
            if isSettingUp { trust.lists.lists = TrustLists() }
            trust.junk = DemoData.junkFilter
            currentAccountID = DemoData.account.id
            rejudge()
        } catch {
            errorMessage = ErrorText.readable(error)
        }
    }
    #endif

    private func ensureStore() throws -> MailStore {
        if let store { return store }
        let created = try openStore()
        store = created
        return created
    }
}

public struct BlockedSender: Hashable, Sendable {
    public let accountID: String
    public let account: String
    public let address: String

    public init(accountID: String, account: String, address: String) {
        self.accountID = accountID
        self.account = account
        self.address = address
    }
}
