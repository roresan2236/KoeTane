import AppKit
import Security

enum AIProvider: String, CaseIterable, Codable {
    case chatGPT, openAI, anthropic

    var title: String {
        switch self {
        case .chatGPT: return "ChatGPT"
        case .openAI: return "OpenAI API"
        case .anthropic: return "Claude API"
        }
    }
}

struct AIModel: Equatable, Codable {
    let id: String
    let name: String
}

struct AIChoice: Equatable {
    let provider: AIProvider
    let model: AIModel
    var title: String { provider.title + " · " + model.name }

    static func menuTitles(for choices: [AIChoice]) -> [String] {
        let names = Dictionary(grouping: choices, by: \.model.name)
        let titles = Dictionary(grouping: choices, by: \.title)
        return choices.map { choice in
            guard (names[choice.model.name]?.count ?? 0) > 1 else { return choice.model.name }
            let label = choice.model.name + " · " + choice.provider.title
            guard (titles[choice.title]?.count ?? 0) > 1 else { return label }
            return label + " (\(choice.model.id))"
        }
    }
}

struct AIModelPreference {
    var defaults: UserDefaults = .standard
    private let key = "selectedCorrectionModel"

    func save(_ choice: AIChoice?) {
        guard let choice else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(["provider": choice.provider.rawValue, "model": choice.model.id], forKey: key)
    }

    func restore(from choices: [AIChoice]) -> AIChoice? {
        guard let saved = defaults.dictionary(forKey: key) as? [String: String] else { return nil }
        // 秘密情報を別の接続先に送らないよう、同名のモデルでも接続先と ID の両方を照合する。
        let selection = choices.first {
            $0.provider.rawValue == saved["provider"] && $0.model.id == saved["model"]
        }
        if selection == nil { save(nil) }
        return selection
    }
}

// 接続情報を履歴・辞書・音声設定のファイルから独立させる。
private struct AICredential {
    let provider: AIProvider

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.roresan2236.KoeTane.AI",
         kSecAttrAccount as String: provider.rawValue,
         kSecAttrSynchronizable as String: false]
    }

    func exists() -> Bool {
        var search = query
        search[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        return SecItemCopyMatching(search as CFDictionary, &attributes) == errSecSuccess
    }

    func read() throws -> Data {
        var search = query
        search[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { throw AIError.keychain }
        return data
    }

    func write(_ data: Data) throws {
        let value = [kSecValueData as String: data]
        let result = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if result == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "KoeTane · " + provider.title
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AIError.keychain }
        } else if result != errSecSuccess { throw AIError.keychain }
    }

    func remove() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw AIError.keychain }
    }
}

enum AIError: LocalizedError {
    case login, apiKey, keychain, models, unavailable, busy, limit, output
    init(_ error: Error) {
        switch error {
        case let error as AIError: self = error
        case CorrectionAPI.Failure.unauthorized: self = .apiKey
        case CorrectionAPI.Failure.noModels: self = .models
        case CorrectionAPI.Failure.rateLimited: self = .limit
        case CorrectionAPI.Failure.unsafeOutput: self = .output
        default: self = .unavailable
        }
    }
    var errorDescription: String? {
        switch self {
        case .login: return L("ChatGPT のログインと利用権限をご確認ください。", "Check your ChatGPT sign-in and plan permissions.")
        case .apiKey: return L("キーと利用権限をご確認ください。", "Check your API key and permissions.")
        case .keychain: return L("キーチェーンにアクセスできません。", "Could not access Keychain.")
        case .models: return L("利用できる文章モデルがありません。", "No compatible text models found.")
        case .busy: return L("処理中です。少し待ってからお試しください。", "Please wait for the current request to finish.")
        case .limit: return L("利用上限または混雑のため処理できません。", "The service is busy or you’ve reached a usage limit.")
        case .output: return L("文章の内容が変わったため、補正を見送りました。", "Skipped an edit that changed the content.")
        case .unavailable: return L("AIに接続できません。接続先と通信環境をご確認ください。", "Could not reach the AI service. Check your connection.")
        }
    }
}

/// キーチェーンから得た選択中の接続先の認証情報だけをメモリに保持する。
/// ChatGPT の更新トークンは保持しない。
struct CorrectionAccess {
    let provider: AIProvider
    let token: String
    let expires: Date

    func isValid(for provider: AIProvider, now: Date = Date()) -> Bool {
        self.provider == provider && expires.timeIntervalSince(now) > 90
    }

