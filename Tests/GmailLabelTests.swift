import Foundation
import Testing
@testable import Postie

@Suite("Gmail labels and categories", .timeLimit(.minutes(1)))
struct GmailLabelTests {
    @Test("Nested user labels build a sorted tree and merge unread counts across accounts")
    func labelTree() {
        let labels = [
            GmailLabel(id: "Label_1", name: "Support/Open Tickets", type: .user, labelListVisibility: "labelShow", messagesUnread: 3),
            GmailLabel(id: "Label_2", name: "Support", type: .user, labelListVisibility: "labelShow", messagesUnread: 1),
            GmailLabel(id: "Label_3", name: "Work/2026/Invoices", type: .user, labelListVisibility: nil, messagesUnread: 2),
            GmailLabel(id: "Label_4", name: "Support/Open Tickets", type: .user, labelListVisibility: "labelShow", messagesUnread: 4),
            GmailLabel(id: "Label_5", name: "ArchiveNotes", type: .user, labelListVisibility: "labelHide", messagesUnread: 5),
            GmailLabel(id: "CATEGORY_UPDATES", name: "CATEGORY_UPDATES", type: .system, labelListVisibility: nil, messagesUnread: 10),
            GmailLabel(id: "CATEGORY_UPDATES", name: "CATEGORY_UPDATES", type: .system, labelListVisibility: nil, messagesUnread: 7)
        ]

        let sections = GmailLabelTree.build(from: labels)
        #expect(sections.visible.map(\.name) == ["Support", "Work"])
        #expect(sections.visible[0].isSelectable == true)
        #expect(sections.visible[0].unreadCount == 1)
        #expect(sections.visible[0].children.map(\.name) == ["Open Tickets"])
        #expect(sections.visible[0].children[0].fullName == "Support/Open Tickets")
        #expect(sections.visible[0].children[0].unreadCount == 7)

        #expect(sections.visible[1].isSelectable == false)
        #expect(sections.visible[1].children.first?.name == "2026")
        #expect(sections.visible[1].children.first?.isSelectable == false)
        #expect(sections.visible[1].children.first?.children.first?.fullName == "Work/2026/Invoices")
        #expect(sections.visible[1].children.first?.children.first?.unreadCount == 2)

        #expect(sections.hidden.map(\.name) == ["ArchiveNotes"])
        #expect(sections.hidden[0].unreadCount == 5)

        let categories = GmailLabelTree.categoryUnreadCounts(from: labels)
        #expect(categories[.updates] == 17)
        #expect(categories[.promotions] == nil)
    }

    @Test("GmailAPI lists labels, fetches unread counts, and queries threads by label ID")
    func apiRequests() async throws {
        let transport = LabelFixtureTransport()
        let api = GmailAPI(transport: transport) { "token" }

        let labels = try await api.labels()
        #expect(labels.map(\.id) == ["CATEGORY_UPDATES", "Label_1"])
        #expect(labels[0].type == .system)
        #expect(labels[1].type == .user)

        let unread = try await api.labelUnreadCount(id: "Label_1")
        #expect(unread == 6)

        await #expect(throws: GmailError.invalidResponse) { try await api.labelUnreadCount(id: "../profile") }

        let page = try await api.threads(labelID: "Label_1", matching: "invoice", pageToken: "p1")
        #expect(page.conversations.map(\.id) == ["a1"])

        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.httpMethod == "GET" })
        let threadRequest = try #require(requests.first { $0.url?.path.hasSuffix("/threads") == true })
        let query = try #require(URLComponents(url: try #require(threadRequest.url), resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(URLQueryItem(name: "labelIds", value: "Label_1")))
        #expect(query.contains(URLQueryItem(name: "q", value: "invoice")))
        #expect(query.contains(URLQueryItem(name: "pageToken", value: "p1")))
    }

    @Test("Reader store loads labels, filters by label/category, and archives in place")
    @MainActor
    func readerStoreLabels() async throws {
        let api = StubLabelAPI()
        let store = GmailReaderStore(api: api)
        await store.refresh(isUserInitiated: true)
        #expect(store.labels.count == 2)
        #expect(store.labels.first { $0.id == "Label_1" }?.messagesUnread == 3)
        #expect(store.labels.first { $0.id == "CATEGORY_PROMOTIONS" }?.messagesUnread == 9)

        store.changeDestination(.label(name: "Support/Open Tickets"))
        await store.refresh(isUserInitiated: true)
        #expect(store.conversations.map(\.id) == ["a1"])
        #expect(api.queriedLabelIDs == ["Label_1"])

        let searchPage = try await store.search("urgent", inLabelNamed: .label(name: "Support/Open Tickets"), pageToken: nil)
        #expect(searchPage.conversations.map(\.id) == ["a1"])
        #expect(api.lastQuery == "urgent")

        await store.archiveInPlace("a1")
        #expect(api.removedInboxThreadIDs == ["a1"])
        #expect(store.conversations.map(\.id) == ["a1"])
        #expect(store.conversations.first?.labelIDs.contains("INBOX") == false)

        // Switching to a label this account does not own clears results cleanly without error.
        store.changeDestination(.label(name: "Missing"))
        await store.refresh(isUserInitiated: true)
        #expect(store.conversations.isEmpty)
        #expect(store.mailboxError == nil)
    }

    @Test("MailHub merges labels and category unread counts across accounts")
    @MainActor
    func hubMerging() async {
        let creds = GoogleCredentials(
            refreshToken: "", accessToken: "", expiresAt: .distantFuture, scopes: Set(GoogleOAuthClient.requiredScopes)
        )
        let accounts = AccountStore(vault: MemoryAccountVault([
            StoredAccount(identity: GoogleIdentity(id: "acc1", email: "one@example.com", name: nil), credentials: creds, addedAt: Date()),
            StoredAccount(identity: GoogleIdentity(id: "acc2", email: "two@example.com", name: nil), credentials: creds, addedAt: Date().addingTimeInterval(1))
        ]))
        accounts.restore()
        let hub = MailHub(accounts: accounts, persistsMail: false, syncsInBackground: false) { id in
            let api = StubLabelAPI()
            api.userLabelUnread = id == "acc1" ? 2 : 5
            api.promoUnread = id == "acc1" ? 4 : 6
            return api
        }
        await hub.reconcile()
        await hub.refresh(isUserInitiated: true)

        #expect(hub.categoryUnreadCounts[.promotions] == 10)
        #expect(hub.labelSections.visible.first?.children.first?.unreadCount == 7)
    }
}

