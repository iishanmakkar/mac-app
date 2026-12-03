import CryptoKit
import Foundation

struct License: Encodable {
    let product = "pacekiln.pro"
    let id = UUID()
    let expiresAt: Date?
}

let args = CommandLine.arguments
let usage = "Usage: swift Scripts/license.swift keygen <private-key-file> | issue <private-key-file> [days]"
guard args.count == 3 || (args.count == 4 && args[1] == "issue") else {
    print(usage)
    exit(2)
}
let path = URL(fileURLWithPath:args[2])
switch args[1] {
case "keygen":
    umask(0o077)
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to:path,options:.withoutOverwriting)
    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "issue":
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation:Data(contentsOf:path))
    var expiration: Date?
    if args.count == 4 {
        guard let days = Int(args[3]), (1...36500).contains(days) else { print(usage); exit(2) }
        expiration = Date().addingTimeInterval(Double(days) * 86400)
    }
    let payload = try JSONEncoder().encode(License(expiresAt:expiration))
    let signature = try key.signature(for:payload)
    print(payload.base64EncodedString() + "." + signature.base64EncodedString())
default:
    print(usage)
    exit(2)
}
