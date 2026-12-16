// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

// JSON over stdio. No document paths, credential arguments or private-key export.
struct SignRequest: Decodable { let pdf: String; let range: [Int]; let identity: String; let source: String? }
func output(_ object: Any) throws {
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
}
@main enum VIDaaSSignerCommand {
    static func main() {
        do { try run() } catch {
            // Never echo certificate attributes, PDF content or operating-system error details.
            FileHandle.standardError.write(Data("O assinador local não concluiu a operação. Confira o VIDaaS Connect ou a permissão do Keychain; não houve repetição automática.\n".utf8))
            exit(1)
        }
    }
    static func run() throws {
        guard CommandLine.arguments.count == 2 else { throw LocalSignerError.invalidPDF }
        switch CommandLine.arguments[1] {
        case "list", "list-keychain":
            let source: LocalPDFSigner.Source = CommandLine.arguments[1] == "list" ? .vidaas : .keychain
            try output(LocalPDFSigner.identities(from: source).map { ["id": $0.id, "name": $0.name,
                "chain": LocalPDFSigner.chain(of: $0.certificate).map { $0.base64EncodedString() }] })
        case "sign":
            var raw = Data()
            while let chunk = try FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
                guard raw.count + chunk.count <= 36 * 1024 * 1024 else { throw LocalSignerError.invalidPDF }
                raw.append(chunk)
            }
            let request = try JSONDecoder().decode(SignRequest.self, from: raw)
            guard let pdf = Data(base64Encoded: request.pdf) else { throw LocalSignerError.invalidPDF }
            let prepared = try LocalPDFSignaturePreparation(pdf: pdf, byteRange: request.range)
            guard request.source == nil || request.source == "keychain" else { throw LocalSignerError.invalidPDF }
            let source: LocalPDFSigner.Source = request.source == "keychain" ? .keychain : .vidaas
            let identities = try LocalPDFSigner.identities(from: source).filter { $0.id == request.identity }
            guard identities.count == 1 else { throw LocalSignerError.message(source == .vidaas ? "Certificado VIDaaS indisponível." : "Certificado do Keychain indisponível.") }
            let signed = try LocalPDFSigner.sign(prepared, with: identities[0])
            try LocalPDFSigner.verifyPDF(signed, certificate: identities[0].certificate)
            try output(["pdf": signed.base64EncodedString()])
        case "self-test":
            guard LocalPDFSigner.acceptsToken("br.com.valid.vidaas.connect.vidaasConnectToken:synthetic"),
                  !LocalPDFSigner.acceptsToken("other-token"),
                  !LocalPDFSigner.acceptsToken("br.com.valid.vidaas.connect.vidaasConnectToken.other"),
                  LocalPDFSigner.isKeychainKey([:]),
                  !LocalPDFSigner.isKeychainKey([kSecAttrTokenID as String: "com.apple.setoken"]),
                  LocalPDFSigner.chain(of: Data([0x30, 0x00])).isEmpty else { throw LocalSignerError.invalidPDF }
            let prepared = try LocalPDFSignaturePreparation(pdf: Data("PDF<00000000>END".utf8), byteRange: [0, 3, 13, 3])
            let filled = try prepared.inserting(Data([1, 2]))
            guard String(data: filled, encoding: .utf8) == "PDF<01020000>END" else { throw LocalSignerError.invalidPDF }
            try output(["synthetic": true])
        default: throw LocalSignerError.invalidPDF
        }
    }
}
