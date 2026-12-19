import AppKit
import Security
import FlexDropKit

/// "Sign in with Google" for FlexDrop. A signed-in upload may be up to 500 MB (guests: 200 MB cloud).
///
/// Flow: D-Tools opens https://d-tools.deweysworld.app/signin?state=…, Google sign-in happens in the
/// browser, and the page hands a Firebase refresh token back through dtools://auth?state=…#rt=….
/// The refresh token lives in the Keychain; short-lived ID tokens are minted on demand.
final class FlexAccount: ObservableObject {
    static let shared = FlexAccount()

    static let apiKey = "AIzaSyCkkS7Ma4VpRe9O0rQsu_XmRyF2nkKlBkc"   // FlexDrop's public Firebase web key
    private static let service = "world.dewey.dtools.flexdrop-account"

    @Published private(set) var email: String?
    @Published private(set) var name: String?
    @Published private(set) var waiting = false
    @Published private(set) var problem: String?

    var signedIn: Bool { email != nil && refreshToken != nil }

    private var pendingState: String?
    private var idToken: String?
    private var idTokenExpiry = Date.distantPast
    private(set) var uid: String?

    private init() {
        email = UserDefaults.standard.string(forKey: "flexAccountEmail")
        name = UserDefaults.standard.string(forKey: "flexAccountName")
        uid = UserDefaults.standard.string(forKey: "flexAccountUid")
        if refreshToken == nil { email = nil }
        FlexDropAPI.authToken = { await FlexAccount.shared.currentIdToken() }
    }

    // MARK: Sign in / out

    func signIn() {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        let state = String((0..<32).map { _ in chars.randomElement()! })
        pendingState = state
        problem = nil
        waiting = true
        if let url = URL(string: "https://d-tools.deweysworld.app/signin?state=\(state)") {
            NSWorkspace.shared.open(url)
        }
        // Stop showing "waiting" if the user gives up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            if self?.pendingState == state { self?.waiting = false; self?.pendingState = nil }
        }
    }

    func signOut() {
        // Leave the account's device list first (needs a token), then forget the sign-in.
        Task { @MainActor in
            await AccountDevices.shared.leave()
            self.finishSignOut()
        }
    }

    private func finishSignOut() {
        deleteRefreshToken()
        idToken = nil
        idTokenExpiry = .distantPast
        email = nil; name = nil; uid = nil
        for k in ["flexAccountEmail", "flexAccountName", "flexAccountUid"] { UserDefaults.standard.removeObject(forKey: k) }
        HUD.shared.show("Signed out of FlexDrop", symbol: "person.crop.circle.badge.minus")
        PhoneAnywhere.shared.reconnect()          // back to a guest stream
        Task { @MainActor in AccountDevices.shared.refresh() }
    }

    /// Handles dtools://auth?state=…#rt=…&email=…&name=…
    func handle(_ url: URL) {
        guard url.scheme == "dtools", url.host == "auth" else { return }
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
        guard let state, state == pendingState else {
            problem = "That sign-in link wasn’t started from this Mac. Try again."
            return
        }
        pendingState = nil
        waiting = false
        var f = URLComponents()
        f.query = url.fragment
        let items = f.queryItems ?? []
        func v(_ k: String) -> String? { items.first { $0.name == k }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let rt = v("rt") else { problem = "Sign-in didn’t finish. Try again."; return }
        saveRefreshToken(rt)
        email = v("email") ?? "Google account"
        name = v("name")
        UserDefaults.standard.set(email, forKey: "flexAccountEmail")
        UserDefaults.standard.set(name, forKey: "flexAccountName")
        Task {
            let ok = await currentIdToken() != nil
            await MainActor.run {
                if ok {
                    HUD.shared.show("Signed in · FlexDrop files up to 500 MB", symbol: "person.crop.circle.badge.checkmark", duration: 2.5)
                    AccountDevices.shared.refresh()
                } else {
                    self.problem = "Signed in, but FlexDrop didn’t accept the token. Try again."
                    self.finishSignOut()
                }
            }
        }
    }

    // MARK: Tokens

    /// A fresh Firebase ID token (cached until 5 minutes before expiry), or nil if signed out.
    func currentIdToken() async -> String? {
        if let t = idToken, Date() < idTokenExpiry { return t }
        guard let rt = refreshToken else { return nil }
        var req = URLRequest(url: URL(string: "https://securetoken.googleapis.com/v1/token?key=\(Self.apiKey)")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("https://drop.deweysworld.app/", forHTTPHeaderField: "Referer")
        var body = URLComponents()
        body.queryItems = [.init(name: "grant_type", value: "refresh_token"), .init(name: "refresh_token", value: rt)]
        req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return nil }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if status == 400, let err = (j["error"] as? [String: Any])?["message"] as? String,
           ["TOKEN_EXPIRED", "USER_DISABLED", "USER_NOT_FOUND", "INVALID_REFRESH_TOKEN"].contains(err) {
            await MainActor.run { self.finishSignOut(); self.problem = "Your FlexDrop sign-in expired. Sign in again." }
            return nil
        }
        guard let token = j["id_token"] as? String else { return nil }
        let expires = Double(j["expires_in"] as? String ?? "3600") ?? 3600
        if let newRT = j["refresh_token"] as? String, newRT != rt { saveRefreshToken(newRT) }
        if let u = j["user_id"] as? String {
            uid = u
            UserDefaults.standard.set(u, forKey: "flexAccountUid")
        }
        idToken = token
        idTokenExpiry = Date().addingTimeInterval(expires - 300)
        return token
    }

    // MARK: Keychain

    private var refreshToken: String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private func saveRefreshToken(_ t: String) {
        deleteRefreshToken()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                kSecAttrAccount as String: "refresh-token", kSecValueData as String: Data(t.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }

    private func deleteRefreshToken() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service]
        SecItemDelete(q as CFDictionary)
    }
}
