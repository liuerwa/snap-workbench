import CryptoKit
import Foundation

// The only printed value is the public key. Never print or pass the private seed as an argument.
let args = CommandLine.arguments
func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }
guard args.count == 3, ["--create-if-missing", "--public-key"].contains(args[1]) else { fail("Usage: update-signing-key.swift --create-if-missing|--public-key KEY_FILE") }
let url = URL(fileURLWithPath: args[2])
let key: Curve25519.Signing.PrivateKey
if FileManager.default.fileExists(atPath: url.path) {
    guard let data = Data(base64Encoded: try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)), data.count == 32 else { fail("Expected a base64 encoded 32-byte Ed25519 seed") }
    key = try Curve25519.Signing.PrivateKey(rawRepresentation: data)
} else if args[1] == "--create-if-missing" {
    key = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Data((key.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: url, options: .withoutOverwriting)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
} else { fail("Signing key is missing") }
print(key.publicKey.rawRepresentation.base64EncodedString())
