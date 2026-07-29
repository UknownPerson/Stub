import Foundation
import Security

enum SyncAPIError: LocalizedError, Equatable {
    case invalidResponse
    case unauthorized
    case server(status: Int, message: String)
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "同步服务器返回了无法识别的响应。"
        case .unauthorized:
            return "登录已失效，请重新登录。"
        case .server(_, let message):
            return message
        case .invalidPayload:
            return "本地同步数据无法编码。"
        }
    }
}

struct EmptyResponse: Decodable {}

protocol SyncAPIProviding {
    func login(username: String, password: String, deviceName: String) async throws -> LoginResponsePayload
    func logout(token: String) async throws
    func devices(token: String) async throws -> [DevicePayload]
    func revoke(deviceID: String, token: String) async throws
    func sync(_ payload: SyncRequestPayload, token: String) async throws -> SyncResponsePayload
    func snapshot(token: String) async throws -> SnapshotResponsePayload
}

final class SyncAPIClient: SyncAPIProviding {
    static let productionBaseURL = URL(string: "https://stub.freopen.uno")!

    private let baseURL: URL
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(baseURL: URL = productionBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Self.iso8601String(from: date))
        }
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            guard let date = Self.date(fromISO8601: value) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO 8601 date"
                )
            }
            return date
        }
        self.decoder = decoder
    }

    func login(username: String, password: String, deviceName: String) async throws -> LoginResponsePayload {
        try await request(
            path: "/v1/auth/login",
            method: "POST",
            body: LoginRequestPayload(
                username: username,
                password: password,
                deviceName: deviceName,
                platform: Self.clientPlatform
            ),
            token: nil
        )
    }

    func logout(token: String) async throws {
        try await requestWithoutBody(path: "/v1/auth/logout", method: "POST", token: token)
    }

    func devices(token: String) async throws -> [DevicePayload] {
        try await request(path: "/v1/devices", method: "GET", body: Optional<Int>.none, token: token)
    }

    func revoke(deviceID: String, token: String) async throws {
        try await requestWithoutBody(
            path: "/v1/devices/\(deviceID)",
            method: "DELETE",
            token: token
        )
    }

    func sync(_ payload: SyncRequestPayload, token: String) async throws -> SyncResponsePayload {
        try await request(path: "/v1/sync", method: "POST", body: payload, token: token)
    }

    func snapshot(token: String) async throws -> SnapshotResponsePayload {
        try await request(path: "/v1/snapshot", method: "GET", body: Optional<Int>.none, token: token)
    }

    private func request<Response: Decodable, Body: Encodable>(
        path: String,
        method: String,
        body: Body?,
        token: String?
    ) async throws -> Response {
        let (data, response) = try await perform(path: path, method: method, body: body, token: token)
        try validate(data: data, response: response)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw SyncAPIError.invalidResponse
        }
    }

    private func requestWithoutBody(path: String, method: String, token: String) async throws {
        let (data, response) = try await perform(
            path: path,
            method: method,
            body: Optional<Int>.none,
            token: token
        )
        try validate(data: data, response: response)
    }

    private func perform<Body: Encodable>(
        path: String,
        method: String,
        body: Body?,
        token: String?
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try encoder.encode(body)
            } catch {
                throw SyncAPIError.invalidPayload
            }
        }

        let (data, rawResponse) = try await session.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw SyncAPIError.invalidResponse
        }
        return (data, response)
    }

    private func validate(data: Data, response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 {
                throw SyncAPIError.unauthorized
            }
            let detail = (try? decoder.decode(APIErrorPayload.self, from: data).detail)
                ?? "同步服务器暂时不可用（\(response.statusCode)）。"
            throw SyncAPIError.server(status: response.statusCode, message: detail)
        }
    }

    static func iso8601String(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func date(fromISO8601 value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }

    private static var clientPlatform: String {
#if os(macOS)
        "macos"
#else
        "ios"
#endif
    }
}

protocol SyncTokenStoring {
    func read() -> String?
    func save(_ token: String) throws
    func delete()
}

final class SyncTokenStore: SyncTokenStoring {
    private let service = {
#if os(macOS)
        // The first local Mac build was launched unsigned, so its Keychain ACL was tied to
        // an unstable code hash and prompted again on every polling read. A fresh service
        // lets the consistently development-signed app establish a stable ACL.
        "com.freopen.StubMac.sync.v2"
#else
        "com.freopen.Stub.sync"
#endif
    }()
    private let account = "device-session"

    func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data else { return nil }
        let isHardened = item[kSecAttrAccessible as String] as? String
            == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        guard isHardened || hardenAccessibility() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String) throws {
        guard let data = token.data(using: .utf8) else {
            throw SyncAPIError.invalidPayload
        }
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // Sync runs only while the UI is active, so the bearer token does not
            // need to remain readable while the phone or Mac is locked.
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(identity as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insertion = identity
            attributes.forEach { insertion[$0.key] = $0.value }
            guard SecItemAdd(insertion as CFDictionary, nil) == errSecSuccess else {
                throw SyncAPIError.invalidPayload
            }
        } else if status != errSecSuccess {
            throw SyncAPIError.invalidPayload
        }
    }

    func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func hardenAccessibility() -> Bool {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        // Existing installations may still hold the older after-first-unlock
        // item. Upgrade it on the first successful unlocked read as well as save.
        return SecItemUpdate(identity as CFDictionary, attributes as CFDictionary) == errSecSuccess
    }
}
