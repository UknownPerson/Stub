import XCTest
import SwiftData
@testable import Stub

final class SyncTests: XCTestCase {
    func testServerAddressIsFixedToApprovedHost() {
        XCTAssertEqual(SyncAPIClient.productionBaseURL.absoluteString, "https://stub.freopen.uno")
    }

    func testShanghaiDayDoesNotFollowDeviceTimezone() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-07-28T16:30:00Z"))
        XCTAssertEqual(ReceiptDay.displayString(from: instant), "260729")
        XCTAssertEqual(ReceiptDay.isoString(from: instant), "2026-07-29")
        XCTAssertEqual(ReceiptDay.isoString(fromDisplay: "260729"), "2026-07-29")
        XCTAssertEqual(ReceiptDay.displayString(fromISO: "2026-07-29"), "260729")
    }

    func testHistoryDatePreservesTheStoredCalendarDay() {
        let locale = Locale(identifier: "en_GB")
        XCTAssertEqual(ReceiptDay.localizedHistoryDate(fromDisplay: "260101", locale: locale), "1 Jan 2026")
        XCTAssertEqual(ReceiptDay.localizedHistoryDate(fromDisplay: "240229", locale: locale), "29 Feb 2024")
        XCTAssertNil(ReceiptDay.localizedHistoryDate(fromDisplay: "260229", locale: locale))
    }

    func testSyncValuePreservesJSONScalarTypes() throws {
        let values: [SyncValue] = [
            .string("阅读"),
            .bool(true),
            .integer(2),
            .double(0.65),
            .null,
        ]
        let data = try JSONEncoder().encode(values)
        XCTAssertEqual(try JSONDecoder().decode([SyncValue].self, from: data), values)
    }

    func testEquivalentJSONNumbersDoNotCreateSyncDifferences() {
        XCTAssertEqual(SyncValue.integer(0), SyncValue.double(0.0))
        XCTAssertEqual(SyncValue.double(1.0), SyncValue.integer(1))
        XCTAssertNotEqual(SyncValue.integer(1), SyncValue.double(1.5))
    }

    func testTextLimitsUseUnicodeScalarCountsExpectedByServer() {
        let family = "👨‍👩‍👧‍👦"
        let limited = SyncTextLimit.clamp(
            String(repeating: family, count: 40),
            to: SyncTextLimit.receiptBrand
        )
        XCTAssertEqual(limited.unicodeScalars.count, SyncTextLimit.receiptBrand)
    }

    func testPendingOperationKeepsStableIdentityAndClientOrder() throws {
        let todoID = UUID()
        let key = SyncFieldKey(
            entityType: .todo,
            entityID: todoID.uuidString.lowercased(),
            day: "2026-07-29",
            fieldName: "progress"
        )
        let operation = try PendingSyncOperation(
            key: key,
            value: .double(0.4),
            clientTimestamp: Date(timeIntervalSince1970: 123),
            clientSequence: 7
        )

        XCTAssertEqual(operation.entityType, .todo)
        XCTAssertEqual(operation.entityID, todoID.uuidString.lowercased())
        XCTAssertEqual(operation.day, "2026-07-29")
        XCTAssertEqual(operation.fieldName, "progress")
        XCTAssertEqual(operation.value, .double(0.4))
        XCTAssertEqual(operation.clientSequence, 7)
    }

    func testServerTodoIdentifierCanBeRetainedLocally() {
        let id = UUID()
        XCTAssertEqual(TodoItem(id: id).id, id)
    }

    func testProjectionIncludesEveryEditableReceiptField() {
        let todo = TodoItem(text: "写周报", detail: "30分钟", progress: 0.4, order: 2)
        todo.isCompleted = true
        let section = TodoSection(kind: .tryTodo, order: 1, items: [todo])
        section.title = "T2"
        section.subtitle = "TRY TODO"
        let document = ReceiptDocument(
            brand: "STUB",
            subtitle: "TODAY",
            dateText: "260729",
            slogan: "Begin here.",
            sections: [section]
        )

        let fields = SyncProjection.fields(for: [document])
        XCTAssertEqual(fields.count, 12)
        XCTAssertEqual(fields[SyncFieldKey(
            entityType: .receipt,
            entityID: "2026-07-29",
            day: "2026-07-29",
            fieldName: "brand"
        )], .string("STUB"))
        XCTAssertEqual(fields[SyncFieldKey(
            entityType: .todo,
            entityID: todo.id.uuidString.lowercased(),
            day: "2026-07-29",
            fieldName: "progress"
        )], .double(0.4))
        XCTAssertEqual(fields[SyncFieldKey(
            entityType: .todo,
            entityID: todo.id.uuidString.lowercased(),
            day: "2026-07-29",
            fieldName: "section_kind"
        )], .string("tryTodo"))
    }

    func testLoginUsesServerContractAndDecodesDeviceSession() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/login")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try self.requestBody(request)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["username"] as? String, "owner")
            XCTAssertEqual(json["password"] as? String, "password123")
            XCTAssertEqual(json["device_name"] as? String, "My iPhone")
            XCTAssertEqual(json["platform"] as? String, "ios")
            let response = try XCTUnwrap(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ))
            let data = Data(#"{"token":"secret","device_id":"device-1","user_id":"user-1"}"#.utf8)
            return (response, data)
        }
        defer { StubURLProtocol.handler = nil }

        let client = SyncAPIClient(
            baseURL: URL(string: "https://example.test")!,
            session: URLSession(configuration: configuration)
        )
        let response = try await client.login(
            username: "owner",
            password: "password123",
            deviceName: "My iPhone"
        )
        XCTAssertEqual(response.token, "secret")
        XCTAssertEqual(response.deviceId, "device-1")
        XCTAssertEqual(response.userId, "user-1")
    }

    func testSyncUsesSnakeCaseContractAndDecodesChanges() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let operationID = UUID().uuidString.lowercased()
        let todoID = UUID().uuidString.lowercased()
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/sync")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: try self.requestBody(request)) as? [String: Any]
            )
            let operations = try XCTUnwrap(json["operations"] as? [[String: Any]])
            XCTAssertEqual(operations.first?["operation_id"] as? String, operationID)
            XCTAssertEqual(operations.first?["entity_id"] as? String, todoID)
            XCTAssertEqual(operations.first?["field_name"] as? String, "progress")
            let response = try XCTUnwrap(HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ))
            let data = Data("""
            {
              "operation_results": [{"operation_id":"\(operationID)","sequence":1,"applied":true,"reason":null}],
              "changes": [{
                "sequence":1,"operation_id":"\(operationID)","device_id":"device",
                "entity_type":"todo","entity_id":"\(todoID)","day":"2026-07-29",
                "field_name":"progress","value":0.4,
                "client_timestamp":"2026-07-29T05:00:00.000Z","client_sequence":1
              }],
              "cursor":1,"reset_required":false,"server_day":"2026-07-29"
            }
            """.utf8)
            return (response, data)
        }
        defer { StubURLProtocol.handler = nil }

        let client = SyncAPIClient(
            baseURL: URL(string: "https://example.test")!,
            session: URLSession(configuration: configuration)
        )
        let response = try await client.sync(
            SyncRequestPayload(cursor: 0, operations: [SyncOperationPayload(
                operationId: operationID,
                entityType: .todo,
                entityId: todoID,
                day: "2026-07-29",
                fieldName: "progress",
                value: .double(0.4),
                clientTimestamp: Date(timeIntervalSince1970: 0),
                clientSequence: 1
            )]),
            token: "token"
        )
        XCTAssertEqual(response.cursor, 1)
        XCTAssertEqual(response.operationResults.first?.operationId, operationID)
        XCTAssertEqual(response.changes.first?.entityId, todoID)
        XCTAssertEqual(response.changes.first?.value, .double(0.4))
    }

    @MainActor
    func testFirstLoginStartsSharedDatasetButKeepsPrintHistory() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let oldDocument = ReceiptDocument(brand: "旧本地收据")
        context.insert(oldDocument)
        context.insert(PrintHistoryEntry(document: oldDocument))
        try context.save()

        let api = FakeSyncAPI()
        let tokens = MemoryTokenStore()
        let coordinator = SyncCoordinator(
            modelContainer: container,
            api: api,
            tokenStore: tokens,
            startNetworkMonitoring: false
        )
        let loginSucceeded = await coordinator.login(username: "owner", password: "password123")
        XCTAssertTrue(loginSucceeded)

        let documents = try context.fetch(FetchDescriptor<ReceiptDocument>())
        let histories = try context.fetch(FetchDescriptor<PrintHistoryEntry>())
        XCTAssertEqual(documents.count, 1)
        XCTAssertNotEqual(documents.first?.brand, "旧本地收据")
        XCTAssertEqual(histories.count, 1)
        XCTAssertEqual(api.syncRequests.first?.operations.count, 12)
        XCTAssertEqual(tokens.read(), "token")
        XCTAssertEqual(coordinator.status, .synced)
    }

    @MainActor
    func testFailedUploadLeavesDurablePendingOperations() async throws {
        let container = try makeContainer()
        let api = FakeSyncAPI()
        api.syncError = URLError(.notConnectedToInternet)
        let coordinator = SyncCoordinator(
            modelContainer: container,
            api: api,
            tokenStore: MemoryTokenStore(),
            startNetworkMonitoring: false
        )

        let loginSucceeded = await coordinator.login(username: "owner", password: "password123")
        XCTAssertTrue(loginSucceeded)
        let pending = try container.mainContext.fetch(FetchDescriptor<PendingSyncOperation>())
        XCTAssertEqual(pending.count, 12)
        XCTAssertEqual(coordinator.pendingCount, 12)
        XCTAssertEqual(coordinator.status, .offline)
    }

    @MainActor
    func testDeletedTodoIsQueuedOnlyOnce() async throws {
        let container = try makeContainer()
        let todoID = UUID()
        let api = FakeSyncAPI()
        api.snapshotResponse = SnapshotResponsePayload(
            cursor: 0,
            serverDay: "2026-07-29",
            receipts: [SnapshotReceiptPayload(
                day: "2026-07-29",
                brand: "STUB",
                subtitle: "TODAY",
                slogan: "Begin here.",
                sections: [SnapshotSectionPayload(
                    kind: "mustDo",
                    title: "T1",
                    subtitle: "MUST DO",
                    position: 0,
                    items: [SnapshotTodoPayload(
                        id: todoID.uuidString.lowercased(),
                        text: "删除我",
                        detail: "",
                        isCompleted: false,
                        progress: 0,
                        position: 0
                    )]
                )]
            )]
        )
        let coordinator = SyncCoordinator(
            modelContainer: container,
            api: api,
            tokenStore: MemoryTokenStore(),
            startNetworkMonitoring: false
        )
        let loginSucceeded = await coordinator.login(username: "owner", password: "password123")
        XCTAssertTrue(loginSucceeded)

        let item = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<TodoItem>()).first)
        item.section?.items.removeAll { $0.id == item.id }
        container.mainContext.delete(item)
        try container.mainContext.save()
        coordinator.localChangeOccurred()
        try await Task.sleep(for: .seconds(1))
        coordinator.localChangeOccurred()
        try await Task.sleep(for: .seconds(1))

        let deleteOperations = api.syncRequests
            .flatMap(\.operations)
            .filter { $0.entityId == todoID.uuidString.lowercased() && $0.fieldName == "deleted" }
        XCTAssertEqual(deleteOperations.count, 1)
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ReceiptDocument.self,
            TodoSection.self,
            TodoItem.self,
            PrintHistoryEntry.self,
            SyncAccountState.self,
            PendingSyncOperation.self,
        ])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
    }

    private func requestBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw try XCTUnwrap(stream.streamError) }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private final class FakeSyncAPI: SyncAPIProviding {
    var syncRequests: [SyncRequestPayload] = []
    var syncError: Error?
    var snapshotResponse = SnapshotResponsePayload(
        cursor: 0,
        serverDay: "2026-07-29",
        receipts: []
    )

    func login(username: String, password: String, deviceName: String) async throws -> LoginResponsePayload {
        LoginResponsePayload(token: "token", deviceId: "device", userId: "user")
    }

    func logout(token: String) async throws {}
    func devices(token: String) async throws -> [DevicePayload] { [] }
    func revoke(deviceID: String, token: String) async throws {}

    func sync(_ payload: SyncRequestPayload, token: String) async throws -> SyncResponsePayload {
        syncRequests.append(payload)
        if let syncError { throw syncError }
        let results = payload.operations.enumerated().map { index, operation in
            OperationResultPayload(
                operationId: operation.operationId,
                sequence: index + 1,
                applied: true,
                reason: nil
            )
        }
        return SyncResponsePayload(
            operationResults: results,
            changes: [],
            cursor: payload.cursor + results.count,
            resetRequired: false,
            serverDay: "2026-07-29"
        )
    }

    func snapshot(token: String) async throws -> SnapshotResponsePayload {
        snapshotResponse
    }
}

private final class MemoryTokenStore: SyncTokenStoring {
    private var token: String?
    func read() -> String? { token }
    func save(_ token: String) throws { self.token = token }
    func delete() { token = nil }
}

private final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw SyncAPIError.invalidResponse }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