    static func load(_ provider: AIProvider) async throws -> Self {
        let vault = AICredential(provider: provider)
        let data = try vault.read()
        if provider == .chatGPT {
            do {
                let session = try await ChatGPTLogin.credentials(data)
                if let updated = session.updated { try vault.write(updated) }
                return Self(provider: provider, token: session.token, expires: session.expires)
            } catch { throw AIError.login }
        }
        return Self(provider: provider, token: String(decoding: data, as: UTF8.self), expires: .distantFuture)
    }
}

@MainActor
final class AICorrection {
    static let shared = AICorrection()
    static let changed = Notification.Name("KoeTaneAIConnectionsChanged")
    static let selectionChanged = Notification.Name("KoeTaneAISelectionChanged")
    private let cacheKey = "connectedAIModels"
    private var catalog: [AIProvider: [AIModel]] = [:]
    private var busy = Set<AIProvider>()
    private let preference = AIModelPreference()
    private var access: CorrectionAccess?
    private var sessionID = UUID()
    private(set) var selection: AIChoice?

    private init() {
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let saved = try? JSONDecoder().decode([AIProvider: [AIModel]].self, from: data) {
            catalog = saved.filter { !$0.value.isEmpty && AICredential(provider: $0.key).exists() }
        }
        selection = preference.restore(from: choices)
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(clearAccess), name: event, object: nil)
        }
    }

    @objc private func clearAccess() {
        sessionID = UUID()
        access = nil
    }

    var choices: [AIChoice] {
        AIProvider.allCases.flatMap { provider in
            (catalog[provider] ?? []).map { AIChoice(provider: provider, model: $0) }
        }
    }

    func isConnected(_ provider: AIProvider) -> Bool { catalog[provider] != nil }

    func select(_ choice: AIChoice?) {
        let next = choice.flatMap { choices.contains($0) ? $0 : nil }
        guard selection != next else { return }
        if selection?.provider != next?.provider { clearAccess() }
        selection = next
        preference.save(next)
        NotificationCenter.default.post(name: Self.selectionChanged, object: nil)
    }

    private func update(_ provider: AIProvider, models: [AIModel]?) {
        if access?.provider == provider { clearAccess() }
        catalog[provider] = models
        selection = preference.restore(from: choices)
        UserDefaults.standard.set(try? JSONEncoder().encode(catalog), forKey: cacheKey)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func connect(_ provider: AIProvider, key: String) async throws {
        guard busy.insert(provider).inserted else { throw AIError.busy }
        defer { busy.remove(provider) }
        let vault = AICredential(provider: provider)
        let data: Data
        let token: String
        if provider == .chatGPT {
            do {
                let old = vault.exists() ? try vault.read() : nil
                data = try await ChatGPTLogin.connect(previous: old)
                token = try await ChatGPTLogin.credentials(data).token
            } catch { throw AIError.login }
        } else {
            token = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { throw AIError.apiKey }
            data = Data(token.utf8)
        }
        do {
            let models = try await CorrectionAPI.models(provider: provider, token: token)
            try Task.checkCancellation()
            guard !models.isEmpty else { throw AIError.models }
            try vault.write(data)
            update(provider, models: models)
        } catch {
            if provider == .chatGPT { Task { _ = await ChatGPTLogin.revoke(data) } }
            throw AIError(error)
        }
    }

    func disconnect(_ provider: AIProvider) async throws -> Bool {
        guard busy.insert(provider).inserted else { throw AIError.busy }
        defer { busy.remove(provider) }
        let vault = AICredential(provider: provider)
        let old = provider == .chatGPT ? try? vault.read() : nil
        try vault.remove()
        update(provider, models: nil)
        if let old { return await ChatGPTLogin.revoke(old) }
        return provider != .chatGPT
    }

    func correct(_ text: String, using choice: AIChoice) async throws -> String {
        let provider = choice.provider
        guard choices.contains(choice), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.models
        }
        guard busy.insert(provider).inserted else { throw AIError.busy }
        defer { busy.remove(provider) }
        let current = sessionID
        let authorization: CorrectionAccess
        if let access, access.isValid(for: provider) {
            authorization = access
        } else {
            authorization = try await CorrectionAccess.load(provider)
            try Task.checkCancellation()
            guard current == sessionID else { throw AIError.login }
            if selection?.provider == provider { access = authorization }
        }
        try Task.checkCancellation()
        do {
            return try await CorrectionAPI.correct(text, model: choice.model, provider: provider, token: authorization.token)
        } catch CorrectionAPI.Failure.unauthorized {
            clearAccess()
            throw CorrectionAPI.Failure.unauthorized
        }
    }
}
