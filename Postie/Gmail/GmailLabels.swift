import Foundation

/// Standard Gmail inbox categories shown under the collapsible Categories group in Gmail's sidebar.
nonisolated enum GmailCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case social = "CATEGORY_SOCIAL"
    case updates = "CATEGORY_UPDATES"
    case forums = "CATEGORY_FORUMS"
    case promotions = "CATEGORY_PROMOTIONS"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .social: String(localized: "Social", comment: "Gmail category name")
        case .updates: String(localized: "Updates", comment: "Gmail category name")
        case .forums: String(localized: "Forums", comment: "Gmail category name")
        case .promotions: String(localized: "Promotions", comment: "Gmail category name")
        }
    }

    var symbol: String {
        switch self {
        case .social: "person.2"
        case .updates: "info.circle"
        case .forums: "bubble.left.and.bubble.right"
        case .promotions: "tag"
        }
    }
}

/// What the sidebar currently selects: a system mailbox, a Gmail category, or a user label path.
nonisolated enum SidebarDestination: Hashable, Sendable {
    case mailbox(Mailbox)
    case category(GmailCategory)
    case label(name: String)

    var mailbox: Mailbox? {
        if case .mailbox(let mailbox) = self { mailbox } else { nil }
    }

    var category: GmailCategory? {
        if case .category(let category) = self { category } else { nil }
    }

    var labelName: String? {
        if case .label(let name) = self { name } else { nil }
    }

    var title: String {
        switch self {
        case .mailbox(let mailbox): mailbox.title
        case .category(let category): category.title
        case .label(let name): name
        }
    }

    var symbol: String {
        switch self {
        case .mailbox(let mailbox): mailbox.symbol
        case .category(let category): category.symbol
        case .label: "tag"
        }
    }

    var gmailLabelID: String? {
        if case .category(let category) = self { category.rawValue } else { nil }
    }
}

nonisolated struct GmailLabel: Identifiable, Equatable, Hashable, Sendable {
    enum LabelType: String, Codable, Sendable {
        case system
        case user
    }

    let id: String
    let name: String
    let type: LabelType
    let labelListVisibility: String?
    var messagesUnread: Int = 0

    var isHidden: Bool { labelListVisibility == "labelHide" }
    var category: GmailCategory? { GmailCategory(rawValue: id) }
}

nonisolated struct GmailLabelListResponse: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let id: String
        let name: String
        let type: String?
        let labelListVisibility: String?
    }
    let labels: [Entry]?
}

nonisolated struct GmailLabelDetailResponse: Decodable, Sendable {
    let id: String
    let messagesUnread: Int?
}

/// Optional capability protocol matching `GmailSearching` / `GmailAttachmentLoading`.
nonisolated protocol GmailLabelReading: Sendable {
    func labels() async throws -> [GmailLabel]
    func labelUnreadCount(id: String) async throws -> Int
    func threads(labelID: String, matching query: String?, pageToken: String?) async throws -> GmailPage
}

/// One node in the nested Gmail label sidebar tree (`Support` -> `Open Tickets`).
nonisolated struct GmailLabelNode: Identifiable, Equatable, Hashable, Sendable {
    var id: String { fullName }
    let name: String
    let fullName: String
    let unreadCount: Int
    let isSelectable: Bool
    let children: [GmailLabelNode]
}

nonisolated struct GmailLabelSections: Equatable, Sendable {
    let visible: [GmailLabelNode]
    let hidden: [GmailLabelNode]

    static let empty = GmailLabelSections(visible: [], hidden: [])
    var isEmpty: Bool { visible.isEmpty && hidden.isEmpty }
}

nonisolated enum GmailLabelTree {
    /// Splits Gmail user labels on `/` into nested trees, merging identical paths across accounts.
    static func build(from labels: [GmailLabel]) -> GmailLabelSections {
        var visibleEntries: [String: Int] = [:]
        var hiddenEntries: [String: Int] = [:]
        for label in labels where label.type == .user && !label.name.isEmpty {
            if label.isHidden {
                hiddenEntries[label.name, default: 0] += max(0, label.messagesUnread)
            } else {
                visibleEntries[label.name, default: 0] += max(0, label.messagesUnread)
            }
        }
        return GmailLabelSections(
            visible: buildNodes(from: visibleEntries),
            hidden: buildNodes(from: hiddenEntries)
        )
    }

    static func categoryUnreadCounts(from labels: [GmailLabel]) -> [GmailCategory: Int] {
        var counts: [GmailCategory: Int] = [:]
        for label in labels {
            if let category = label.category {
                counts[category, default: 0] += max(0, label.messagesUnread)
            }
        }
        return counts
    }

    private final class MutableNode {
        let name: String
        let fullName: String
        var unreadCount = 0
        var isSelectable = false
        var children: [String: MutableNode] = [:]

        init(name: String, fullName: String) {
            self.name = name
            self.fullName = fullName
        }

        func freeze() -> GmailLabelNode {
            GmailLabelNode(
                name: name,
                fullName: fullName,
                unreadCount: unreadCount,
                isSelectable: isSelectable,
                children: children.values
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    .map { $0.freeze() }
            )
        }
    }

    private static func buildNodes(from entries: [String: Int]) -> [GmailLabelNode] {
        var roots: [String: MutableNode] = [:]
        for (rawPath, unread) in entries {
            let parts = rawPath.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let segments = parts.isEmpty ? [rawPath] : parts
            var path = ""
            var parent: MutableNode?
            for (index, segment) in segments.enumerated() {
                path = path.isEmpty ? segment : path + "/" + segment
                let isLeaf = index == segments.count - 1
                let existing = parent.map { $0.children[segment] } ?? roots[segment]
                let node: MutableNode
                if let existing {
                    node = existing
                } else {
                    node = MutableNode(name: segment, fullName: isLeaf ? rawPath : path)
                    if let parent {
                        parent.children[segment] = node
                    } else {
                        roots[segment] = node
                    }
                }
                if isLeaf {
                    node.isSelectable = true
                    node.unreadCount += unread
                }
                parent = node
            }
        }
        return roots.values
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { $0.freeze() }
    }
}
