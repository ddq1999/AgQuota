import CryptoKit
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers

struct BackupAccountItem: Codable {
    let record: AccountRecord
    let credential: StoredCredential
}

struct BackupPayload: Codable {
    let version: Int
    let exportedAt: Date
    let clientSecret: String
    let accounts: [BackupAccountItem]
}

private struct EncryptedBackupEnvelope: Codable {
    let v: Int
    let iter: Int
    let salt: String
    let box: String
}

enum BackupError: LocalizedError {
    case emptyPassword
    case invalidFormat
    case wrongPasswordOrCorrupted

    var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "请先设置或输入备份口令"
        case .invalidFormat:
            return "备份内容格式无效（不是 AgQuota 加密备份）"
        case .wrongPasswordOrCorrupted:
            return "解密失败：口令错误或备份内容已损坏"
        }
    }
}

enum BackupCrypto {
    static let prefix = "AGQUOTA-BACKUP-V1:"
    private static let defaultIterations = 60_000

    static func encrypt(payload: BackupPayload, password: String) throws -> String {
        let pwd = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pwd.isEmpty else { throw BackupError.emptyPassword }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(payload)

        var saltBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
        let salt = Data(saltBytes)

        let key = deriveKey(password: pwd, salt: salt, iterations: defaultIterations)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw BackupError.wrongPasswordOrCorrupted
        }

        let env = EncryptedBackupEnvelope(
            v: 1,
            iter: defaultIterations,
            salt: salt.base64EncodedString(),
            box: combined.base64EncodedString()
        )
        let envData = try JSONEncoder().encode(env)
        return prefix + envData.base64EncodedString()
    }

    static func decrypt(text: String, password: String) throws -> BackupPayload {
        let pwd = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pwd.isEmpty else { throw BackupError.emptyPassword }

        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.hasPrefix(prefix) else {
            throw BackupError.invalidFormat
        }
        let b64 = String(cleaned.dropFirst(prefix.count))
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard let envData = Data(base64Encoded: b64),
              let env = try? JSONDecoder().decode(EncryptedBackupEnvelope.self, from: envData),
              env.v == 1,
              env.iter >= 1000 && env.iter <= 500_000,
              let salt = Data(base64Encoded: env.salt),
              let combined = Data(base64Encoded: env.box) else {
            throw BackupError.invalidFormat
        }

        let key = deriveKey(password: pwd, salt: salt, iterations: env.iter)
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(sealedBox, using: key)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(BackupPayload.self, from: plaintext)
        } catch {
            throw BackupError.wrongPasswordOrCorrupted
        }
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) -> SymmetricKey {
        let key = SymmetricKey(data: Data(password.utf8))
        var blockInput = salt
        blockInput.append(contentsOf: [0, 0, 0, 1])
        var u = Data(HMAC<SHA256>.authenticationCode(for: blockInput, using: key))
        var result = u
        if iterations > 1 {
            for _ in 1..<iterations {
                u = Data(HMAC<SHA256>.authenticationCode(for: u, using: key))
                for i in 0..<result.count {
                    result[i] ^= u[i]
                }
            }
        }
        return SymmetricKey(data: result)
    }
}

struct BackupTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let str = String(data: data, encoding: .utf8) {
            self.text = str
        } else {
            self.text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
