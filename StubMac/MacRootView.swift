import SwiftData
import SwiftUI

struct MacRootView: View {
    @EnvironmentObject private var sync: SyncCoordinator

    var body: some View {
        Group {
            if sync.isAuthenticated && sync.isReadyForEditing {
                MacContentView()
            } else if sync.isAuthenticated {
                MacPreparingView()
            } else {
                MacLoginView()
            }
        }
        .frame(minWidth: 860, minHeight: 600)
    }
}

struct MacContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var sync: SyncCoordinator
    @Query(sort: \ReceiptDocument.dateText, order: .forward) private var documents: [ReceiptDocument]
    @State private var selectedDocumentID: UUID?
    private let dayChangeTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedDocumentID) {
                Section("收据") {
                    ForEach(documents.reversed()) { document in
                        MacDateRow(document: document)
                            .tag(document.id)
                    }
                }
            }
            .navigationTitle("Stub")
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        } detail: {
            if let document = selectedDocument {
                MacReceiptEditorView(
                    document: document,
                    isEditable: document.dateText == ReceiptDocument.todayText()
                )
            } else {
                ContentUnavailableView("没有收据", systemImage: "list.bullet.rectangle")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    sync.accountSheetPresented = true
                } label: {
                    Label("账号与设备", systemImage: "person.crop.circle")
                }
            }
        }
        .onAppear {
            ensureTodayDocument()
            selectTodayIfNeeded()
        }
        .onReceive(dayChangeTimer) { _ in ensureTodayDocument() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                ensureTodayDocument()
                sync.sceneBecameActive()
            }
        }
        .onChange(of: documents.map(\.id)) { _, _ in selectTodayIfNeeded() }
    }

    private var selectedDocument: ReceiptDocument? {
        documents.first(where: { $0.id == selectedDocumentID }) ?? documents.last
    }

    private func ensureTodayDocument() {
        let today = ReceiptDocument.todayText()
        guard !documents.contains(where: { $0.dateText == today }) else { return }
        modelContext.insert(ReceiptDocument.makeDefault())
        try? modelContext.save()
        sync.localChangeOccurred()
        selectTodayIfNeeded()
    }

    private func selectTodayIfNeeded() {
        if let today = documents.last(where: { $0.dateText == ReceiptDocument.todayText() }) {
            selectedDocumentID = today.id
        } else if selectedDocumentID == nil {
            selectedDocumentID = documents.last?.id
        }
    }
}

private struct MacDateRow: View {
    let document: ReceiptDocument

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: document.dateText == ReceiptDocument.todayText() ? "sun.max.fill" : "doc.text")
                .foregroundStyle(document.dateText == ReceiptDocument.todayText() ? .primary : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.dateText == ReceiptDocument.todayText() ? "今天" : displayDate)
                    .font(.body.weight(.medium))
                Text("\(taskCount) 项任务")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private var taskCount: Int {
        document.sections.reduce(0) { $0 + $1.items.count }
    }

    private var displayDate: String {
        guard let iso = ReceiptDay.isoString(fromDisplay: document.dateText),
              let date = ISO8601DateFormatter.stubDay.date(from: iso) else {
            return document.dateText
        }
        return date.formatted(.dateTime.year().month().day())
    }
}

private extension ISO8601DateFormatter {
    static let stubDay: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter
    }()
}
