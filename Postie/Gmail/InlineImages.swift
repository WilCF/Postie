import Foundation

/// An inline image referenced from an HTML message body via a `cid:` URL.
nonisolated struct InlineImage: Codable, Equatable, Hashable, Sendable {
    let contentID: String
    let messageID: String
    let partID: String
    let attachmentID: String?
    let mimeType: String
    let size: Int
    let data: Data?

    static let maximumBytes = 10_000_000
    static let maximumCachedInlineBytes = 2_000_000

    /// Download descriptor so remote CID parts reuse Postie's existing attachment loader and disk cache.
    var attachment: MailAttachment? {
        guard let attachmentID, !attachmentID.isEmpty else { return nil }
        let safePart = partID.isEmpty ? "cid" : partID
        let ext = Self.fileExtension(for: mimeType)
        return MailAttachment(
            messageID: messageID,
            partID: safePart,
            attachmentID: attachmentID,
            filename: "inline-\(safePart).\(ext)",
            mimeType: mimeType,
            size: size
        )
    }

    /// Data URI ready for `EmailHTMLPolicy`'s `img-src data:` CSP, or nil when MIME type or size is unsafe.
    func dataURI(for bytes: Data) -> String? {
        guard let mime = Self.sanitizedMIMEType(mimeType), !bytes.isEmpty, bytes.count <= Self.maximumBytes else {
            return nil
        }
        return "data:\(mime);base64,\(bytes.base64EncodedString())"
    }

    @concurrent
    static func readFile(_ url: URL) async throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= maximumBytes else { throw GmailError.invalidResponse }
        return try Data(contentsOf: url)
    }

    static func sanitizedMIMEType(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let base = raw.lowercased().split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard base.hasPrefix("image/") else { return nil }
        let subtype = base.dropFirst("image/".count)
        guard !subtype.isEmpty, subtype.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".+-".contains($0)) }) else {
            return nil
        }
        return base
    }

    private static func fileExtension(for mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "image/jpeg", "image/jpg": "jpg"
        case "image/png": "png"
        case "image/gif": "gif"
        case "image/webp": "webp"
        case "image/bmp": "bmp"
        case "image/tiff": "tiff"
        case "image/svg+xml": "svg"
        default: "img"
        }
    }
}

nonisolated enum CIDImageResolver {
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?i)((?:src|background)\s*=\s*(?:"|')?|url\(\s*(?:"|')?)cid:([^"'\s)>]+)"#
    )

    static func normalize(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded = trimmed.removingPercentEncoding { trimmed = decoded }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func referencedCIDs(in html: String) -> Set<String> {
        guard html.range(of: "cid:", options: .caseInsensitive) != nil else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var result: Set<String> = []
        for match in pattern.matches(in: html, range: range) {
            guard let cidRange = Range(match.range(at: 2), in: html) else { continue }
            let normalized = normalize(String(html[cidRange]))
            if !normalized.isEmpty { result.insert(normalized) }
        }
        return result
    }

    static func replaceCIDs(in html: String, with dataURIs: [String: String]) -> String {
        guard !dataURIs.isEmpty, html.range(of: "cid:", options: .caseInsensitive) != nil else { return html }
        var result = html
        let matches = pattern.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let prefixRange = Range(match.range(at: 1), in: result),
                  let cidRange = Range(match.range(at: 2), in: result) else { continue }
            let key = normalize(String(result[cidRange]))
            guard let uri = dataURIs[key] else { continue }
            result.replaceSubrange(fullRange, with: String(result[prefixRange]) + uri)
        }
        return result
    }

    static func resolveInline(html: String, images: [InlineImage]) -> String {
        guard !images.isEmpty, html.range(of: "cid:", options: .caseInsensitive) != nil else { return html }
        var uris: [String: String] = [:]
        for image in images {
            guard let bytes = image.data, let uri = image.dataURI(for: bytes) else { continue }
            uris[image.contentID] = uri
        }
        return replaceCIDs(in: html, with: uris)
    }

    static func stripOversizedInlineData(from images: [InlineImage]) -> [InlineImage] {
        images.map { image in
            guard image.attachmentID != nil, let data = image.data, data.count > InlineImage.maximumCachedInlineBytes else { return image }
            return InlineImage(
                contentID: image.contentID,
                messageID: image.messageID,
                partID: image.partID,
                attachmentID: image.attachmentID,
                mimeType: image.mimeType,
                size: image.size,
                data: nil
            )
        }
    }
}

extension GmailThreadResource.Part {
    /// Embedded `image/*` MIME parts that carry a `Content-ID` and are not explicit file attachments.
    nonisolated func inlineImages(messageID: String) -> [InlineImage] {
        var seen: Set<String> = []
        return collectInlineImages(messageID: messageID, seen: &seen)
    }

    nonisolated private func collectInlineImages(messageID: String, seen: inout Set<String>) -> [InlineImage] {
        guard mimeType?.lowercased() != "message/rfc822" else { return [] }
        let disposition = header("Content-Disposition").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawCID = header("Content-ID")
        if !disposition.hasPrefix("attachment"),
           !rawCID.isEmpty,
           let mime = InlineImage.sanitizedMIMEType(mimeType) {
            let cid = CIDImageResolver.normalize(rawCID)
            let data = body?.data.flatMap { $0.isEmpty ? nil : GmailText.base64URL($0) }
            let attachmentID = body?.attachmentId.flatMap { $0.isEmpty ? nil : $0 }
            if !cid.isEmpty, (data != nil || attachmentID != nil), seen.insert(cid).inserted {
                let size = body?.size ?? data?.count ?? 0
                if size <= InlineImage.maximumBytes {
                    return [InlineImage(
                        contentID: cid,
                        messageID: messageID,
                        partID: partId ?? "",
                        attachmentID: attachmentID,
                        mimeType: mime,
                        size: size,
                        data: data
                    )]
                }
            }
        }
        return (parts ?? []).flatMap { $0.collectInlineImages(messageID: messageID, seen: &seen) }
    }
}
