// Verify Sparkle's two Ed25519 signatures without consulting the signing Keychain.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 6, let bytes = Data(base64Encoded: arguments[1]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes)
else {
    print("Expected a public key and two file/signature pairs")
    exit(1)
}

for index in [2, 4] {
    let path = URL(fileURLWithPath: arguments[index])
    guard let data = try? Data(contentsOf: path, options: .mappedIfSafe),
          let signature = Data(base64Encoded: arguments[index + 1]),
          key.isValidSignature(signature, for: data)
    else {
        print(index == 2 ? "Invalid Ed25519 signature for release ZIP" : "Invalid Ed25519 signature for appcast")
        exit(1)
    }
}
