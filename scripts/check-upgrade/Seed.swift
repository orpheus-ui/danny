import CryptoKit
import Foundation

// Disposable seed supplied only to the test runner by an anonymous pipe.
guard isatty(STDOUT_FILENO) == 0 else { exit(1) }
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString())
print(key.publicKey.rawRepresentation.base64EncodedString())
