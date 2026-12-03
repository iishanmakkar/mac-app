import Foundation
import CryptoKit

struct DirectLicense: Codable {
    static let product = "pacekiln.pro"
    let product: String
    let id: UUID
    let expiresAt: Date?

    static func verified(_ code: String, publicKey: Data, now: Date = Date()) -> DirectLicense? {
        guard code.utf8.count <= 4096 else { return nil }
        let parts = code.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:".",omittingEmptySubsequences:false)
        guard parts.count == 2,
              let payload = Data(base64Encoded:String(parts[0])), let signature = Data(base64Encoded:String(parts[1])),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation:publicKey),
              key.isValidSignature(signature,for:payload),
              let license = try? JSONDecoder().decode(DirectLicense.self,from:payload),
              license.product == Self.product,
              license.expiresAt.map({ $0 > now }) ?? true else { return nil }
        return license
    }
}
