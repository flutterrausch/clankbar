// The account the Claude Code CLI is logged into, which is also what t3code and other tools that run
// `claude` bill. Its login is separate from the desktop app's, so it is often a different account.
//
// Read-only: ClankBar never stores, renews or changes this login. It uses the access token only
// while Claude Code keeps it valid (it does while the CLI is in use) and otherwise skips the account.

import Foundation

enum ClaudeCode {
    static let service = "Claude Code-credentials"
    nonisolated(unsafe) static var profileCache: (token: String, email: String, name: String?)?
    /// Set by a 429; no calls until then.
    nonisolated(unsafe) static var pausedUntil = Date.distantPast

    /// Nil when there's no usable login right now: none, expired, rejected or rate-limited.
    static func fetch(now: Date = Date()) async -> Snapshot? {
        guard now >= pausedUntil, let token = validToken(now: now) else { return nil }
        do {
            var email: String?, name: String?
            if let c = profileCache, c.token == token { (email, name) = (c.email, c.name) }
            else {
                let profile = try await get("/api/oauth/profile", token: token)
                let account = profile["account"] as? [String: Any]
                email = account?["email"] as? String
                name = displayName(account?["display_name"] as? String, full: account?["full_name"] as? String)
                if let email { profileCache = (token, email, name) }
            }
            guard let email else { return nil }
            let usage = try await get("/api/oauth/usage", token: token)
            return Snapshot(email: email, name: name, limits: Limit.parse(usage), updated: Date())
        } catch {
            return nil
        }
    }

    static func validToken(now: Date) -> String? {
        guard let data = Keychain.read(service: service),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String,
              let expiresAt = oauth["expiresAt"] as? Double,
              Date(timeIntervalSince1970: expiresAt / 1000) > now.addingTimeInterval(60) else { return nil }
        return token
    }

    static func get(_ path: String, token: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com" + path)!, timeoutInterval: 15)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = resp as? HTTPURLResponse
        if http?.statusCode == 429 {
            let wait = (http?.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init) ?? 600
            pausedUntil = Date().addingTimeInterval(max(60, wait))
        }
        guard http?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FetchError.badResponse }
        return json
    }
}

/// Like the desktop app: the name Claude calls you, else the first name.
func displayName(_ display: String?, full: String?) -> String? {
    let display = display?.trimmingCharacters(in: .whitespaces)
    return display?.isEmpty == false ? display : full?.split(separator: " ").first.map(String.init)
}
