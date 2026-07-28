import CoreGraphics
import Foundation
import UIKit

/// 将屏幕收据布局转换为 P1 所需的 384 点宽、1 bit 黑白位图。
/// P1 不接收图片文件；所有字体、分隔线和勾选框都必须先在手机上栅格化。
enum RasterRenderer {
    static let width = P1Protocol.widthDots
    // 关键尺寸由屏幕与输出共用，避免手机上可见的任务文字和打印结果再次漂移。
    static let margin = ReceiptLayout.paperMargin
    static let progressColumnWidth = ReceiptLayout.progressColumnWidth
    static let taskInformationColumnWidth = ReceiptLayout.taskInformationColumnWidth
    private static let taskControlHeight: CGFloat = 32

    static func checkboxColumnRect(atY y: CGFloat) -> CGRect {
        CGRect(
            x: margin,
            y: y + (ReceiptLayout.taskInformationHeight - taskControlHeight) / 2,
            width: ReceiptLayout.taskCheckboxColumnWidth,
            height: taskControlHeight
        )
    }

    static func progressColumnRect(atY y: CGFloat) -> CGRect {
        CGRect(
            x: CGFloat(width) - margin - progressColumnWidth,
            y: y + (ReceiptLayout.taskInformationHeight - taskControlHeight) / 2,
            width: progressColumnWidth,
            height: taskControlHeight
        )
    }

    static func taskInformationRect(atY y: CGFloat) -> CGRect {
        CGRect(
            x: margin + ReceiptLayout.taskCheckboxColumnWidth,
            y: y,
            width: taskInformationColumnWidth,
            height: ReceiptLayout.taskInformationHeight
        )
    }

    static func taskTextRect(atY y: CGFloat) -> CGRect {
        let information = taskInformationRect(atY: y)
        return CGRect(
            x: information.minX,
            y: information.minY,
            width: information.width,
            height: ReceiptLayout.taskNameLineHeight
        )
    }

    static func taskDetailRect(atY y: CGFloat) -> CGRect {
        let information = taskInformationRect(atY: y)
        return CGRect(
            x: information.minX,
            y: information.minY + ReceiptLayout.taskNameLineHeight,
            width: information.width,
            height: ReceiptLayout.taskDetailLineHeight
        )
    }

