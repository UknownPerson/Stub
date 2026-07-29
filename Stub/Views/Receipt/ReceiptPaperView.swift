import SwiftUI

struct ReceiptPaperView: View {
    @Bindable var document: ReceiptDocument
    let isEditable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isEditable {
                TextField("品牌名", text: $document.brand)
                    .font(.system(size: 34, weight: .black, design: .rounded))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .onChange(of: document.brand) { _, value in
                        document.brand = SyncTextLimit.clamp(value, to: SyncTextLimit.receiptBrand)
                    }
            } else {
                Text(document.brand)
                    .font(.system(size: 34, weight: .black, design: .rounded))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            if isEditable {
                TextField("副标题", text: $document.subtitle)
                    .font(.system(size: 15, weight: .light, design: .rounded))
                    .tracking(3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                    .onChange(of: document.subtitle) { _, value in
                        document.subtitle = SyncTextLimit.clamp(value, to: SyncTextLimit.receiptText)
                    }
            } else {
                Text(document.subtitle)
                    .font(.system(size: 15, weight: .light, design: .rounded))
                    .tracking(3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }

            HStack(spacing: 12) {
                Text(document.dateText)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Spacer(minLength: 0)
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 29))
            }
            .padding(.top, 24)

            if isEditable {
                TextField("写一句给自己的话", text: $document.slogan)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .tint(.white)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(PaperangColors.ink)
                    .padding(.top, 8)
                    .onChange(of: document.slogan) { _, value in
                        document.slogan = SyncTextLimit.clamp(value, to: SyncTextLimit.receiptText)
                    }
            } else {
                Text(document.slogan)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(PaperangColors.ink)
                    .padding(.top, 8)
            }

            ForEach(document.sections.sorted { $0.order < $1.order }) { section in
                SectionEditorView(section: section, isEditable: isEditable)
            }
        }
        .padding(ReceiptLayout.paperMargin)
        // 收据卡片撑满可用宽度，分组标题和任务进度列共享同一条右边界。
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PaperangColors.paper)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }
}

struct SectionEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Bindable var section: TodoSection
    let isEditable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.top, 18)
            HStack(alignment: .firstTextBaseline) {
                if isEditable {
                    TextField("分组", text: $section.title)
                        .font(.system(size: 25, weight: .black, design: .rounded))
                        .onChange(of: section.title) { _, value in
                            section.title = SyncTextLimit.clamp(value, to: SyncTextLimit.sectionTitle)
                        }
                } else {
                    Text(section.title)
                        .font(.system(size: 25, weight: .black, design: .rounded))
                }
                Spacer(minLength: 4)
                if isEditable {
                    TextField("副标题", text: $section.subtitle)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.trailing)
                        .onChange(of: section.subtitle) { _, value in
                            section.subtitle = SyncTextLimit.clamp(value, to: SyncTextLimit.sectionSubtitle)
                        }
                } else {
                    Text(section.subtitle)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.trailing)
                }
            }

            ForEach(orderedItems) { item in
                if isEditable {
                    taskRow(item)
                        .draggable(item.id.uuidString.lowercased())
                        .dropDestination(for: String.self) { identifiers, _ in
                            guard let sourceID = identifiers.first.flatMap(UUID.init(uuidString:)) else {
                                return false
                            }
                            return moveTask(sourceID: sourceID, to: item.id)
                        }
                } else {
                    taskRow(item)
                }
            }

            if isEditable {
                Button {
                    section.items.append(TodoItem(order: section.items.count))
                } label: {
                    Text("＋ 添加任务")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(PaperangColors.mutedInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(PaperangColors.line, style: StrokeStyle(lineWidth: 1, dash: [3])))
                }
            }
        }
        // 分组容器也必须占满收据宽度，否则任务行无法把进度列推到右侧。
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var orderedItems: [TodoItem] {
        section.items.sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
    }

    private func taskRow(_ item: TodoItem) -> some View {
        TodoRow(item: item, isEditable: isEditable) {
            guard isEditable else { return }
            let remainingItems = orderedItems.filter { $0.id != item.id }
            section.items = remainingItems
            modelContext.delete(item)
            persistOrder(remainingItems)
        }
    }

    private func moveTask(sourceID: UUID, to targetID: UUID) -> Bool {
        var items = orderedItems
        guard let sourceIndex = items.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = items.firstIndex(where: { $0.id == targetID }),
              sourceIndex != targetIndex else { return false }

        let moved = items.remove(at: sourceIndex)
        items.insert(moved, at: min(targetIndex, items.count))
        persistOrder(items)
        return true
    }

    private func persistOrder(_ items: [TodoItem]) {
        items.enumerated().forEach { $0.element.order = $0.offset }
        section.items = items
        try? modelContext.save()
    }
}
