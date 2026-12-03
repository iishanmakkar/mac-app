import CryptoKit
import Foundation

let key = Curve25519.Signing.PrivateKey()
let other = Curve25519.Signing.PrivateKey()
let publicKey = key.publicKey.rawRepresentation
let now = Date()
func code(_ license: DirectLicense, key: Curve25519.Signing.PrivateKey) throws -> String {
    let payload = try JSONEncoder().encode(license)
    return payload.base64EncodedString() + "." + (try key.signature(for:payload)).base64EncodedString()
}
let lifetime = DirectLicense(product:DirectLicense.product,id:UUID(),expiresAt:nil)
let active = try code(lifetime,key:key)
precondition(DirectLicense.verified(active,publicKey:publicKey,now:now)?.id == lifetime.id)
precondition(DirectLicense.verified(active,publicKey:other.publicKey.rawRepresentation,now:now) == nil)
precondition(DirectLicense.verified(active + ".tampered",publicKey:publicKey,now:now) == nil)
let expired = try code(.init(product:DirectLicense.product,id:UUID(),expiresAt:now.addingTimeInterval(-1)),key:key)
precondition(DirectLicense.verified(expired,publicKey:publicKey,now:now) == nil)
let wrongProduct = try code(.init(product:"other",id:UUID(),expiresAt:nil),key:key)
precondition(DirectLicense.verified(wrongProduct,publicKey:publicKey,now:now) == nil)
print("PASS: valid, expired, wrong-product, wrong-key, and tampered license cases")

if CommandLine.arguments.count == 2 {
    let embedded = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
    guard let issued = readLine(),
          DirectLicense.verified(issued,publicKey:embedded,now:Date()) != nil else {
        fatalError("Issued license did not validate against the bundled key")
    }
    print("PASS: issuer-generated license validated against the bundled release key")
}
