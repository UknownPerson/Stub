import Foundation
import SwiftData

enum SyncEntityType: String, Codable {
    case receipt
    case section
    case todo
}

enum SyncValue: Codable, Equatable {
    case string(String)
    case bool(Bool)
    case integer(Int)
    case double(Double)
    case null

    static func == (lhs: SyncValue, rhs: SyncValue) -> Bool {
        switch (lhs, rhs) {
        case (.string(let lhs), .string(let rhs)): return lhs == rhs
        case (.bool(let lhs), .bool(let rhs)): return lhs == rhs
        case (.integer(let lhs), .integer(let rhs)): return lhs == rhs
        case (.double(let lhs), .double(let rhs)): return lhs == rhs
        case (.integer(let lhs), .double(let rhs)), (.double(let rhs), .integer(let lhs)):
            // JSON does not preserve an integer-versus-floating-point distinction.
            // Treat equal numeric values as the same field so a server echo of 0
            // cannot create an endless 0.0 upload loop.
            return Double(lhs) == rhs
        case (.null, .null): return true
        default: return false
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .integer(let value): return Double(value)
        default: return nil
        }
    }

    var integerValue: Int? {
        switch self {
        case .integer(let value): return value
        case .double(let value): return Int(value)
        default: return nil
        }
    }
}

struct SyncFieldKey: Codable, Hashable {
    let entityType: SyncEntityType
    let entityID: String
    let day: String
    let fieldName: String
}

struct SyncShadowEntry: Codable, Equatable {
    let key: SyncFieldKey
    let value: SyncValue
}

enum SyncProjection {
    static func fields(for documents: [ReceiptDocument]) -> [SyncFieldKey: SyncValue] {
        var fields: [SyncFieldKey: SyncValue] = [:]
        for document in documents {
            guard let day = ReceiptDay.isoString(fromDisplay: document.dateText) else { continue }
            fields[key(.receipt, day, day, "brand")] = .string(document.brand)
            fields[key(.receipt, day, day, "subtitle")] = .string(document.subtitle)
            fields[key(.receipt, day, day, "slogan")] = .string(document.slogan)

            for section in document.sections {
                let sectionID = section.kind.rawValue
                fields[key(.section, sectionID, day, "title")] = .string(section.title)
                fields[key(.section, sectionID, day, "subtitle")] = .string(section.subtitle)
                fields[key(.section, sectionID, day, "position")] = .integer(section.order)
                for item in section.items {
                    let itemID = item.id.uuidString.lowercased()
                    fields[key(.todo, itemID, day, "section_kind")] = .string(sectionID)
                    fields[key(.todo, itemID, day, "text")] = .string(item.text)
                    fields[key(.todo, itemID, day, "detail")] = .string(item.detail)
                    fields[key(.todo, itemID, day, "is_completed")] = .bool(item.isCompleted)
                    fields[key(.todo, itemID, day, "progress")] = .double(item.clampedProgress)
                    fields[key(.todo, itemID, day, "position")] = .double(Double(item.order))
                }
            }
        }
        return fields
    }

    private static func key(
        _ entityType: SyncEntityType,
        _ entityID: String,
        _ day: String,
        _ fieldName: String
    ) -> SyncFieldKey {
        SyncFieldKey(entityType: entityType, entityID: entityID, day: day, fieldName: fieldName)
    }
}

enum SyncTextLimit {
    static let receiptBrand = 200
    static let receiptText = 300
    static let sectionTitle = 120
    static let sectionSubtitle = 160
    static let todoText = 500
    static let todoDetail = 300

    static func clamp(_ value: String, to maximumScalars: Int) -> String {
        guard value.unicodeScalars.count > maximumScalars else { return value }
        return String(value.unicodeScalars.prefix(maximumScalars))
    }
}

@Model
final class SyncAccountState {
    @Attribute(.unique) var id: String
    var username: String
    var userID: String
    var deviceID: String
    var cursor: Int
    var clientSequence: Int
    var shadowData: Data
    var requiresSnapshot: Bool = true

    init(
        username: String,
        userID: String,
        deviceID: String,
        cursor: Int = 0,
        clientSequence: Int = 0,
        shadowData: Data = Data()
    ) {
        self.id = "current"
        self.username = username
        self.userID = userID
        self.deviceID = deviceID
        self.cursor = cursor
        self.clientSequence = clientSequence
        self.shadowData = shadowData
        self.requiresSnapshot = true
    }
}

