// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import ZirbeTrust

enum JunkVerdicts {
    static func likelyJunk(
        in accounts: [Account],
        source: any TrustFactsSource,
        trust: Trust,
        filter: JunkFilter,
        tokensFor threads: [String: Set<String>],
        limit: Duration
    ) async throws -> Set<ThreadKey> {
        var owners: [String] = []
        var conversations: [TrustConversation] = []
        for account in accounts {
            let wanted = threads[account.id] ?? []
            let read = try await bounded(by: limit) { try await source.trustFacts(accountID: account.id, tokensFor: wanted) }
            owners += read.map { _ in account.id }
            conversations += read
        }
        let judged = trust.judge(conversations, filter: filter).conversations
        return Set(zip(owners, judged).filter { $0.1.likelyJunk }.map { ThreadKey(accountID: $0.0, threadID: $0.1.id) })
    }

    static func marking(_ items: [NewMailItem], in junk: Set<ThreadKey>) -> [NewMailItem] {
        items.map { item in
            var item = item
            item.likelyJunk = item.threadID.map { junk.contains(ThreadKey(accountID: item.accountID, threadID: $0)) } ?? false
            return item
        }
    }
}
