import SwiftData
import SwiftUI

enum MacReceiptColors {
    static let canvas = Color(red: 0.94, green: 0.93, blue: 0.90)
    static let paper = Color.white
    static let ink = Color(red: 0.08, green: 0.08, blue: 0.08)
    static let mutedInk = Color(red: 0.36, green: 0.36, blue: 0.34)
    static let line = Color.black.opacity(0.13)
}

enum MacTaskFocus: Hashable {
    case row(UUID)
    case text(UUID)
    case detail(UUID)
    case progress(UUID)
}

struct MacReceiptEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var sync: SyncCoordinator
    @Bindable var document: ReceiptDocument
    let isEditable: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                ForEach(document.sections.sorted(by: { $0.order < $1.order })) { section in
                    MacSectionEditorView(section: section, isEditable: isEditable)
                }
            }
            .padding(34)
            .frame(maxWidth: 820, alignment: .leading)
            .background(MacReceiptColors.paper)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .background(MacReceiptColors.canvas)
        .onChange(of: syncFingerprint) { _, _ in
            guard isEditable else { return }
            document.touch()
            try? modelContext.save()
            sync.localChangeOccurred()
        }
    }

    @ViewBuilder
    private var header: some View {
        if isEditable {
            TextField("品牌名", text: $document.brand)
                .textFieldStyle(.plain)
                .font(.system(size: 42, weight: .black, design: .rounded))
                .multilineTextAlignment(.center)
                .onChange(of: document.brand) { _, value in
                    document.brand = SyncTextLimit.clamp(value, to: SyncTextLimit.receiptBrand)
                }
            TextField("副标题", text: $document.subtitle)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .light, design: .rounded))
                .tracking(4)
                .multilineTextAlignment(.center)
                .onChange(of: document.subtitle) { _, value in
                    document.subtitle = SyncTextLimit.clamp(value, to: SyncTextLimit.receiptText)
                }
        } else {
            Text(document.brand)
                .font(.system(size: 42, weight: .black, design: .rounded))
                .frame(maxWidth: .infinity)
            Text(document.subtitle)
                .font(.system(size: 16, weight: .light, design: .rounded))
                .tracking(4)
                .frame(maxWidth: .infinity)
        }

        HStack {
            Text(document.dateText)
                .font(.system(size: 28, weight: .bold, design: .rounded))
            Spacer()
            Text(isEditable ? "TODAY" : "ARCHIVE")
                .font(.caption.weight(.bold))
                .tracking(2)
                .foregroundStyle(MacReceiptColors.mutedInk)
        }
        .padding(.top, 26)

        if isEditable {
            TextField("写一句给自己的话", text: $document.slogan)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(MacReceiptColors.ink)
                .onChange(of: document.slogan) { _, value in
                    document.slogan = SyncTextLimit.clamp(value, to: SyncTextLimit.receiptText)
                }
        } else {
            Text(document.slogan)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(MacReceiptColors.ink)
        }
    }

    private var syncFingerprint: String {
        var parts = [document.brand, document.subtitle, document.slogan]
        for section in document.sections.sorted(by: { $0.order < $1.order }) {
            parts.append(contentsOf: [section.kindRaw, section.title, section.subtitle, String(section.order)])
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

private struct MacSectionEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var sync: SyncCoordinator
    @Bindable var section: TodoSection
    let isEditable: Bool
    @FocusState private var focusedField: MacTaskFocus?
    @State private var deleteTarget: TodoItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.top, 24)
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                if isEditable {
                    TextField("分组", text: $section.title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .onChange(of: section.title) { _, value in
                            section.title = SyncTextLimit.clamp(value, to: SyncTextLimit.sectionTitle)
                        }
                    TextField("副标题", text: $section.subtitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.trailing)
                        .onChange(of: section.subtitle) { _, value in
                            section.subtitle = SyncTextLimit.clamp(value, to: SyncTextLimit.sectionSubtitle)
                        }
                } else {
                    Text(section.title)
                        .font(.system(size: 28, weight: .black, design: .rounded))
                    Spacer()
                    Text(section.subtitle)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }
            }

            ForEach(Array(orderedItems.enumerated()), id: \.element.id) { index, item in
                MacTodoRow(
                    item: item,
                    isEditable: isEditable,
                    canMoveUp: index > 0,
                    canMoveDown: index < orderedItems.count - 1,
                    focusedField: $focusedField,
                    onCreateAfter: { createTask(after: item) },
                    onMoveUp: { move(item, offset: -1) },
                    onMoveDown: { move(item, offset: 1) },
                    onDelete: { deleteTarget = item }
                )
                .draggable(item.id.uuidString.lowercased())
                .dropDestination(for: String.self) { identifiers, _ in
                    guard isEditable,
                          let source = identifiers.first.flatMap(UUID.init(uuidString:)) else { return false }
                    return moveTask(sourceID: source, before: item.id)
                }
            }

            if isEditable {
                Button {
                    createTask(after: orderedItems.last)
                } label: {
                    Label("添加任务", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
            }
        }
        .alert("删除这项任务？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        ), presenting: deleteTarget) { item in
            Button("删除", role: .destructive) { delete(item) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text(item.text.isEmpty ? "这项任务将被删除。" : "“\(item.text)”将被删除。")
        }
    }

    private var orderedItems: [TodoItem] {
        section.items.sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
    }

    private func createTask(after item: TodoItem?) {
        var items = orderedItems
        let insertionIndex = item.flatMap { current in items.firstIndex(where: { $0.id == current.id }) }.map { $0 + 1 } ?? items.count
        let newItem = TodoItem(order: insertionIndex)
        items.insert(newItem, at: insertionIndex)
        persistOrder(items)
        Task { @MainActor in focusedField = .text(newItem.id) }
    }

    private func move(_ item: TodoItem, offset: Int) {
        var items = orderedItems
        guard let source = items.firstIndex(where: { $0.id == item.id }) else { return }
        let target = min(max(source + offset, 0), items.count - 1)
        guard source != target else { return }
        items.swapAt(source, target)
        persistOrder(items)
        focusedField = .row(item.id)
    }

    private func moveTask(sourceID: UUID, before targetID: UUID) -> Bool {
        var items = orderedItems
        guard let source = items.firstIndex(where: { $0.id == sourceID }),
              let target = items.firstIndex(where: { $0.id == targetID }),
              source != target else { return false }
        let moved = items.remove(at: source)
        items.insert(moved, at: min(target, items.count))
        persistOrder(items)
        return true
    }

    private func delete(_ item: TodoItem) {
        let remainingItems = orderedItems.filter { $0.id != item.id }
        section.items = remainingItems
        modelContext.delete(item)
        deleteTarget = nil
        persistOrder(remainingItems)
    }

    private func persistOrder(_ items: [TodoItem]) {
        items.enumerated().forEach { $0.element.order = $0.offset }
        section.items = items
        try? modelContext.save()
        sync.localChangeOccurred()
    }
}

private struct MacTodoRow: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var sync: SyncCoordinator
    @Bindable var item: TodoItem
    let isEditable: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    @FocusState.Binding var focusedField: MacTaskFocus?
    let onCreateAfter: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button {
                guard isEditable else { return }
                toggleCompletion()
            } label: {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21))
            }
            .buttonStyle(.plain)
            .disabled(!isEditable)

            if isEditable {
                TextField("任务", text: $item.text)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .strikethrough(item.isCompleted)
                    .focused($focusedField, equals: .text(item.id))
                    .onSubmit(onCreateAfter)
                    .onChange(of: item.text) { _, value in
                        item.text = SyncTextLimit.clamp(value, to: SyncTextLimit.todoText)
                    }
                TextField("时长/次数", text: $item.detail)
                    .textFieldStyle(.plain)
                    .foregroundStyle(MacReceiptColors.mutedInk)
                    .frame(width: 130)
                    .focused($focusedField, equals: .detail(item.id))
                    .onSubmit { focusedField = .progress(item.id) }
                    .onChange(of: item.detail) { _, value in
                        item.detail = SyncTextLimit.clamp(value, to: SyncTextLimit.todoDetail)
                    }
                MacProgressSlider(value: progressBinding)
                    .frame(width: 120)
                HStack(spacing: 4) {
                    TextField("", value: percentBinding, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 46)
                        .focused($focusedField, equals: .progress(item.id))
                        .onKeyPress(.upArrow) {
                            adjustProgress(by: 5)
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            adjustProgress(by: -5)
                            return .handled
                        }
                    Text("%")
                        .foregroundStyle(MacReceiptColors.mutedInk)
                }
                .font(.body.monospacedDigit())
                .frame(width: 62, alignment: .leading)

                Button(action: onMoveUp) { Image(systemName: "chevron.up") }
                    .buttonStyle(.plain)
                    .disabled(!canMoveUp)
                    .help("上移（⌘↑）")
                Button(action: onMoveDown) { Image(systemName: "chevron.down") }
                    .buttonStyle(.plain)
                    .disabled(!canMoveDown)
                    .help("下移（⌘↓）")
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.plain)
            } else {
                Text(item.text)
                    .strikethrough(item.isCompleted)
                Spacer()
                Text(item.detail)
                    .foregroundStyle(MacReceiptColors.mutedInk)
                Text(item.progressDisplay)
                    .font(.system(.caption, design: .monospaced))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(MacReceiptColors.line))
        .focusable(isEditable)
        .focusEffectDisabled()
        .focused($focusedField, equals: .row(item.id))
        .onKeyPress(.space) {
            guard focusedField == .row(item.id) else { return .ignored }
            toggleCompletion()
            return .handled
        }
        .onKeyPress(.delete) {
            guard focusedField == .row(item.id) else { return .ignored }
            onDelete()
            return .handled
        }
        .onKeyPress(phases: .down) { event in
            guard focusedField == .row(item.id), event.modifiers.contains(.command) else { return .ignored }
            switch event.key {
            case .upArrow:
                onMoveUp()
                return .handled
            case .downArrow:
                onMoveDown()
                return .handled
            default:
                return .ignored
            }
        }
    }

    private var progressBinding: Binding<Double> {
        Binding(
            get: { item.clampedProgress },
            set: { value in
                item.progress = min(max(value, 0), 1)
                saveAndSync()
            }
        )
    }

    private var percentBinding: Binding<Int> {
        Binding(
            get: { Int((item.clampedProgress * 100).rounded()) },
            set: { value in
                item.progress = Double(min(max(value, 0), 100)) / 100
                saveAndSync()
            }
        )
    }

    private func adjustProgress(by amount: Int) {
        percentBinding.wrappedValue += amount
    }

    private func toggleCompletion() {
        item.toggleCompletionFromCheckbox()
        saveAndSync()
    }

    private func saveAndSync() {
        try? modelContext.save()
        sync.localChangeOccurred()
    }
}

private struct MacProgressSlider: View {
    @Binding var value: Double

    private let thumbSize: CGFloat = 14

    var body: some View {
        GeometryReader { proxy in
            let clampedValue = min(max(value, 0), 1)
            let travel = max(proxy.size.width - thumbSize, 0)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.black.opacity(0.14))
                    .frame(height: 4)

                Capsule()
                    .fill(MacReceiptColors.ink)
                    .frame(width: thumbSize / 2 + travel * clampedValue, height: 4)

                Circle()
                    .fill(.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(Circle().stroke(Color.black.opacity(0.16), lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    .offset(x: travel * clampedValue)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard travel > 0 else { return }
                        value = min(max((gesture.location.x - thumbSize / 2) / travel, 0), 1)
                    }
            )
        }
        .frame(height: 22)
        .help("拖动调整进度")
        .accessibilityElement()
        .accessibilityLabel("任务进度")
        .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                value = min(value + 0.05, 1)
            case .decrement:
                value = max(value - 0.05, 0)
            @unknown default:
                break
            }
        }
    }
}
