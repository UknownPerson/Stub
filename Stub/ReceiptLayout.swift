import CoreGraphics

/// 屏幕收据与打印栅格共同遵守的关键几何尺寸。
enum ReceiptLayout {
    static let paperMargin: CGFloat = 18
    static let taskCheckboxColumnWidth: CGFloat = 32
    static let taskInformationColumnWidth: CGFloat = 122
    static let taskDeleteColumnWidth: CGFloat = 20
    static let taskNameLineHeight: CGFloat = 20
    static let taskDetailLineHeight: CGFloat = 16
    static let taskInformationHeight = taskNameLineHeight + taskDetailLineHeight
    static let progressColumnWidth: CGFloat = 122
    static let minimumEditableTaskRowWidth = taskCheckboxColumnWidth
        + taskInformationColumnWidth
        + taskDeleteColumnWidth
        + progressColumnWidth
    static let minimumReceiptPageWidth = paperMargin * 2 + minimumEditableTaskRowWidth
    static let minimumPageMargin: CGFloat = 14
    static let preferredHistoryPageMargin: CGFloat = 24

    static func historyPageMargin(for viewportWidth: CGFloat) -> CGFloat {
        // 窄屏优先减少纸张外侧留白，不能压缩任务信息或完整进度列。
        let maximumMargin = ((viewportWidth - minimumReceiptPageWidth) / 2).rounded(.down)
        return min(preferredHistoryPageMargin, max(minimumPageMargin, maximumMargin))
    }
}
