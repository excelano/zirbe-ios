// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The headless background poll. iOS occasionally wakes the app (BGTaskScheduler
// app-refresh) and runs this with no UI on screen: open the store, find the
// saved accounts and their device-bound Keychain credentials, and run one inbox sync.
//
// This is the background ceiling, and deliberately so. There is no instant push:
// real push needs a server to hold the connection and notify the device, and the
// no-backend privacy posture forbids one. So new mail surfaces three ways, in
// descending immediacy: live while the inbox is foregrounded (IMAP IDLE), at the
// next background poll iOS grants, and on pull-to-refresh. This is the middle one.

import Foundation
import Logging
import ZirbeMail
import ZirbeTrust

/// The outcome of one background poll, for the caller to act on. `.newMail`
/// carries the arrival candidates, which the notification rules may still
/// drop, every unseen inbox message, which those rules count for the app
/// badge, and the trust those rules judge senders and name them by.
/// `.upToDate` means the sync ran but found nothing new, and still carries the
/// unseen mail and the trust, so the badge follows lists changed while the app
/// was closed; `.failed` means it couldn't run (no account, no password,
/// server unreachable).
public enum BackgroundRefreshResult: Sendable {
    case newMail([NewMailItem], unread: [NewMailItem], trust: Trust)
    case upToDate(unread: [NewMailItem], trust: Trust)
    case failed
}

/// The background inbox poll, run headless when iOS grants the app refresh time.
public enum BackgroundRefresh {
    /// The BGTaskScheduler task identifier. Declared in the app's Info.plist
    /// under `BGTaskSchedulerPermittedIdentifiers` and handled by the app's
    /// `.backgroundTask(.appRefresh:)`; the app target schedules and reschedules
    /// requests against it.
    public static let taskIdentifier = "com.excelano.Zirbe.refresh"

    /// Sync the inbox once, if an account and its stored password are both
    /// present. Best effort by design: any failure — no account signed in, no
    /// Keychain password, the server unreachable on the background's brief, lossy
    /// network — returns without throwing, since a missed poll is covered by the
    /// next one and by the foreground sync on reopen. The fresh connection is
    /// closed before returning so nothing lingers while the app is suspended.
    /// Returns the poll's outcome, so the caller can notify for new mail and report
    /// task completion to the scheduler. New arrivals are read against the stored
    /// high-water mark before it is advanced, so the same mail is never notified
    /// twice across polls.
    @discardableResult
    public static func run(book: any ContactReader) async -> BackgroundRefreshResult {
        guard let store = try? MailStore(path: StoreLocation.databasePath()) else { return .failed }
        return await run(store: store, credentials: KeychainStore(), oauth: OAuthClient(), book: book, defaults: .standard, junk: .device) {
            SyncService(account: $0, store: store)
        }
    }

    static func run(
        store: MailStore,
        credentials: any CredentialStore,
        oauth: OAuthClient,
        book: any ContactReader,
        defaults: UserDefaults,
        junk: JunkFilterStore,
        makeSync: (Account) -> SyncService
    ) async -> BackgroundRefreshResult {
        guard let accounts = try? await store.accounts() else { return .failed }
        let contacts = readBook(book)
        if !contacts.isEmpty {
            try? await store.setPeople(TrustCenter.people(lists: TrustListsStore.saved(in: defaults), book: contacts))
        }
        var arrivals: [NewMailItem] = []
        var anySynced = false
        for account in accounts {
            guard let credential = try? credentials.credential(for: account.id) else { continue }
            let login = credential.login(accountID: account.id, store: credentials, client: oauth)
            let sync = makeSync(account)
            let found: [NewMailItem]?
            do {
                found = try await poll(account, login: login, sync: sync, store: store)
            } catch MailEngineError.authenticationRejected {
                try? credentials.delete(for: account.id)
                found = nil
            } catch {
                found = nil
            }
            await sync.disconnect()
            if let found {
                arrivals += found
                anySynced = true
            }
        }
        guard anySynced else { return .failed }
        var unread: [NewMailItem] = []
        for account in accounts {
            unread += (try? await store.unreadInboxItems(accountID: account.id)) ?? []
        }
        let trust = trust(accounts: accounts, defaults: defaults, book: contacts)
        let listed = Dictionary(grouping: (arrivals + unread).compactMap { item in item.threadID.map { (item.accountID, $0) } }, by: \.0)
            .mapValues { Set($0.map(\.1)) }
        if !listed.isEmpty {
            do {
                let verdicts = try await JunkVerdicts.likelyJunk(
                    in: accounts, source: store, trust: trust, filter: await junk.current, tokensFor: listed, limit: junkReadLimit
                )
                arrivals = JunkVerdicts.marking(arrivals, in: verdicts)
                unread = JunkVerdicts.marking(unread, in: verdicts)
            } catch {
                log.error("Judging the poll's mail for junk failed, so none of it is marked: \(String(describing: error))")
            }
        }
        guard !arrivals.isEmpty else { return .upToDate(unread: unread, trust: trust) }
        return .newMail(arrivals, unread: unread, trust: trust)
    }

    private static let log = Logger(label: "zirbe.background")

    static let junkReadLimit = Duration.seconds(10)

    static func trust(accounts: [Account], defaults: UserDefaults, book: [TrustPerson]) -> Trust {
        Trust(
            lists: TrustListsStore.saved(in: defaults),
            book: book.map { (address: $0.address, name: $0.name) },
            accounts: accounts.map(\.trustAccount)
        )
    }

    static func readBook(_ book: any ContactReader) -> [TrustPerson] {
        DemoMode.isActive || book.access == .none ? [] : book.read()
    }

    private static func poll(
        _ account: Account,
        login: MailLogin,
        sync: SyncService,
        store: MailStore
    ) async throws -> [NewMailItem] {
        try await sync.syncInbox(login: login)
        let arrivals = try await store.unnotifiedInboxArrivals(accountID: account.id)
        try await store.markNotificationWatermark(accountID: account.id)
        return arrivals
    }
}
