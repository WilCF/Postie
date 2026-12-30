import Foundation
import SQLite3
import Testing
import WebKit
@testable import Postie

@Suite("CID inline images", .timeLimit(.minutes(1)))
struct InlineImageTests {
    private static let pixelBase64 = "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
    private static let pixelData = Data(base64Encoded: pixelBase64)!

    @Test("Inline image parts with data or attachmentId are extracted without explicit filenames")
    func mimeExtraction() throws {
        let object: [String: Any] = [
            "mimeType": "multipart/related",
            "parts": [
                [
                    "partId": "0",
                    "mimeType": "text/html",
                    "body": ["data": Data("<img src=\"cid:logo@example.com\">".utf8).base64EncodedString()]
                ],
                [
                    "partId": "1",
                    "mimeType": "image/gif; name=\"logo.gif\"",
                    "headers": [
                        ["name": "Content-ID", "value": " <Logo@Example.com> "],
                        ["name": "Content-Disposition", "value": "inline"]
                    ],
                    "body": ["data": Self.pixelBase64, "size": Self.pixelData.count]
                ],
                [
                    "partId": "2",
                    "mimeType": "image/png",
                    "headers": [
                        ["name": "Content-ID", "value": "<banner@example.com>"]
                    ],
                    "body": ["attachmentId": "att-banner", "size": 2048]
                ],
                [
                    "partId": "3",
                    "mimeType": "image/png",
                    "headers": [
                        ["name": "Content-ID", "value": "<attached@example.com>"],
                        ["name": "Content-Disposition", "value": "attachment; filename=\"photo.png\""]
                    ],
                    "body": ["attachmentId": "att-file", "size": 4096]
                ],
                [
                    "partId": "4",
                    "mimeType": "text/plain",
                    "headers": [["name": "Content-ID", "value": "<notimage@example.com>"]],
                    "body": ["data": Data("hello".utf8).base64EncodedString()]
                ],
                [
                    "partId": "5",
                    "mimeType": "message/rfc822",
                    "parts": [
                        [
                            "partId": "5.0",
                            "mimeType": "image/gif",
                            "headers": [["name": "Content-ID", "value": "<forwarded@example.com>"]],
                            "body": ["data": Self.pixelBase64]
                        ]
                    ]
                ],
                [
                    "partId": "6",
                    "mimeType": "image/png",
                    "headers": [["name": "Content-ID", "value": "<logo@example.com>"]],
                    "body": ["attachmentId": "duplicate"]
                ]
            ]
        ]
        let part = try JSONDecoder().decode(GmailThreadResource.Part.self, from: JSONSerialization.data(withJSONObject: object))
        let images = part.inlineImages(messageID: "m1")
        #expect(images.count == 2)
        #expect(images[0].contentID == "logo@example.com")
        #expect(images[0].mimeType == "image/gif")
        #expect(images[0].data == Self.pixelData)
        #expect(images[0].attachment == nil)
        #expect(images[1].contentID == "banner@example.com")
        #expect(images[1].mimeType == "image/png")
        #expect(images[1].attachment?.attachmentID == "att-banner")
        #expect(images[1].attachment?.partID == "2")
    }

    @Test("CID resolver replaces src, background, and CSS url references safely")
    func resolver() {
        let html = """
        <p>Reference cid:not-an-image in prose stays untouched.</p>
        <img src="cid:logo%40example.com">
        <img src='CID:Logo@Example.com'>
        <img src=cid:logo@example.com>
        <td background="cid:bg@example.com"></td>
        <div style="background-image: url('cid:bg@example.com')"></div>
        <div style="background-image: url(cid:bg@example.com)"></div>
        <img src="cid:missing@example.com">
        """
        #expect(CIDImageResolver.referencedCIDs(in: html) == ["logo@example.com", "bg@example.com", "missing@example.com"])
        let dataURI = "data:image/gif;base64,\(Self.pixelBase64)"
        let resolved = CIDImageResolver.replaceCIDs(in: html, with: [
            "logo@example.com": dataURI,
            "bg@example.com": dataURI
        ])
        #expect(resolved.contains("Reference cid:not-an-image in prose stays untouched."))
        #expect(resolved.contains("src=\"\(dataURI)\""))
        #expect(resolved.contains("src='\(dataURI)'"))
        #expect(resolved.contains("src=\(dataURI)"))
        #expect(resolved.contains("background=\"\(dataURI)\""))
        #expect(resolved.contains("url('\(dataURI)')"))
        #expect(resolved.contains("url(\(dataURI))"))
        #expect(resolved.contains("src=\"cid:missing@example.com\""))
    }

