import Combine
import Foundation
import Network
import SwiftData
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum SyncStatus: Equatable {
    case signedOut
    case synced
    case syncing
    case offline
    case failed(String)
}

@MainActor
final class SyncCoordinator: ObservableObject {
    @Published private(set) var isAuthenticated = false
    @Published private(set) var isReadyForEditing = false
    @Published private(set) var status: SyncStatus = .signedOut
    @Published private(set) var username: String?
    @Published private(set) var pendingCount = 0
    @Published var accountSheetPresented = false
    @Published var lastErrorMessage: String?

    private let modelContainer: ModelContainer
    private let api: any SyncAPIProviding
    private let tokenStore: any SyncTokenStoring
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "com.freopen.Stub.sync-network")
    private var syncInProgress = false
    private var debounceTask: Task<Void, Never>?

    init(
        modelContainer: ModelContainer,
        api: any SyncAPIProviding = SyncAPIClient(),
        tokenStore: any SyncTokenStoring = SyncTokenStore(),
        startNetworkMonitoring: Bool = true
    ) {
        self.modelContainer = modelContainer
        self.api = api
        self.tokenStore = tokenStore
        if startNetworkMonitoring {
            pathMonitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor in self?.requestSync(immediate: true) }
            }
            pathMonitor.start(queue: pathMonitorQueue)
        }
    }

    deinit {
        pathMonitor.cancel()
    }

    func run() async {
        restoreSession()
        if isAuthenticated { await syncNow() }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(4))
            if isAuthenticated { await syncNow() }
        }
    }

    func sceneBecameActive() {
        requestSync(immediate: true)
    }

    func localChangeOccurred() {
        requestSync(immediate: false)
    }

    func login(username: String, password: String) async -> Bool {
        status = .syncing
        lastErrorMessage = nil
        do {
            let response = try await api.login(
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                deviceName: Self.currentDeviceName
            )
            try tokenStore.save(response.token)

            let context = modelContainer.mainContext
            clearSharedReceipts(in: context)
            clearSyncState(in: context)
            let account = SyncAccountState(
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                userID: response.userId,
                deviceID: response.deviceId
            )
            context.insert(account)
            try context.save()

            isAuthenticated = true
            self.username = account.username

            isReadyForEditing = false
            await syncNow()
            return true
        } catch {
            tokenStore.delete()
            isAuthenticated = false
            isReadyForEditing = false
            status = .signedOut
            lastErrorMessage = localizedMessage(for: error)
            return false
        }
    }

    func logout() async {
        let token = tokenStore.read()

        let context = modelContainer.mainContext
        clearSharedReceipts(in: context)
        clearSyncState(in: context)
        try? context.save()
        tokenStore.delete()

        debounceTask?.cancel()
        isAuthenticated = false
        isReadyForEditing = false
        username = nil
        pendingCount = 0
        status = .signedOut
        accountSheetPresented = false

        if let token {
            Task { try? await api.logout(token: token) }
        }
    }

    func fetchDevices() async throws -> [DevicePayload] {
        guard let token = tokenStore.read() else { throw SyncAPIError.unauthorized }
        return try await api.devices(token: token)
    }

    func revoke(deviceID: String) async throws {
        guard let token = tokenStore.read() else { throw SyncAPIError.unauthorized }
        try await api.revoke(deviceID: deviceID, token: token)
    }

    private func restoreSession() {
        let account = currentAccount()
        let hasToken = tokenStore.read() != nil
        isAuthenticated = account != nil && hasToken
        isReadyForEditing = isAuthenticated && account?.requiresSnapshot == false
        username = account?.username
        status = isAuthenticated ? .syncing : .signedOut
        refreshPendingCount()
    }

    private func requestSync(immediate: Bool) {
        guard isAuthenticated else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(650)) }
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    private func syncNow() async {
        guard !syncInProgress,
              let account = currentAccount(),
              let token = tokenStore.read() else { return }
        syncInProgress = true
        status = .syncing
        defer { syncInProgress = false }

        let context = modelContainer.mainContext
        do {
            if account.requiresSnapshot {
                let snapshot = try await api.snapshot(token: token)
                try applySnapshot(snapshot, account: account, context: context)
                ensureReceipt(forServerDay: snapshot.serverDay, in: context)
                account.requiresSnapshot = false
                try context.save()
                isReadyForEditing = true
            }
            try captureLocalChanges(account: account, context: context)
            let pending = try context.fetch(
                FetchDescriptor<PendingSyncOperation>(
                    sortBy: [SortDescriptor(\.clientSequence)]
                )
            )
            let batch = Array(pending.prefix(500))
            let operations = try batch.map { operation -> SyncOperationPayload in
                guard let value = operation.value else { throw SyncAPIError.invalidPayload }
                return SyncOperationPayload(
                    operationId: operation.operationID.uuidString.lowercased(),
                    entityType: operation.entityType,
                    entityId: operation.entityID,
                    day: operation.day,
                    fieldName: operation.fieldName,
                    value: value,
                    clientTimestamp: operation.clientTimestamp,
                    clientSequence: operation.clientSequence
                )
            }

            let response = try await api.sync(
                SyncRequestPayload(cursor: account.cursor, operations: operations),
                token: token
            )
            let acknowledged = Set(response.operationResults.map(\.operationId))
            for operation in batch where acknowledged.contains(operation.operationID.uuidString.lowercased()) {
                context.delete(operation)
            }

            let hasRejectedOperation = response.operationResults.contains { !$0.applied }
            if response.resetRequired || hasRejectedOperation {
                let snapshot = try await api.snapshot(token: token)
                try applySnapshot(snapshot, account: account, context: context)
                ensureReceipt(forServerDay: snapshot.serverDay, in: context)
            } else {
                var shadow = decodeShadow(account.shadowData)
                for change in response.changes {
                    apply(change: change, in: context)
                    shadow[SyncFieldKey(
                        entityType: change.entityType,
                        entityID: change.entityId,
                        day: change.day,
                        fieldName: change.fieldName
                    )] = change.value
                }
                account.shadowData = try encodeShadow(shadow)
                account.cursor = response.cursor
                ensureReceipt(forServerDay: response.serverDay, in: context)
            }

            try context.save()
            try captureLocalChanges(account: account, context: context)
            refreshPendingCount()
            status = pendingCount == 0 ? .synced : .syncing
            lastErrorMessage = nil
        } catch SyncAPIError.unauthorized {
            tokenStore.delete()
            isAuthenticated = false
            isReadyForEditing = false
            status = .signedOut
            lastErrorMessage = SyncAPIError.unauthorized.localizedDescription
        } catch {
            updateFailure(error)
        }
    }

    private func captureLocalChanges(account: SyncAccountState, context: ModelContext) throws {
        let documents = try context.fetch(FetchDescriptor<ReceiptDocument>())
        let current = SyncProjection.fields(for: documents)
        var shadow = decodeShadow(account.shadowData)
        let now = Date()

        for (key, value) in current where shadow[key] != value {
            account.clientSequence += 1
            context.insert(try PendingSyncOperation(
                key: key,
                value: value,
                clientTimestamp: now,
                clientSequence: account.clientSequence
            ))
            shadow[key] = value
        }

        let currentTodoIDs = Set(current.keys.filter { $0.entityType == .todo }.map(\.entityID))
        let deletedTodoIDs = Set(shadow.compactMap { key, value in
            key.entityType == .todo && key.fieldName == "deleted" && value == .bool(true)
                ? key.entityID
                : nil
        })
        let shadowTodoIDs = Set(
            shadow.keys.filter { $0.entityType == .todo }.map(\.entityID)
        ).subtracting(deletedTodoIDs)
        for missingID in shadowTodoIDs.subtracting(currentTodoIDs) {
            guard let reference = shadow.keys.first(where: {
                $0.entityType == .todo && $0.entityID == missingID
            }) else { continue }
            let deleteKey = SyncFieldKey(
                entityType: .todo,
                entityID: missingID,
                day: reference.day,
                fieldName: "deleted"
            )
            account.clientSequence += 1
            context.insert(try PendingSyncOperation(
                key: deleteKey,
                value: .bool(true),
                clientTimestamp: now,
                clientSequence: account.clientSequence
            ))
            shadow[deleteKey] = .bool(true)
        }

        account.shadowData = try encodeShadow(shadow)
        try context.save()
        refreshPendingCount()
    }

    private func applySnapshot(
        _ snapshot: SnapshotResponsePayload,
        account: SyncAccountState,
        context: ModelContext
    ) throws {
        clearSharedReceipts(in: context)

        for receiptPayload in snapshot.receipts {
            guard let displayDay = ReceiptDay.displayString(fromISO: receiptPayload.day) else { continue }
            let sections = receiptPayload.sections.compactMap { sectionPayload -> TodoSection? in
                guard let kind = ReceiptSectionKind(rawValue: sectionPayload.kind) else { return nil }
                let items = sectionPayload.items.compactMap { itemPayload -> TodoItem? in
                    guard let id = UUID(uuidString: itemPayload.id) else { return nil }
                    let item = TodoItem(
                        id: id,
                        text: itemPayload.text,
                        detail: itemPayload.detail,
                        progress: itemPayload.progress,
                        order: Int(itemPayload.position.rounded())
                    )
                    item.isCompleted = itemPayload.isCompleted
                    return item
                }
                let section = TodoSection(kind: kind, order: sectionPayload.position, items: items)
                section.title = sectionPayload.title
                section.subtitle = sectionPayload.subtitle
                return section
            }
            context.insert(ReceiptDocument(
                brand: receiptPayload.brand,
                subtitle: receiptPayload.subtitle,
                dateText: displayDay,
                slogan: receiptPayload.slogan,
                sections: sections
            ))
        }
        try context.save()

        // 游标过期时服务器快照会替换本地副本；尚未上传的操作必须重新覆盖到
        // 快照之上，否则超过单批 500 项的离线编辑会在界面上暂时丢失。
        let pending = try context.fetch(
            FetchDescriptor<PendingSyncOperation>(
                sortBy: [SortDescriptor(\.clientSequence)]
            )
        )
        for operation in pending {
            guard let value = operation.value else { continue }
            applyValue(
                entityType: operation.entityType,
                entityID: operation.entityID,
                day: operation.day,
                fieldName: operation.fieldName,
                value: value,
                in: context
            )
        }
        try context.save()
        let documents = try context.fetch(FetchDescriptor<ReceiptDocument>())
        account.shadowData = try encodeShadow(SyncProjection.fields(for: documents))
        account.cursor = snapshot.cursor
        account.requiresSnapshot = false
    }

    private func apply(change: ChangePayload, in context: ModelContext) {
        applyValue(
            entityType: change.entityType,
            entityID: change.entityId,
            day: change.day,
            fieldName: change.fieldName,
            value: change.value,
            in: context
        )
    }

    private func applyValue(
        entityType: SyncEntityType,
        entityID: String,
        day: String,
        fieldName: String,
        value: SyncValue,
        in context: ModelContext
    ) {
        guard let document = document(forISODate: day, createIfMissing: true, in: context) else { return }
        switch entityType {
        case .receipt:
            switch fieldName {
            case "brand": document.brand = value.stringValue ?? document.brand
            case "subtitle": document.subtitle = value.stringValue ?? document.subtitle
            case "slogan": document.slogan = value.stringValue ?? document.slogan
            default: break
            }
        case .section:
            guard let kind = ReceiptSectionKind(rawValue: entityID),
                  let section = section(kind: kind, in: document) else { return }
            switch fieldName {
            case "title": section.title = value.stringValue ?? section.title
            case "subtitle": section.subtitle = value.stringValue ?? section.subtitle
            case "position": section.order = value.integerValue ?? section.order
            default: break
            }
        case .todo:
            guard let id = UUID(uuidString: entityID) else { return }
            if fieldName == "deleted", value.boolValue == true {
                if let item = todo(id: id, in: document) {
                    item.section?.items.removeAll { $0.id == id }
                    context.delete(item)
                }
                return
            }
            let item = todo(id: id, in: document) ?? makeTodo(id: id, in: document)
            switch fieldName {
            case "section_kind":
                guard let raw = value.stringValue,
                      let kind = ReceiptSectionKind(rawValue: raw),
                      let target = section(kind: kind, in: document),
                      item.section?.id != target.id else { break }
                item.section?.items.removeAll { $0.id == item.id }
                target.items.append(item)
            case "text": item.text = value.stringValue ?? item.text
            case "detail": item.detail = value.stringValue ?? item.detail
            case "is_completed": item.isCompleted = value.boolValue ?? item.isCompleted
            case "progress": item.progress = value.doubleValue ?? item.progress
            case "position":
                item.order = Int((value.doubleValue ?? Double(item.order)).rounded())
                item.section?.items.sort { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
            default: break
            }
        }
    }

    private func document(
        forISODate day: String,
        createIfMissing: Bool,
        in context: ModelContext
    ) -> ReceiptDocument? {
        guard let displayDay = ReceiptDay.displayString(fromISO: day) else { return nil }
        let documents = (try? context.fetch(FetchDescriptor<ReceiptDocument>())) ?? []
        if let existing = documents.first(where: { $0.dateText == displayDay }) { return existing }
        guard createIfMissing else { return nil }
        let document = ReceiptDocument(dateText: displayDay)
        context.insert(document)
        return document
    }

    private func section(kind: ReceiptSectionKind, in document: ReceiptDocument) -> TodoSection? {
        if let existing = document.sections.first(where: { $0.kind == kind }) { return existing }
        let section = TodoSection(kind: kind, order: ReceiptSectionKind.allCases.firstIndex(of: kind) ?? 0)
        document.sections.append(section)
        return section
    }

    private func todo(id: UUID, in document: ReceiptDocument) -> TodoItem? {
        document.sections.lazy.flatMap(\.items).first(where: { $0.id == id })
    }

    private func makeTodo(id: UUID, in document: ReceiptDocument) -> TodoItem {
        let target = section(kind: .mustDo, in: document)!
        let item = TodoItem(id: id, order: target.items.count)
        target.items.append(item)
        return item
    }

    private func ensureReceipt(forServerDay day: String, in context: ModelContext) {
        _ = document(forISODate: day, createIfMissing: true, in: context)
    }

    private func clearSharedReceipts(in context: ModelContext) {
        for document in (try? context.fetch(FetchDescriptor<ReceiptDocument>())) ?? [] {
            context.delete(document)
        }
    }

    private func clearSyncState(in context: ModelContext) {
        for account in (try? context.fetch(FetchDescriptor<SyncAccountState>())) ?? [] {
            context.delete(account)
        }
        for operation in (try? context.fetch(FetchDescriptor<PendingSyncOperation>())) ?? [] {
            context.delete(operation)
        }
    }

    private func currentAccount() -> SyncAccountState? {
        try? modelContainer.mainContext.fetch(FetchDescriptor<SyncAccountState>()).first
    }

    private func refreshPendingCount() {
        pendingCount = ((try? modelContainer.mainContext.fetch(
            FetchDescriptor<PendingSyncOperation>()
        )) ?? []).count
    }

    private func decodeShadow(_ data: Data) -> [SyncFieldKey: SyncValue] {
        guard !data.isEmpty,
              let entries = try? JSONDecoder().decode([SyncShadowEntry].self, from: data) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })
    }

    private func encodeShadow(_ shadow: [SyncFieldKey: SyncValue]) throws -> Data {
        let entries = shadow.map { SyncShadowEntry(key: $0.key, value: $0.value) }
            .sorted {
                ($0.key.day, $0.key.entityType.rawValue, $0.key.entityID, $0.key.fieldName)
                    < ($1.key.day, $1.key.entityType.rawValue, $1.key.entityID, $1.key.fieldName)
            }
        return try JSONEncoder().encode(entries)
    }

    private func updateFailure(_ error: Error) {
        lastErrorMessage = localizedMessage(for: error)
        if let urlError = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .timedOut,
            .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(urlError.code) {
            status = .offline
        } else {
            status = .failed(lastErrorMessage ?? "未知错误")
        }
        refreshPendingCount()
    }

    private func localizedMessage(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static var currentDeviceName: String {
#if os(macOS)
        Host.current().localizedName ?? "Mac"
#else
        UIDevice.current.name
#endif
    }
}
