import Foundation
import Security

/// Secrets stay in this iPhone's Keychain (never in the project files or UserDefaults).
enum Keychain {
    enum Item: String, CaseIterable {
        case groqKey = "groq-api-key"
        case cobaltKey = "cobalt-api-key"
        case postizKey = "postiz-api-key"
        case webhookSecret = "webhook-secret"
    }

    static let service = "com.bobbymedia.hitclip"

    static func base(_ item: Item) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: item.rawValue]
    }

    @discardableResult
    static func save(_ value: String, for item: Item) -> Bool {
        delete(item)
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return true }
        var q = base(item)
        q[kSecValueData as String] = Data(v.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func load(_ item: Item) -> String? {
        var q = base(item)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func has(_ item: Item) -> Bool { load(item) != nil }

    static func delete(_ item: Item) {
        SecItemDelete(base(item) as CFDictionary)
    }
}

enum SpeechLanguage: String, Codable, CaseIterable, Identifiable {
    case enUS = "en-US"
    case enNG = "en-NG"
    case enGB = "en-GB"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .enUS: return "English (US)"
        case .enNG: return "English (Nigeria)"
        case .enGB: return "English (UK)"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var speech: SpeechLanguage = .enUS
    var useApple = true
    var useGroq = true
    var maxClips = 8
    var deadAir = DeadAirSettings()
    var defaultCaptions = CaptionSettings()
    var defaultReframe: ReframeMode = .track
    var cobaltURL = ""
    var postizURL = "https://api.postiz.com"
    var webhookURL = ""
    var saveToAlbum = true

    static let key = "hitclip.settings.v1"

    static func load() -> AppSettings {
        guard let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(AppSettings.self, from: d) else {
            return AppSettings()
        }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

/// The real network, used by the app only (tests use a mock).
struct URLSessionHTTP: HTTPClient {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}