    @Test("Inline images survive cache reopening and metadata refreshes")
    func cachePersistence() async throws {
        let cache = try await GmailCache.inMemory()
        let session = try await cache.session(for: CachedGmailAccount(id: "a", email: "a@example.com"))
        let inline = InlineImage(
            contentID: "logo@example.com",
            messageID: "m1",
            partID: "1",
            attachmentID: nil,
            mimeType: "image/gif",
            size: Self.pixelData.count,
            data: Self.pixelData
        )
        let full = GmailConversation(id: "t1", subject: "CID", messages: [
            GmailMessage(
                id: "m1",
                senderName: "Alex",
                senderEmail: "alex@example.com",
                recipient: "me@example.com",
                cc: "",
                date: Date(timeIntervalSince1970: 1000),
                snippet: "CID",
                body: "CID",
                bodyLoaded: true,
                htmlBody: "<img src=\"cid:logo@example.com\">",
                inlineImages: [inline],
                labelIDs: ["INBOX"]
            )
        ])
        try await session.saveConversation(full)
        let metadata = GmailConversation(id: "t1", subject: "CID", messages: [
            GmailMessage(
                id: "m1",
                senderName: "Alex",
                senderEmail: "alex@example.com",
                recipient: "me@example.com",
                cc: "",
                date: Date(timeIntervalSince1970: 1000),
                snippet: "CID",
                body: "",
                bodyLoaded: false,
                labelIDs: ["INBOX", "STARRED"]
            )
        ])
        _ = try await session.savePage(GmailPage(conversations: [metadata], nextPageToken: nil), mailbox: .inbox, refreshing: true)
        let saved = try #require(try await session.conversation(id: "t1"))
        #expect(saved.messages.first?.bodyLoaded == true)
        #expect(saved.messages.first?.inlineImages == [inline])
        #expect(saved.isStarred)
    }

    @Test("Pre-v4 cached messages referencing cid: trigger a one-time refresh while plain HTML stays cached")
    func preMigrationCIDRefresh() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mail.sqlite")
        let account = CachedGmailAccount(id: "a", email: "a@example.com")
        do {
            let cache = try await GmailCache.open(at: url)
            let session = try await cache.session(for: account)
            let cid = GmailConversation(id: "t-cid", subject: "Legacy CID", messages: [
                GmailMessage(
                    id: "m-cid", senderName: "Alex", senderEmail: "alex@example.com",
                    recipient: "me@example.com", cc: "", date: Date(timeIntervalSince1970: 1000),
                    snippet: "Legacy", body: "Hi", bodyLoaded: true,
                    htmlBody: "<img src=\"cid:logo@example.com\">", labelIDs: ["INBOX"]
                )
            ])
            let plain = GmailConversation(id: "t-plain", subject: "Legacy Plain", messages: [
                GmailMessage(
                    id: "m-plain", senderName: "Alex", senderEmail: "alex@example.com",
                    recipient: "me@example.com", cc: "", date: Date(timeIntervalSince1970: 1000),
                    snippet: "Plain", body: "Hi", bodyLoaded: true,
                    htmlBody: "<p>Hello</p>", labelIDs: ["INBOX"]
                )
            ])
            try await session.saveConversation(cid)
            try await session.saveConversation(plain)
        }
        do {
            var handle: OpaquePointer?
            #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
            defer { sqlite3_close(handle) }
            #expect(sqlite3_exec(handle, "UPDATE messages SET inlineImages = NULL", nil, nil, nil) == SQLITE_OK)
        }
        let reopened = try await GmailCache.open(at: url)
        let session = try await reopened.session(for: account)
        #expect(try await session.conversation(id: "t-cid")?.messages.first?.bodyLoaded == false)
        #expect(try await session.conversation(id: "t-plain")?.messages.first?.bodyLoaded == true)
    }

    @Test("Resolved CID data URIs render inside WebKit under Postie's email CSP")
    @MainActor
    func rendersInWebKit() async throws {
        let inline = InlineImage(
            contentID: "logo@example.com",
            messageID: "m1",
            partID: "1",
            attachmentID: nil,
            mimeType: "image/gif",
            size: Self.pixelData.count,
            data: Self.pixelData
        )
        let resolved = CIDImageResolver.resolveInline(
            html: "<img id=\"cid-img\" src=\"cid:logo@example.com\">",
            images: [inline]
        )
        let configuration = EmailHTMLPolicy.configuration()
        let view = EmailWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 120), configuration: configuration)
        let coordinator = EmailHTMLWebView.Coordinator()
        defer { EmailHTMLWebView.dismantleNSView(view, coordinator: coordinator) }
        view.navigationDelegate = coordinator
        configuration.userContentController.add(coordinator, contentWorld: EmailHTMLPolicy.world, name: EmailHTMLPolicy.heightHandler)
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        coordinator.heightChanged = { _ in continuation.yield() }
        coordinator.load(html: resolved, dark: false, in: view)
        var iterator = stream.makeAsyncIterator()
        await iterator.next()
        let result = try await view.callAsyncJavaScript("""
        await new Promise(resolve => {
            if (document.readyState === 'complete') resolve();
            else window.addEventListener('load', resolve, { once: true });
        });
        return { width: document.getElementById('cid-img').naturalWidth };
        """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: Any]
        #expect(result?["width"] as? Int == 1)
    }
}