@Model
final class PendingSyncOperation {
    @Attribute(.unique) var operationID: UUID
    var entityTypeRaw: String
    var entityID: String
    var day: String
    var fieldName: String
    var valueData: Data
    var clientTimestamp: Date
    var clientSequence: Int

    var entityType: SyncEntityType {
        SyncEntityType(rawValue: entityTypeRaw) ?? .todo
    }

    var value: SyncValue? {
        try? JSONDecoder().decode(SyncValue.self, from: valueData)
    }

    init(
        key: SyncFieldKey,
        value: SyncValue,
        clientTimestamp: Date,
        clientSequence: Int
    ) throws {
        self.operationID = UUID()
        self.entityTypeRaw = key.entityType.rawValue
        self.entityID = key.entityID
        self.day = key.day
        self.fieldName = key.fieldName
        self.valueData = try JSONEncoder().encode(value)
        self.clientTimestamp = clientTimestamp
        self.clientSequence = clientSequence
    }
}

struct LoginRequestPayload: Encodable {
    let username: String
    let password: String
    let deviceName: String
    let platform: String
}

struct LoginResponsePayload: Decodable {
    let token: String
    let deviceId: String
    let userId: String
}

struct DevicePayload: Decodable, Identifiable {
    let id: String
    let deviceName: String
    let platform: String
    let createdAt: String
    let lastSeenAt: String
    let isCurrent: Bool
}

struct SyncOperationPayload: Encodable {
    let operationId: String
    let entityType: SyncEntityType
    let entityId: String
    let day: String
    let fieldName: String
    let value: SyncValue
    let clientTimestamp: Date
    let clientSequence: Int
}

struct SyncRequestPayload: Encodable {
    let cursor: Int
    let operations: [SyncOperationPayload]
}

struct OperationResultPayload: Decodable {
    let operationId: String
    let sequence: Int
    let applied: Bool
    let reason: String?
}

struct ChangePayload: Decodable {
    let sequence: Int
    let operationId: String
    let deviceId: String
    let entityType: SyncEntityType
    let entityId: String
    let day: String
    let fieldName: String
    let value: SyncValue
    let clientTimestamp: Date
    let clientSequence: Int
}

struct SyncResponsePayload: Decodable {
    let operationResults: [OperationResultPayload]
    let changes: [ChangePayload]
    let cursor: Int
    let resetRequired: Bool
    let serverDay: String
}

struct SnapshotTodoPayload: Decodable {
    let id: String
    let text: String
    let detail: String
    let isCompleted: Bool
    let progress: Double
    let position: Double
}

struct SnapshotSectionPayload: Decodable {
    let kind: String
    let title: String
    let subtitle: String
    let position: Int
    let items: [SnapshotTodoPayload]
}

struct SnapshotReceiptPayload: Decodable {
    let day: String
    let brand: String
    let subtitle: String
    let slogan: String
    let sections: [SnapshotSectionPayload]
}

struct SnapshotResponsePayload: Decodable {
    let cursor: Int
    let serverDay: String
    let receipts: [SnapshotReceiptPayload]
}

struct APIErrorPayload: Decodable {
    let detail: String
}

enum ReceiptDay {
    static let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    static func displayString(from date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = shanghai
        formatter.dateFormat = "yyMMdd"
        return formatter.string(from: date)
    }

    static func isoString(from date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = shanghai
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func isoString(fromDisplay display: String) -> String? {
        guard display.count == 6 else { return nil }
        return "20\(display.prefix(2))-\(display.dropFirst(2).prefix(2))-\(display.suffix(2))"
    }

    static func localizedHistoryDate(fromDisplay display: String, locale: Locale = .current) -> String? {
        guard let iso = isoString(fromDisplay: display) else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withFullDate]
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        guard let date = parser.date(from: iso),
              parser.string(from: date) == iso else { return nil }

        // A receipt is a calendar day, not an instant to convert to the device's time zone.
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = parser.timeZone
        formatter.setLocalizedDateFormatFromTemplate("yyyyMMMd")
        return formatter.string(from: date)
    }

    static func displayString(fromISO iso: String) -> String? {
        let parts = iso.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4 else { return nil }
        return "\(parts[0].suffix(2))\(parts[1])\(parts[2])"
    }
}
