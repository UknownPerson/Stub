import XCTest
@testable import Stub

final class P1ProtocolTests: XCTestCase {
    private let capturedSessionKey: UInt32 = 0xDCD60DCF

    func testTodoProgressClampsAndFormatsAsFixedWidthBar() {
        let item = TodoItem(text: "阅读", progress: 0.6)
        XCTAssertEqual(item.clampedProgress, 0.6, accuracy: 0.0001)
        XCTAssertEqual(item.progressDisplay, "[██████░░░░]  60%")

        item.progress = 1.4
        XCTAssertEqual(item.progressDisplay, "[██████████] 100%")
        item.progress = -0.2
        XCTAssertEqual(item.progressDisplay, "[░░░░░░░░░░]   0%")
        XCTAssertEqual(item.progressDisplay.count, TodoItem(text: "阅读", progress: 0.39).progressDisplay.count)
    }

    func testPrintedTaskInformationUsesSharedColumnGeometry() {
        let rowY: CGFloat = 7
        let checkbox = RasterRenderer.checkboxColumnRect(atY: rowY)
        let progress = RasterRenderer.progressColumnRect(atY: rowY)
        let information = RasterRenderer.taskInformationRect(atY: rowY)
        let task = RasterRenderer.taskTextRect(atY: rowY)
        let detail = RasterRenderer.taskDetailRect(atY: rowY)
        let subtitleRightEdge = CGFloat(RasterRenderer.width) - RasterRenderer.margin

        XCTAssertEqual(RasterRenderer.margin, 18, accuracy: 0.001)
        XCTAssertEqual(progress.width, ReceiptLayout.progressColumnWidth, accuracy: 0.001)
        XCTAssertEqual(progress.maxX, subtitleRightEdge, accuracy: 0.001)
        XCTAssertEqual(information.width, ReceiptLayout.taskInformationColumnWidth, accuracy: 0.001)
        XCTAssertEqual(task.width, ReceiptLayout.taskInformationColumnWidth, accuracy: 0.001)
        XCTAssertEqual(detail.width, ReceiptLayout.taskInformationColumnWidth, accuracy: 0.001)
        XCTAssertEqual(task.minX, detail.minX, accuracy: 0.001)
        XCTAssertEqual(task.maxY, detail.minY, accuracy: 0.001)
        XCTAssertEqual(task.union(detail), information)
        XCTAssertEqual(checkbox.midY, information.midY, accuracy: 0.001)
        XCTAssertEqual(progress.midY, information.midY, accuracy: 0.001)
        XCTAssertLessThanOrEqual(information.maxY, rowY + 44)
    }

    func testHistoryPageMarginPreservesFixedTaskColumnsOnNarrowScreens() {
        XCTAssertEqual(ReceiptLayout.minimumEditableTaskRowWidth, 296, accuracy: 0.001)
        XCTAssertEqual(ReceiptLayout.minimumReceiptPageWidth, 332, accuracy: 0.001)
        XCTAssertEqual(ReceiptLayout.historyPageMargin(for: 375), 21, accuracy: 0.001)
        XCTAssertEqual(ReceiptLayout.historyPageMargin(for: 390), 24, accuracy: 0.001)
        XCTAssertEqual(ReceiptLayout.historyPageMargin(for: 402), 24, accuracy: 0.001)
    }

    func testCheckboxCompletesProgressWithoutResettingOnUncheck() {
        let item = TodoItem(text: "阅读", progress: 0.39)

        item.toggleCompletionFromCheckbox()
        XCTAssertTrue(item.isCompleted)
        XCTAssertEqual(item.progress, 1, accuracy: 0.0001)

        item.toggleCompletionFromCheckbox()
        XCTAssertFalse(item.isCompleted)
        XCTAssertEqual(item.progress, 1, accuracy: 0.0001)
    }

    @MainActor
    func testPhotoReceiptRendererRedrawsAtThreeTimes() {
        let document = ReceiptDocument(sections: [])
        let result = RasterRenderer.renderImage(document: document, scale: 3)

        XCTAssertEqual(result.size.width, CGFloat(RasterRenderer.width * 3), accuracy: 0.001)
        XCTAssertEqual(result.size.height, 540, accuracy: 0.001)
    }

