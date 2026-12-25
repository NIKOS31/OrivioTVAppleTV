import Foundation

/// Account server of this installation, if it has one.
///
/// The public source and the CI package name no server. The owner's own base is
/// added to the package on their computer, as `NTVBase.json`, just before it is
/// signed; without that file nTV stays local. The key is Supabase's *publishable*
/// one: it only opens what Row Level Security allows a signed-in user.
enum OrivioConfig {
    struct Base: Decodable, Equatable {
        let url: String
        let key: String

        /// Nil unless this is an https host with a client key: a server key
        /// inside an app would hand the whole base to whoever reads the package.
        static func parse(_ data: Data?) -> Base? {
            guard let data, let base = try? JSONDecoder().decode(Base.self, from: data),
                  let url = URL(string: base.url), NTVAuthenticatedSession.permits(url),
                  url.query == nil, url.fragment == nil, ["", "/"].contains(url.path),
                  isClientKey(base.key) else { return nil }
            return base
        }

        private static func isClientKey(_ key: String) -> Bool {
            if key.hasPrefix("sb_publishable_") { return true }
            let parts = key.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return false }
            var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            body += String(repeating: "=", count: (4 - body.count % 4) % 4)
            guard let data = Data(base64Encoded: body),
                  let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return claims["role"] as? String == "anon"
        }
    }

    private static let base = Base.parse(
        Bundle.main.url(forResource: "NTVBase", withExtension: "json").flatMap { try? Data(contentsOf: $0) })

    static var supabaseURL: String { base?.url ?? "" }
    static var anonKey: String { base?.key ?? "" }

    /// Second address tried when the first one fails; a personal base has none.
    static let supabaseFallbackURL = ""

    /// Web page behind the QR sign-in. A personal base has none: sign-in is by e-mail.
    static let tvLoginWebBaseURL = ""

    /// Public folder of server-hosted avatars; nTV draws its own portraits.
    static let avatarPublicBaseURL = ""

    static var isConfigured: Bool { base != nil }
    static var offersQRLogin: Bool { isConfigured && !tvLoginWebBaseURL.isEmpty }
}
