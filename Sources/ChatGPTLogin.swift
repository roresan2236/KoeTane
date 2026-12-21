import AppKit
import CryptoKit
import Network
import Security

// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
// 接続ごとの資格情報は呼び出し元のキーチェーンだけで管理する。
enum ChatGPTLogin {
    private static let issuer = "https://auth.openai.com"
    private static let resource = "https://api.openai.com/v1"
    private static let planScope = "chatgpt.tokens.use.direct"
    private static let registration = "dynamic_agent_client"
    private enum Failure: Error { case invalid, denied, timeout, unavailable, server }

    private struct Session: Codable {
        let clientID, subject, idToken, access, refresh, scope: String
        let expires: Date
    }

    private struct Tokens: Decodable {
        let access_token, token_type: String
        let id_token, refresh_token, scope: String?
        let expires_in: TimeInterval
    }

    static func connect(previous: Data? = nil) async throws -> Data {
        let saved = try previous.map { try JSONDecoder().decode(Session.self, from: $0) }
        let state = try random(), nonce = try random(), verifier = try random()
        let challenge = encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        let hostID = await installationID()
        let reply = try await Callback().authorize(state: state) { redirect in
            var parameters = [
                "client_id": saved?.clientID ?? registration, "ext_agent_host_id": hostID,
                "response_type": "code", "redirect_uri": redirect, "resource": resource,
                "scope": "openid profile email offline_access resource.invoke " + planScope,
                "state": state, "nonce": nonce, "code_challenge_method": "S256", "code_challenge": challenge
            ]
            if let saved { parameters["id_token_hint"] = saved.idToken }
            else { parameters["agent_name_hint"] = "KoeTane" }
            return URL(string: issuer + "/api/accounts/authorize?" + form(parameters))
        }
        guard let clientID = reply.clientID ?? saved?.clientID, !clientID.isEmpty, clientID != registration,
              saved == nil || clientID == saved?.clientID else { throw Failure.invalid }
        let tokens = try await exchange(["grant_type": "authorization_code", "code": reply.code,
                                         "redirect_uri": reply.redirect, "code_verifier": verifier,
                                         "client_id": clientID, "resource": resource])
        guard let id = tokens.id_token, let refresh = tokens.refresh_token, !refresh.isEmpty,
              let scope = tokens.scope, hasPermission(scope) else { throw Failure.denied }
        let subject = try await verify(id, clientID: clientID, nonce: nonce)
        guard saved == nil || saved?.subject == subject else { throw Failure.invalid }
        return try JSONEncoder().encode(Session(clientID: clientID, subject: subject, idToken: id,
            access: tokens.access_token, refresh: refresh, scope: scope, expires: Date().addingTimeInterval(tokens.expires_in)))
    }

    // 同一接続の更新は呼び出し側で直列化し、updated を保存してから API を呼ぶ。
    static func credentials(_ saved: Data) async throws -> (token: String, updated: Data?, expires: Date) {
        let current = try JSONDecoder().decode(Session.self, from: saved)
        guard hasPermission(current.scope) else { throw Failure.denied }
        if current.expires.timeIntervalSinceNow > 90 { return (current.access, nil, current.expires) }
        let tokens = try await exchange(["grant_type": "refresh_token", "client_id": current.clientID,
                                         "refresh_token": current.refresh, "resource": resource])
        let scope = tokens.scope ?? current.scope
        let refresh = tokens.refresh_token ?? current.refresh
        guard hasPermission(scope), !refresh.isEmpty else { throw Failure.denied }
        if let id = tokens.id_token {
            let subject = try await verify(id, clientID: current.clientID, nonce: nil)
            guard current.subject == subject else { throw Failure.invalid }
        }
        let next = Session(clientID: current.clientID, subject: current.subject, idToken: tokens.id_token ?? current.idToken,
                           access: tokens.access_token, refresh: refresh, scope: scope,
                           expires: Date().addingTimeInterval(tokens.expires_in))
        return (next.access, try JSONEncoder().encode(next), next.expires)
    }