private actor LabelFixtureTransport: GmailTransport {
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> GmailHTTPResponse {
        requests.append(request)
        let path = request.url?.path ?? ""
        if path.hasSuffix("/labels") {
            let body = #"{"labels":[{"id":"INBOX","name":"INBOX","type":"system"},{"id":"CATEGORY_UPDATES","name":"CATEGORY_UPDATES","type":"system"},{"id":"Label_1","name":"Work/Receipts","type":"user","labelListVisibility":"labelShow"}]}"#
            return GmailHTTPResponse(data: Data(body.utf8), statusCode: 200)
        }
        if path.hasSuffix("/labels/Label_1") {
            return GmailHTTPResponse(data: Data(#"{"id":"Label_1","messagesUnread":6}"#.utf8), statusCode: 200)
        }
        if path.hasSuffix("/threads") {
            return GmailHTTPResponse(data: Data(#"{"threads":[{"id":"a1","snippet":"Receipt"}]}"#.utf8), statusCode: 200)
        }
        return GmailHTTPResponse(data: GmailFixtures.thread(request.url?.lastPathComponent ?? "a1"), statusCode: 200)
    }
}

@MainActor
private final class StubLabelAPI: GmailReading, GmailLabelReading, GmailMutating {
    var queriedLabelIDs: [String] = []
    var lastQuery: String?
    var removedInboxThreadIDs: [String] = []
    var userLabelUnread = 3
    var promoUnread = 9

    func unreadInboxCount() async throws -> Int { 0 }
    func mailbox(_ mailbox: Mailbox, pageToken: String?) async throws -> GmailPage {
        GmailPage(conversations: [], nextPageToken: nil)
    }
    func conversation(id: String) async throws -> GmailConversation {
        try GmailFixtures.conversation(id)
    }
    func labels() async throws -> [GmailLabel] {
        [
            GmailLabel(id: "CATEGORY_PROMOTIONS", name: "CATEGORY_PROMOTIONS", type: .system, labelListVisibility: nil),
            GmailLabel(id: "Label_1", name: "Support/Open Tickets", type: .user, labelListVisibility: "labelShow")
        ]
    }
    func labelUnreadCount(id: String) async throws -> Int {
        id == "Label_1" ? userLabelUnread : promoUnread
    }
    func threads(labelID: String, matching query: String?, pageToken: String?) async throws -> GmailPage {
        queriedLabelIDs.append(labelID)
        lastQuery = query
        return GmailPage(conversations: [try GmailFixtures.conversation("a1", includeBody: false)], nextPageToken: nil)
    }
    func archive(threadID: String) async throws {}
    func trash(threadID: String) async throws {}
    func untrash(threadID: String) async throws {}
    func setLabel(_ label: String, on: Bool, threadID: String) async throws {
        if label == "INBOX" && !on { removedInboxThreadIDs.append(threadID) }
    }
}