    /// 生成收据图。scale=1 是喵喵机的 384 点打印源，scale=3 用于相册高分辨率保存。
    @MainActor
    static func renderImage(document: ReceiptDocument, scale: CGFloat = 1) -> UIImage {
        // 先按屏幕预览的顺序绘制完整收据，再统一转换为热敏点阵，
        // 这样打印内容与用户编辑时看到的布局保持一致。
        let sections = document.sections.sorted { $0.order < $1.order }
        let height = max(180, 150 + sections.reduce(0) { $0 + 72 + ($1.items.count * 44) })
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale),
            format: format
        )
        let image = renderer.image { context in
            // 在放大的画布上重新绘制文字和线条，而不是把低分辨率打印点阵插值放大。
            context.cgContext.scaleBy(x: scale, y: scale)
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            var y: CGFloat = 16
            draw(document.brand, at: CGPoint(x: margin, y: y), size: 34, weight: .black, centered: true)
            y += 38
            draw(document.subtitle, at: CGPoint(x: margin, y: y), size: 16, weight: .light, centered: true, tracking: 3)
            y += 36
            draw(document.dateText, at: CGPoint(x: margin, y: y), size: 28, weight: .bold)
            y += 39
            // 屏幕端口号输入框有 10pt 的水平内边距；打印和相册也使用同一内边距，
            // 避免口号文字贴在黑条边缘而与 App 预览错位。
            let sloganRect = CGRect(x: margin, y: y, width: CGFloat(width) - 2 * margin, height: 26)
            UIColor.black.setFill()
            UIBezierPath(rect: sloganRect).fill()
            draw(
                document.slogan,
                in: sloganRect.insetBy(dx: 10, dy: 0),
                size: 14,
                weight: .semibold,
                alignment: .left,
                inverted: true,
                singleLine: true,
                verticallyCentered: true
            )
            y += 39

            for section in sections {
                let lineY = y
                UIColor.black.withAlphaComponent(0.16).setStroke()
                let path = UIBezierPath()
                path.move(to: CGPoint(x: margin, y: lineY))
                path.addLine(to: CGPoint(x: CGFloat(width) - margin, y: lineY))
                path.lineWidth = 1
                path.stroke()
                y += 16
                draw(section.title, at: CGPoint(x: margin, y: y), size: 25, weight: .black)
                draw(section.subtitle, in: CGRect(x: CGFloat(width) - margin - 125, y: y + 4, width: 125, height: 24), size: 13, weight: .bold, alignment: .right)
                y += 34

                for item in section.items.sorted(by: { $0.order < $1.order }) {
                    // 两行任务信息占 36pt；勾选框与进度以这两行的整体中心对齐，
                    // 但仍保留 44pt 行距，避免改变收据总高度和分组节奏。
                    draw("○", in: checkboxColumnRect(atY: y), size: 25, weight: .regular, singleLine: true, verticallyCentered: true)
                    draw(item.text, in: taskTextRect(atY: y), size: 16, weight: .regular, singleLine: true, verticallyCentered: true)
                    if !item.detail.isEmpty {
                        // 时长与任务名共用起点和列宽，打印结果复现手机上的上下信息组。
                        draw(item.detail, in: taskDetailRect(atY: y), size: 13, weight: .regular, alignment: .left, singleLine: true, verticallyCentered: true)
                    }
                    // 固定列整体右对齐，百分比右端与 MUST DO / TRY TODO / Habits 对齐。
                    draw(item.progressDisplay, in: progressColumnRect(atY: y), size: 10, weight: .medium, alignment: .right, monospaced: true, singleLine: true, verticallyCentered: true)
                    y += 44
                }
            }

            UIColor.black.withAlphaComponent(0.22).setStroke()
            let footer = UIBezierPath()
            footer.move(to: CGPoint(x: margin, y: CGFloat(height) - 45))
            footer.addLine(to: CGPoint(x: CGFloat(width) - margin, y: CGFloat(height) - 45))
            footer.lineWidth = 1
            footer.stroke()
            draw(
                "Printed with Stub.",
                in: CGRect(x: margin, y: CGFloat(height) - 38, width: CGFloat(width) - margin * 2, height: 24),
                size: 14,
                weight: .bold,
                alignment: .center
            )
        }

        return image
    }

    /// 将同一张收据图转换为 P1 所需的点阵数据。
    @MainActor
    static func render(document: ReceiptDocument) -> Data {
        let image = renderImage(document: document, scale: 1)
        return pack(image: image, width: Int(image.size.width), height: Int(image.size.height))
    }

    private static func draw(
        _ text: String,
        at point: CGPoint,
        size: CGFloat,
        weight: UIFont.Weight,
        centered: Bool = false,
        tracking: CGFloat = 0,
        inverted: Bool = false
    ) {
        let attributes = attributes(size: size, weight: weight, tracking: tracking, color: inverted ? .white : .black)
        let string = NSString(string: text)
        let textSize = string.size(withAttributes: attributes)
        let x = centered ? (CGFloat(width) - textSize.width) / 2 : point.x
        if inverted {
            UIColor.black.setFill()
            UIBezierPath(rect: CGRect(x: 0, y: point.y, width: CGFloat(width), height: 24)).fill()
        }
        string.draw(at: CGPoint(x: x, y: point.y), withAttributes: attributes)
    }

    private static func draw(
        _ text: String,
        in rect: CGRect,
        size: CGFloat,
        weight: UIFont.Weight,
        alignment: NSTextAlignment = .left,
        inverted: Bool = false,
        monospaced: Bool = false,
        singleLine: Bool = false,
        verticallyCentered: Bool = false
    ) {
        if inverted {
            UIColor.black.setFill()
            UIBezierPath(rect: rect).fill()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        if singleLine {
            paragraph.lineBreakMode = .byTruncatingTail
        }
        let attributes = attributes(size: size, weight: weight, tracking: 0, color: inverted ? .white : .black, paragraph: paragraph, monospaced: monospaced)
        let drawingRect: CGRect
        if verticallyCentered, let font = attributes[.font] as? UIFont {
            // NSString.draw(in:) 默认从矩形顶边开始排版；按实际字体行高缩小绘制区，
            // 才能复现 SwiftUI 文本在 TextField/HStack 中的垂直居中行为。
            drawingRect = CGRect(
                x: rect.minX,
                y: rect.minY + (rect.height - font.lineHeight) / 2,
                width: rect.width,
                height: font.lineHeight
            )
        } else {
            drawingRect = rect
        }
        NSString(string: text).draw(in: drawingRect, withAttributes: attributes)
    }

    private static func attributes(size: CGFloat, weight: UIFont.Weight, tracking: CGFloat, color: UIColor, paragraph: NSParagraphStyle? = nil, monospaced: Bool = false) -> [NSAttributedString.Key: Any] {
        var values: [NSAttributedString.Key: Any] = [
            .font: monospaced ? UIFont.monospacedSystemFont(ofSize: size, weight: weight) : UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ]
        if tracking != 0 { values[.kern] = tracking }
        if let paragraph { values[.paragraphStyle] = paragraph }
        return values
    }

    private static func pack(image: UIImage, width: Int, height: Int) -> Data {
        guard let cgImage = image.cgImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
              ),
              let destination = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return Data() }

        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var raster = Data(capacity: width / 8 * height)
        for row in 0..<height {
            // Core Graphics 的 bitmap 行从底部开始，而 P1 期望第一行是纸条顶部，
            // 所以这里反转垂直行序。
            let sourceRow = destination + (height - 1 - row) * width
            for byteOffset in stride(from: 0, to: width, by: 8) {
                var value: UInt8 = 0
                // P1 打印头从相反的水平边读取扫描线，必须反转整行像素，
                // 不能只反转每个字节内的 bit，否则打印结果会镜像。
                // 阈值化后只发送 0/1 黑白点，避免灰阶数据被 P1 当作异常值。
                for bit in 0..<8 where sourceRow[width - 1 - (byteOffset + bit)] < 180 {
                    value |= 1 << (7 - bit)
                }
                raster.append(value)
            }
        }
        return raster
    }
}