    static func revoke(_ saved: Data) async -> Bool {
        guard let session = try? JSONDecoder().decode(Session.self, from: saved) else { return false }
        let parameters = ["client_id": session.clientID, "token": session.refresh, "token_type_hint": "refresh_token"]
        let path = "/api/accounts/oauth/revoke"
        do {
            _ = try await request(path, parameters)
            return true
        } catch {
            guard !Task.isCancelled, error is URLError || error as? Failure == .server else { return false }
            do {
                try await Task.sleep(for: .seconds(1))
                _ = try await request(path, parameters)
                return true
            } catch { return false }
        }
    }

    @MainActor private static func installationID() -> String {
        let key = "chatGPTInstallationID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    private static func hasPermission(_ scope: String) -> Bool {
        scope.split(separator: " ").contains(Substring(planScope))
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw Failure.unavailable }
        return encode(Data(bytes))
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ input: String) throws -> Data {
        let raw = input.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - raw.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: raw + padding), !data.isEmpty else { throw Failure.invalid }
        return data
    }

    private static func form(_ values: [String: String]) -> String {
        var parts = URLComponents()
        parts.queryItems = values.map { URLQueryItem(name: $0.key, value: $0.value) }
        return (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func request(_ path: String, _ fields: [String: String]? = nil) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: URL(string: issuer + path)!)
        if let fields {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(form(fields).utf8)
        }
        let (data, response) = try await session.data(for: req)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unavailable }
        if (500...599).contains(status) { throw Failure.server }
        guard status == 200 else { throw Failure.unavailable }
        return data
    }

    private static func exchange(_ parameters: [String: String]) async throws -> Tokens {
        let data = try await request("/api/accounts/oauth/token", parameters)
        let tokens = try JSONDecoder().decode(Tokens.self, from: data)
        guard tokens.token_type.lowercased() == "bearer", !tokens.access_token.isEmpty,
              tokens.expires_in > 0 else { throw Failure.invalid }
        return tokens
    }

    private struct KeySet: Decodable {
        struct Key: Decodable {
            let kty: String
            let kid, n, e, alg, use: String?
        }
        let keys: [Key]
    }

    private static func verify(_ jwt: String, clientID: String, nonce: String?) async throws -> String {
        let parts = jwt.components(separatedBy: ".")
        guard parts.count == 3, let header = try JSONSerialization.jsonObject(with: decode(parts[0])) as? [String: Any],
              header["alg"] as? String == "RS256", let kid = header["kid"] as? String else { throw Failure.invalid }
        let jwks = try await request("/.well-known/jwks.json")
        let keys = try JSONDecoder().decode(KeySet.self, from: jwks).keys
        guard let key = keys.first(where: { $0.kid == kid && $0.kty == "RSA" && ($0.alg ?? "RS256") == "RS256"
            && ($0.use ?? "sig") == "sig" }) else { throw Failure.invalid }
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        let signature = try decode(parts[2])
        guard SecKeyVerifySignature(try publicKey(key), .rsaSignatureMessagePKCS1v15SHA256, signed as CFData,
                                    signature as CFData, nil) else { throw Failure.invalid }
        let payload = try decode(parts[1])
        let now = Date().timeIntervalSince1970
        guard let claims = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              claims["iss"] as? String == issuer, let subject = claims["sub"] as? String, !subject.isEmpty,
              let expiry = claims["exp"] as? Double, expiry > now,
              let issued = claims["iat"] as? Double, issued <= now + 60, issued < expiry,
              claims["nbf"] == nil || (claims["nbf"] as? Double ?? .infinity) <= now + 60,
              nonce == nil || claims["nonce"] as? String == nonce else { throw Failure.invalid }
        let audience = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
        let party = claims["azp"] as? String
        guard audience.contains(clientID), (party == nil && audience.count == 1) || party == clientID
        else { throw Failure.invalid }
        return subject
    }

    // Security.framework は RSA 公開鍵を PKCS#1 DER 形式で受け取る。
    private static func publicKey(_ key: KeySet.Key) throws -> SecKey {
        func der(_ tag: UInt8, _ bytes: Data) throws -> Data {
            let n = bytes.count
            guard n < 65536 else { throw Failure.invalid }
            if n < 128 { return Data([tag, UInt8(n)]) + bytes }
            if n < 256 { return Data([tag, 0x81, UInt8(n)]) + bytes }
            return Data([tag, 0x82, UInt8(n >> 8), UInt8(n & 255)]) + bytes
        }
        func integer(_ encoded: String) throws -> Data {
            let data = try decode(encoded)
            return try der(0x02, data[0] >= 128 ? Data([0]) + data : data)
        }
        guard let modulus = key.n, let exponent = key.e else { throw Failure.invalid }
        let data = try der(0x30, integer(modulus) + integer(exponent))
        let options = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let value = SecKeyCreateWithData(data as CFData, options as CFDictionary, nil) else { throw Failure.invalid }
        return value
    }
}

