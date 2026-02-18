import Foundation
import CryptoKit

struct BinanceSigner {
    func sign(query: String, secret: String) -> String {
        let keyData = Data(secret.utf8)
        let messageData = Data(query.utf8)
        let signature = HMAC<SHA256>.authenticationCode(for: messageData, using: SymmetricKey(data: keyData))
        return signature.map { String(format: "%02x", $0) }.joined()
    }
}
