import AppKit
import SwiftUI

/// The Gmail reader: folders, the conversation list and the open conversation.
/// What it does with them lives in `InboxModel`; the columns are their own views.
struct GmailInboxView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.undoManager) private var undoManager
    @State private var screensAwake = true
    @State private var model: InboxModel
    @FocusState private var listIsFocused: Bool
    @FocusState private var searchIsFocused: Bool

    init(hub: MailHub) {
        _model = State(initialValue: InboxModel(hub: hub))
    }

    private var hub: MailHub { model.hub }

    private var readerIsActive: Bool { scenePhase == .active && appearsActive && screensAwake }

    private var sidebarSelection: Binding<SidebarDestination?> {
        Binding(
            get: { hub.destination },
            set: { destination in
                if let destination { model.changeDestination(destination) }
            }
        )
    }

    private struct MailboxRequest: Hashable {
        let destination: SidebarDestination
        let accounts: [String]
    }

    private struct SelectionRequest: Hashable {
        let id: ConversationKey?
        let mailboxVersion: Int
        let retry: Int
        let readerIsActive: Bool
    }

    var body: some View {
        let actions = model.mailActions
        NavigationSplitView {
            MailboxSidebar(selection: sidebarSelection, badges: hub.sidebarBadges,
                           categoryBadges: hub.categoryUnreadCounts, labels: hub.labelSections)
                .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
        } content: {
            ConversationListView(model: model, listIsFocused: $listIsFocused)
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 440)
                .overlay(alignment: .bottom) {
                    MailStatusTray(removal: model.removalNotice,
                                   dismissRemoval: model.dismissRemovalNotice,
                                   queuedNoticeID: hub.queuedMessageNoticeID,
                                   showOutbox: { model.changeMailbox(.outbox); hub.dismissQueuedMessageNotice() },
                                   dismissQueued: hub.dismissQueuedMessageNotice)
                }
        } detail: {
            ConversationDetailView(model: model)
                .navigationSplitViewColumnWidth(min: 420, ideal: 620)
        }
        .navigationTitle(hub.destinationTitle)
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search")
        .searchFocused($searchIsFocused)
        .toolbar { MailToolbar(actions: actions) }
        .focusedSceneValue(\.mailActions, actions)
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        // Each message gets its own window, so the mailbox stays usable while writing.
        .onChange(of: model.composer) { _, draft in
            guard let draft else { return }
            openWindow(id: "composer", value: draft)
            model.composer = nil
        }
        // Also runs when an account is added, so its mail appears without choosing a folder again.
        .task(id: MailboxRequest(destination: hub.destination, accounts: hub.sessions.map(\.id))) {
            await hub.refresh()
        }
        // Searches as you type, after a short pause. A new keystroke cancels the pending request.
        .task(id: model.searchRequest) {
            guard model.applySearch() else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await hub.performSearch()
        }
        // Invalidate a pending read immediately; activity in a composer/settings window doesn't count.
        .onChange(of: readerIsActive, initial: true) {
            model.setReaderActive(readerIsActive)
        }
        .onDisappear { model.setReaderActive(false) }
        // macOS can leave the app active while the display sleeps.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            screensAwake = false
            model.setReaderActive(false)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            screensAwake = true
        }
        .task(id: SelectionRequest(id: model.selectedID, mailboxVersion: hub.mailboxVersion,
                                   retry: model.selectionRetry, readerIsActive: readerIsActive)) {
            guard !Task.isCancelled else { return }
            model.setReaderActive(readerIsActive)
            await model.openSelection()
        }
        .onChange(of: model.conversationKeys, initial: true) {
            model.reconcileSelection()
        }
        .alert("Could not open the draft", isPresented: Binding(get: { model.draftError != nil }, set: { if !$0 { model.draftError = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.draftError ?? "")
        }
        .onChange(of: model.listFocusRequest) {
            if !searchIsFocused, model.composer == nil { listIsFocused = true }
        }
    }
}
