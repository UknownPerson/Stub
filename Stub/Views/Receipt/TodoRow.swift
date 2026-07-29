import SwiftUI
import SwiftData

struct TodoRow: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var syncCoordinator: SyncCoordinator
    @Bindable var item: TodoItem
    let isEditable: Bool
    let onDelete: () -> Void
    @State private var showProgressEditor = false

    var body: some View {
        // 明确列宽和零间距让任务行在历史分页的窄纸面内也不会反向撑宽收据；
        // 任务名与时长共用同一列，剩余空间只用于隔开任务信息和右侧操作。
        HStack(alignment: .center, spacing: 0) {
            checkboxControl
                .frame(width: ReceiptLayout.taskCheckboxColumnWidth, alignment: .leading)

            taskInformation

            Spacer(minLength: 0)

            if isEditable {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.red.opacity(0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除任务")
                .frame(width: ReceiptLayout.taskDeleteColumnWidth)
            }

            TaskProgressView(progress: item.clampedProgress, isEditable: isEditable) {
                showProgressEditor = true
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showProgressEditor) {
            ProgressEditorSheet(progress: item.clampedProgress) { newProgress in
                item.progress = newProgress
                try? modelContext.save()
                syncCoordinator.localChangeOccurred()
            }
        }
    }

    @ViewBuilder
    private var checkboxControl: some View {
        if isEditable {
            Button {
                item.toggleCompletionFromCheckbox()
                try? modelContext.save()
                syncCoordinator.localChangeOccurred()
            } label: {
                checkboxImage
            }
            .buttonStyle(.plain)
        } else {
            checkboxImage
        }
    }

    private var taskInformation: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isEditable {
                TextField("任务", text: $item.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .regular))
                    .strikethrough(item.isCompleted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: ReceiptLayout.taskNameLineHeight, alignment: .leading)
                    .onChange(of: item.text) { _, value in
                        item.text = SyncTextLimit.clamp(value, to: SyncTextLimit.todoText)
                    }
            } else {
                Text(item.text)
                    .font(.system(size: 16, weight: .regular))
                    .strikethrough(item.isCompleted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: ReceiptLayout.taskNameLineHeight, alignment: .leading)
            }

            if isEditable {
                TextField("时长/次数", text: $item.detail)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .regular))
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(PaperangColors.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: ReceiptLayout.taskDetailLineHeight, alignment: .leading)
                    .onChange(of: item.detail) { _, value in
                        item.detail = SyncTextLimit.clamp(value, to: SyncTextLimit.todoDetail)
                    }
            } else {
                Text(item.detail)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(PaperangColors.mutedInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: ReceiptLayout.taskDetailLineHeight, alignment: .leading)
            }
        }
        .frame(
            width: ReceiptLayout.taskInformationColumnWidth,
            height: ReceiptLayout.taskInformationHeight,
            alignment: .leading
        )
        .clipped()
    }

    private var checkboxImage: some View {
        Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 22))
            .foregroundStyle(PaperangColors.ink)
    }
}

/// 收据风格的固定宽度进度；与任务文字保持在同一行并贴右显示。
struct TaskProgressView: View {
    let progress: Double
    let isEditable: Bool
    let onTap: () -> Void

    private var display: String {
        TaskProgressFormatter.display(progress)
    }

    var body: some View {
        Group {
            if isEditable {
                Button(action: onTap) {
                    progressText
                }
                .buttonStyle(.plain)
            } else {
                progressText
            }
        }
        .accessibilityLabel("任务进度 \(display)")
        .accessibilityHint(isEditable ? "点击修改进度" : "历史收据不可修改")
    }

    private var progressText: some View {
        Text(display)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(PaperangColors.ink)
            .lineLimit(1)
            .frame(width: ReceiptLayout.progressColumnWidth, alignment: .trailing)
            .contentShape(Rectangle())
    }
}

struct ProgressEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draftProgress: Double
    let onSave: (Double) -> Void

    init(progress: Double, onSave: @escaping (Double) -> Void) {
        _draftProgress = State(initialValue: min(max(progress.isFinite ? progress : 0, 0), 1))
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 22) {
            Text("Progress")
                .font(.headline)

            Text("\(Int((draftProgress * 100).rounded()))%")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()

            Slider(value: $draftProgress, in: 0...1, step: 0.01)
                .tint(PaperangColors.ink)

            HStack(spacing: 12) {
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                Button("保存") {
                    onSave(draftProgress)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(PaperangColors.ink)
            }
        }
        .padding(24)
        .presentationDetents([.height(240)])
    }
}