private extension ChatGPTLogin {
    struct Reply {
        let code: String
        let clientID: String?
        let redirect: String
    }

    // 同一のメインキューで受信、タイムアウト、キャンセルを処理する。
    @MainActor final class Callback {
        private var pending: CheckedContinuation<Reply, Error>?
        private var listener: NWListener?
        private var redirect = ""
        private var state = ""

        func authorize(state: String, url: @escaping @Sendable (String) -> URL?) async throws -> Reply {
            self.state = state
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            params.requiredInterfaceType = .loopback
            let server = try NWListener(using: params)
            listener = server
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    pending = continuation
                    server.stateUpdateHandler = { [weak self] status in
                        MainActor.assumeIsolated {
                            guard let self, self.pending != nil else { return }
                            switch status {
                            case .ready:
                                guard self.redirect.isEmpty, let port = self.listener?.port else { return }
                                self.redirect = "http://127.0.0.1:\(port.rawValue)/auth/callback"
                                guard let target = url(self.redirect), NSWorkspace.shared.open(target) else {
                                    self.finish(.failure(Failure.unavailable))
                                    return
                                }
                            case .failed: self.finish(.failure(Failure.unavailable))
                            default: break
                            }
                        }
                    }
                    server.newConnectionHandler = { [weak self] connection in
                        MainActor.assumeIsolated {
                            guard let self, self.pending != nil else { connection.cancel(); return }
                            connection.start(queue: .main)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak connection] in connection?.cancel() }
                            self.read(connection, Data())
                        }
                    }
                    server.start(queue: .main)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in self?.finish(.failure(Failure.timeout)) }
                }
            } onCancel: {
                Task { @MainActor in self.finish(.failure(CancellationError())) }
            }
        }

        private func read(_ connection: NWConnection, _ prefix: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, done, error in
                MainActor.assumeIsolated {
                    guard let self, self.pending != nil, let bytes, error == nil,
                          prefix.count + bytes.count <= 16384 else { connection.cancel(); return }
                    let data = prefix + bytes
                    if let end = data.range(of: Data("\r\n\r\n".utf8)) {
                        let header = String(decoding: data[..<end.lowerBound], as: UTF8.self)
                        self.handle(header, connection)
                    } else if done { connection.cancel() }
                    else { self.read(connection, data) }
                }
            }
        }

        private func handle(_ header: String, _ connection: NWConnection) {
            let lines = header.components(separatedBy: "\r\n")
            let request = lines[0].split(separator: " ")
            guard request.count == 3, request[0] == "GET",
                  let port = listener?.port,
                  lines.dropFirst().contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port.rawValue)" }),
                  request[1].hasPrefix("/auth/callback?"),
                  let params = URLComponents(string: String(request[1]))?.queryItems,
                  Set(params.map(\.name)).count == params.count,
                  params.first(where: { $0.name == "state" })?.value == state
            else { connection.cancel(); return }
            let fields = Dictionary(uniqueKeysWithValues: params.map { ($0.name, $0.value ?? "") })
            let result: Result<Reply, Error>
            if let code = fields["code"], !code.isEmpty, fields["error"] == nil,
               fields["iss"] == nil || fields["iss"] == issuer {
                result = .success(Reply(code: code, clientID: fields["client_id"], redirect: redirect))
            } else { result = .failure(Failure.denied) }
            let ja = UserDefaults.standard.string(forKey: "uiLanguage") != "en"
            let body = ja ? "このタブを閉じて、KoeTane に戻ってください。" : "Close this tab and return to KoeTane."
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\n" +
                "Referrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            finish(result)
        }

        private func finish(_ result: Result<Reply, Error>) {
            listener?.cancel()
            listener = nil
            pending?.resume(with: result)
            pending = nil
        }
    }
}