    @MainActor
    func testLongTaskTextDoesNotChangePrintedReceiptDimensions() {
        let shortItems = [
            TodoItem(text: "三字项", detail: "1次", order: 0),
            TodoItem(text: "七个汉字任务名称", detail: "30分钟", order: 1),
        ]
        let longItems = [
            TodoItem(text: "这是一个超过任务信息列宽度的中文任务名称", detail: "每天三十分钟以上", order: 0),
            TodoItem(text: "Mixed English 与中文任务名称", detail: "2 sessions", order: 1),
        ]
        let shortDocument = ReceiptDocument(
            sections: [TodoSection(kind: .mustDo, order: 0, items: shortItems)]
        )
        let longDocument = ReceiptDocument(
            sections: [TodoSection(kind: .mustDo, order: 0, items: longItems)]
        )

        let shortImage = RasterRenderer.renderImage(document: shortDocument)
        let longImage = RasterRenderer.renderImage(document: longDocument)

        XCTAssertEqual(longImage.size, shortImage.size)
        XCTAssertEqual(longImage.size.width, CGFloat(RasterRenderer.width), accuracy: 0.001)
    }

    func testCRCRegistrationMatchesOfficialCapture() {
        let registration = capturedSessionKey ^ P1Protocol.standardCRCKey
        XCTAssertEqual(registration.littleEndianBytes, [0xEE, 0x98, 0xA0, 0xE9])
    }

    func testInitializationMatchesOfficialFirstFrames() {
        let writes = P1Protocol.initializationWrites(sessionKey: capturedSessionKey)
        XCTAssertEqual(writes[0], P1Protocol.capturedAuthPacket)
        XCTAssertEqual(writes[1].hexString, "0218010400ee98a0e9794eb55f03")
        XCTAssertEqual(writes[2].hexString, "020a0201000137d602ae03")
    }

    func testPrintRasterUses384DotRowsAndFiveMillimetreFeed() {
        let raster = Data(repeating: 0xFF, count: P1Protocol.imagePayloadBytes)
        let writes = P1Protocol.printWrites(raster: raster, sessionKey: capturedSessionKey)
        let stream = writes.dropFirst(2).reduce(into: Data()) { $0.append($1) }
        let parsed = P1Protocol.parseFrames(stream)
        XCTAssertTrue(parsed.trailing.isEmpty)
        XCTAssertEqual(parsed.frames.count, 5)
        XCTAssertEqual(parsed.frames.first(where: { $0.command == P1Protocol.Command.printData })?.payload.count, 1008)
        XCTAssertEqual(parsed.frames.last?.payload, Data([0x18, 0x01]))
    }

    func testPowerOffPresetPayloadsUseSecondsAsLittleEndianUInt16() {
        XCTAssertEqual(P1Protocol.powerOffPayload(.minutes(3)), Data([0xB4, 0x00]))
        XCTAssertEqual(P1Protocol.powerOffPayload(.minutes(60)), Data([0x10, 0x0E]))
        XCTAssertEqual(P1Protocol.powerOffPayload(.minutes(600)), Data([0xA0, 0x8C]))
        XCTAssertEqual(P1Protocol.powerOffPayload(.never), Data([0x00, 0x00]))
    }

    func testPowerOffSetFrameAndRepliesUseCommand20Response() {
        let frame = P1Protocol.frame(
            command: P1Protocol.Command.setPowerOffTime,
            sequence: 9,
            payload: P1Protocol.powerOffPayload(.minutes(3)),
            seed: capturedSessionKey
        )
        let parsed = P1Protocol.parseFrames(frame)
        XCTAssertEqual(parsed.frames.first?.command, P1Protocol.Command.setPowerOffTime)
        XCTAssertEqual(parsed.frames.first?.payload, Data([0xB4, 0x00]))
        XCTAssertEqual(P1Protocol.replyCommands[P1Protocol.Command.setPowerOffTime], 0x20)
        XCTAssertEqual(P1Protocol.replyCommands[P1Protocol.Command.getPowerOffTime], 0x20)
    }

    func testUnknownPowerOffValueIsPreserved() {
        let duration = PowerOffDuration.from(rawValue: 17)
        XCTAssertEqual(duration, .unknown(17))
        XCTAssertEqual(duration.rawValue, 17)
        XCTAssertFalse(duration.isPreset)

        XCTAssertEqual(PowerOffDuration.from(rawValue: 3600), .minutes(60))
    }
}

private extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] { withUnsafeBytes(of: littleEndian) { Array($0) } }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
