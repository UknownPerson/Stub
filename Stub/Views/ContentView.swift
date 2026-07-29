import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var syncCoordinator: SyncCoordinator
    @Query(sort: \ReceiptDocument.dateText, order: .forward) private var documents: [ReceiptDocument]
    @State private var selectedDocumentID: UUID?
    private let dayChangeTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if !documents.isEmpty {
                ReceiptHistoryView(documents: documents, selectedDocumentID: $selectedDocumentID)
            } else {
                ProgressView("正在准备今日收据…")
            }
        }
        .tint(.black)
        .background(PaperangColors.canvas.ignoresSafeArea())
        .onAppear { ensureTodayDocument() }
        .onReceive(dayChangeTimer) { _ in ensureTodayDocument() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                ensureTodayDocument()
                syncCoordinator.sceneBecameActive()
            }
        }
        .onChange(of: documents.count) { _, _ in selectTodayIfNeeded() }
    }

    private func ensureTodayDocument() {
        let today = ReceiptDocument.todayText()
        guard !documents.contains(where: { $0.dateText == today }) else {
            selectTodayIfNeeded()
            return
        }

        // 每天都是一张全新的收据；历史内容保留在原文档中，不再跨日清空。
        modelContext.insert(ReceiptDocument.makeDefault())
        try? modelContext.save()
        syncCoordinator.localChangeOccurred()
        selectTodayIfNeeded()
    }

    private func selectTodayIfNeeded() {
        let today = ReceiptDocument.todayText()
        if let todayDocument = documents.last(where: { $0.dateText == today }) {
            selectedDocumentID = todayDocument.id
        } else if let latest = documents.last {
            selectedDocumentID = latest.id
        }
    }
}

struct ReceiptHistoryView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var syncCoordinator: SyncCoordinator
    let documents: [ReceiptDocument]
    @Binding var selectedDocumentID: UUID?
    @StateObject private var printCoordinator = PrintCoordinator()
    @State private var showPrinterManagement = false
    @State private var photoSaveState: PhotoSaveState = .idle
    @State private var photoSaveError: String?
    @State private var photoSaveDocumentID: UUID?
    @State private var printingDocumentID: UUID?
    @AppStorage("paperang.printDensity") private var printDensity: Double = 100

    var body: some View {
        GeometryReader { proxy in
            let horizontalMargin = documents.count > 1
                ? ReceiptLayout.historyPageMargin(for: proxy.size.width)
                : ReceiptLayout.minimumPageMargin
            let pageWidth = max(1, proxy.size.width - horizontalMargin * 2)

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(documents) { document in
                        ReceiptEditorView(
                            document: document,
                            isEditable: document.id == selectedDocumentID
                        )
                        .frame(width: pageWidth, height: proxy.size.height)
                        .id(document.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, horizontalMargin, for: .scrollContent)
            .scrollPosition(id: $selectedDocumentID, anchor: .center)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PrintActionBar(
                state: printCoordinator.state,
                photoSaveState: photoSaveState,
                onManage: { showPrinterManagement = true },
                onAccount: { syncCoordinator.accountSheetPresented = true },
                onSave: { saveSelectedReceiptToPhotos() },
                onPrint: { printSelectedReceipt() },
                onCancel: { printCoordinator.cancelPrint() }
            )
            .frame(maxWidth: .infinity)
        }
        .onChange(of: selectedDocumentID) { _, _ in
            // 保存提示只属于发起操作的收据，翻页后立即恢复统一的空闲底栏。
            photoSaveDocumentID = nil
            photoSaveState = .idle
            photoSaveError = nil
        }
        .onChange(of: printCoordinator.state) { _, state in
            handlePrintStateChange(state)
        }
        .sheet(isPresented: $showPrinterManagement) {
            PrinterManagementSheet()
        }
        .alert("打印提示", isPresented: Binding(
            get: { printCoordinator.errorMessage != nil },
            set: { if !$0 { printCoordinator.errorMessage = nil } }
        )) {
            Button("好") { printCoordinator.errorMessage = nil }
        } message: {
            Text(printCoordinator.errorMessage ?? "")
        }
        .alert("保存到相册", isPresented: Binding(
            get: { photoSaveError != nil },
            set: { if !$0 { photoSaveError = nil } }
        )) {
            Button("好") { photoSaveError = nil }
        } message: {
            Text(photoSaveError ?? "")
        }
    }

    private var selectedDocument: ReceiptDocument? {
        documents.first(where: { $0.id == selectedDocumentID }) ?? documents.last
    }

    private func printSelectedReceipt() {
        guard printCoordinator.state.isReady, let document = selectedDocument else { return }
        if document.dateText == ReceiptDocument.todayText() {
            document.touch()
        }
        try? modelContext.save()
        printingDocumentID = document.id
        printCoordinator.startPrint(
            document: document,
            density: UInt8(clamping: Int(printDensity.rounded()))
        )
    }

    private func handlePrintStateChange(_ state: PrintState) {
        switch state {
        case .completed:
            if let printingDocumentID,
               let document = documents.first(where: { $0.id == printingDocumentID }) {
                modelContext.insert(PrintHistoryEntry(document: document))
                try? modelContext.save()
            }
            printingDocumentID = nil
        case .cancelled, .failed:
            printingDocumentID = nil
        default:
            break
        }
    }

    private func saveSelectedReceiptToPhotos() {
        guard photoSaveState != .saving, let document = selectedDocument else { return }
        let documentID = document.id
        photoSaveDocumentID = documentID
        photoSaveState = .saving
        photoSaveError = nil

        Task { @MainActor in
            do {
                let photoImage = RasterRenderer.renderImage(document: document, scale: 3)
                try await PhotoLibrarySaver.save(photoImage)
                guard photoSaveDocumentID == documentID else { return }
                photoSaveState = .saved
            } catch is CancellationError {
                guard photoSaveDocumentID == documentID else { return }
                photoSaveState = .idle
            } catch {
                guard photoSaveDocumentID == documentID else { return }
                photoSaveState = .failed
                photoSaveError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

enum PaperangColors {
    static let canvas = Color(red: 0.94, green: 0.93, blue: 0.90)
    static let paper = Color.white
    static let ink = Color(red: 0.08, green: 0.08, blue: 0.08)
    static let mutedInk = Color(red: 0.36, green: 0.36, blue: 0.34)
    static let line = Color.black.opacity(0.14)
}
