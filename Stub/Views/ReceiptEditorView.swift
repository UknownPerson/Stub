import SwiftUI
import SwiftData

struct ReceiptEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var syncCoordinator: SyncCoordinator
    @Bindable var document: ReceiptDocument
    let isEditable: Bool

    init(document: ReceiptDocument, isEditable: Bool = true) {
        self.document = document
        self.isEditable = isEditable
    }

    var body: some View {
        ScrollView {
            ReceiptPaperView(document: document, isEditable: isEditable)
                .padding(.top, 10)
                .padding(.bottom, 24)
        }
        .background(PaperangColors.canvas.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if isEditable { syncSectionLabels() }
        }
        .onChange(of: isEditable) { _, editable in
            if editable { syncSectionLabels() }
        }
        .onChange(of: syncFingerprint) { _, _ in
            try? modelContext.save()
            syncCoordinator.localChangeOccurred()
        }
    }

    private func syncSectionLabels() {
        var changed = false
        for section in document.sections {
            let target: String
            switch section.kind {
            case .mustDo: target = "MUST DO"
            case .tryTodo: target = "TRY TODO"
            case .routine: target = "Habits"
            }

            if section.subtitle == "必做" || section.subtitle == "尝试完成" || section.subtitle == "习惯" || section.subtitle == "Habit" {
                section.subtitle = target
                changed = true
            }
        }

        if changed {
            document.touch()
            try? modelContext.save()
        }
    }

    private var syncFingerprint: String {
        var parts = [document.brand, document.subtitle, document.slogan]
        for section in document.sections.sorted(by: { $0.order < $1.order }) {
            parts.append(contentsOf: [section.id.uuidString, section.kindRaw, section.title, section.subtitle, String(section.order)])
            for item in section.items.sorted(by: { $0.order < $1.order }) {
                parts.append(contentsOf: [
                    item.id.uuidString,
                    item.text,
                    item.detail,
                    String(item.isCompleted),
                    String(item.progress),
                    String(item.order),
                ])
            }
        }
        return parts.joined(separator: "\u{1F}")
    }
}
