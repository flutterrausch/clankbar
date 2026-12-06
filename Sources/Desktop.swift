// The account the Claude desktop app is signed into: its claude.ai cookies, decrypted with the
// "Claude Safe Storage" Keychain item, and claude.ai's usage endpoint.

import CommonCrypto
import Foundation
import SQLite3


// MARK: - Claude desktop session

enum FetchError: LocalizedError {
    case keychain, notSignedIn, http(Int), badResponse

    var errorDescription: String? {
        switch self {
        case .keychain: "Can't read \"Claude Safe Storage\" from the Keychain."
        case .notSignedIn: "Claude desktop app isn't signed in."
        case .http(let code): code == 401 || code == 403
            ? "claude.ai rejected the session (HTTP \(code)). Open Claude desktop once, then refresh."
            : "claude.ai returned HTTP \(code)."
        case .badResponse: "Unexpected response from claude.ai."
        }
    }
}

enum ClaudeDesktop {
    static let cookiesPath = NSHomeDirectory() + "/Library/Application Support/Claude/Cookies"
    nonisolated(unsafe) static var key: Data?

    /// Chromium safeStorage key: PBKDF2-SHA1 of the Keychain password, "saltysalt", 1003 rounds.
    static func storageKey() throws -> Data {
        if let key { return key }
        guard let password = Keychain.read(service: "Claude Safe Storage") else { throw FetchError.keychain }
        var derived = Data(count: 16)
        let salt = Data("saltysalt".utf8)
        let status = derived.withUnsafeMutableBytes { d in
            password.withUnsafeBytes { p in
                salt.withUnsafeBytes { s in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         p.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                         d.baseAddress?.assumingMemoryBound(to: UInt8.self), 16)
                }
            }
        }
        guard status == kCCSuccess else { throw FetchError.keychain }
        key = derived
        return derived
    }

    static func decrypt(_ blob: Data, host: String, key: Data) -> String? {
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) || blob.prefix(3) == Data("v11".utf8) else { return nil }
        let ct = blob.dropFirst(3)
        let iv = Data(repeating: 0x20, count: 16)
        var out = Data(count: ct.count + kCCBlockSizeAES128)
        var outLen = 0
        let cap = out.count
        let status = out.withUnsafeMutableBytes { o in
            ct.withUnsafeBytes { c in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { i in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                k.baseAddress, 16, i.baseAddress, c.baseAddress, ct.count, o.baseAddress, cap, &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        var pt = out.prefix(outLen)
        // Newer Chromium prefixes the plaintext with SHA256(host).
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let h = Data(host.utf8)
        _ = h.withUnsafeBytes { CC_SHA256($0.baseAddress, CC_LONG(h.count), &hash) }
        if pt.count >= 32, Data(pt.prefix(32)) == Data(hash) { pt = pt.dropFirst(32) }
        return String(data: pt, encoding: .utf8)
    }

    static func cookies() throws -> [String: String] {
        let key = try storageKey()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(atPath: cookiesPath, toPath: tmp.path)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw FetchError.notSignedIn }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "select host_key, name, encrypted_value from cookies where host_key like '%claude.ai'"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw FetchError.notSignedIn }
        defer { sqlite3_finalize(stmt) }

        var result: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let host = String(cString: sqlite3_column_text(stmt, 0))
            let name = String(cString: sqlite3_column_text(stmt, 1))
            guard let bytes = sqlite3_column_blob(stmt, 2) else { continue }
            let blob = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 2)))
            if let v = decrypt(blob, host: host, key: key) { result[name] = v }
        }
        return result
    }
}

// MARK: - claude.ai API

enum ClaudeAPI {
    static let unknownEmail = "Unknown account"
    nonisolated(unsafe) static var accountCache: (session: String, email: String, name: String?)?

    static func get(_ path: String, cookies: [String: String]) async throws -> [String: Any] {
        guard let json = try await getJSON(path, cookies: cookies) as? [String: Any] else { throw FetchError.badResponse }
        return json
    }

    static func getJSON(_ path: String, cookies: [String: String]) async throws -> Any {
        var req = URLRequest(url: URL(string: "https://claude.ai" + path)!, timeoutInterval: 15)
        req.setValue(cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0 Safari/537.36",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw FetchError.http(code) }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// The account's chat (Pro/Max) organization, for when lastActiveOrg doesn't belong to the session.
    static func chatOrg(cookies: [String: String]) async throws -> String {
        let orgs = try await getJSON("/api/organizations", cookies: cookies) as? [[String: Any]] ?? []
        let chat = orgs.first { ($0["capabilities"] as? [String])?.contains("chat") == true } ?? orgs.first
        guard let id = chat?["uuid"] as? String else { throw FetchError.badResponse }
        return id
    }

    static func fetch() async throws -> Snapshot {
        let ck = try ClaudeDesktop.cookies()
        guard let session = ck["sessionKey"] else { throw FetchError.notSignedIn }
        // Right after an account switch, lastActiveOrg can still name the previous account's org.
        var usage: [String: Any]
        do {
            guard let org = ck["lastActiveOrg"] else { throw FetchError.http(403) }
            usage = try await get("/api/organizations/\(org)/usage", cookies: ck)
        } catch FetchError.http(let code) where code == 403 || code == 404 {
            usage = try await get("/api/organizations/\(try await chatOrg(cookies: ck))/usage", cookies: ck)
        }

        // The account only changes with the session cookie, so look it up once per session.
        var email: String?, name: String?
        if let c = accountCache, c.session == session { (email, name) = (c.email, c.name) }
        else if let account = try? await get("/api/account", cookies: ck) {
            email = account["email_address"] as? String
            // Like the desktop app: the name Claude calls you, else the first name.
            let display = (account["display_name"] as? String)?.trimmingCharacters(in: .whitespaces)
            let first = (account["full_name"] as? String)?.split(separator: " ").first.map(String.init)
            name = display?.isEmpty == false ? display : first
            if let email { accountCache = (session, email, name) }
        }

        return Snapshot(email: email ?? unknownEmail, name: name, limits: Limit.parse(usage), updated: Date())
    }
}
