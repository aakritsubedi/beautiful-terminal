import Foundation
import Security
import CommonCrypto
import CryptoKit
import NIOCore
import NIOSSH
import BigInt
import CCitadelBcrypt

// MARK: - RSA user keys with SHA-2 signatures (RFC 8332)
//
// Citadel only signs RSA with SHA-1 ("ssh-rsa"), which OpenSSH ≥ 8.8 rejects. These
// custom key types sign with rsa-sha2-512 / rsa-sha2-256 using the Security framework.
//
// NIOSSH uses a custom key's prefix both as the userauth algorithm name and as the key
// blob's type string. OpenSSH maps "rsa-sha2-256/512" to the RSA key type when parsing
// blobs, so a blob tagged "rsa-sha2-512" is accepted. These types are deliberately *not*
// registered with NIOSSHAlgorithms, so they're never offered as host-key algorithms.

protocol RSASignatureVariant {
    static var name: String { get }
    static var algorithm: SecKeyAlgorithm { get }
}

enum RSASHA512: RSASignatureVariant {
    static let name = "rsa-sha2-512"
    static let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA512
}

enum RSASHA256: RSASignatureVariant {
    static let name = "rsa-sha2-256"
    static let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA256
}

struct RSAKeyError: Error, CustomStringConvertible {
    var description: String
}

final class RSASHA2PublicKey<V: RSASignatureVariant>: NIOSSHPublicKeyProtocol {
    static var publicKeyPrefix: String { V.name }

    let modulus: Data   // big-endian, unsigned
    let exponent: Data

    init(modulus: Data, exponent: Data) {
        self.modulus = modulus
        self.exponent = exponent
    }

    var rawRepresentation: Data {
        var b = ByteBuffer()
        _ = write(to: &b)
        return Data(b.readableBytesView)
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        guard let sig = signature as? RSASHA2Signature<V>,
              let der = try? DER.rsaPublicKey(modulus: modulus, exponent: exponent),
              let key = SecKeyCreateWithData(der as CFData, [
                  kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
              ] as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(key, V.algorithm, Data(data) as CFData, sig.rawRepresentation as CFData, nil)
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        SSHWire.writeMPInt(exponent, to: &buffer) + SSHWire.writeMPInt(modulus, to: &buffer)
    }

    static func read(from buffer: inout ByteBuffer) throws -> Self {
        guard let e = SSHWire.readString(&buffer), let n = SSHWire.readString(&buffer) else {
            throw RSAKeyError(description: "malformed RSA public key")
        }
        return Self(modulus: Data(n.drop { $0 == 0 }), exponent: Data(e.drop { $0 == 0 }))
    }
}

struct RSASHA2Signature<V: RSASignatureVariant>: NIOSSHSignatureProtocol {
    static var signaturePrefix: String { V.name }
    var rawRepresentation: Data

    func write(to buffer: inout ByteBuffer) -> Int {
        SSHWire.writeString(rawRepresentation, to: &buffer)
    }

    static func read(from buffer: inout ByteBuffer) throws -> Self {
        guard let s = SSHWire.readString(&buffer) else { throw RSAKeyError(description: "malformed signature") }
        return Self(rawRepresentation: s)
    }
}

final class RSASHA2PrivateKey<V: RSASignatureVariant>: NIOSSHPrivateKeyProtocol {
    static var keyPrefix: String { V.name }

    private let secKey: SecKey
    private let pub: RSASHA2PublicKey<V>

    init(_ key: ParsedRSAKey) {
        self.secKey = key.secKey
        self.pub = RSASHA2PublicKey(modulus: key.modulus, exponent: key.exponent)
    }

    var publicKey: NIOSSHPublicKeyProtocol { pub }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(secKey, V.algorithm, Data(data) as CFData, &error) as Data? else {
            throw error?.takeRetainedValue() ?? RSAKeyError(description: "RSA signing failed")
        }
        return RSASHA2Signature<V>(rawRepresentation: sig)
    }
}

/// Offers the key as rsa-sha2-512 first, then rsa-sha2-256.
final class RSAUserAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private var offers: [NIOSSHPrivateKey]

    init(username: String, key: ParsedRSAKey) {
        self.username = username
        self.offers = [
            NIOSSHPrivateKey(custom: RSASHA2PrivateKey<RSASHA512>(key)),
            NIOSSHPrivateKey(custom: RSASHA2PrivateKey<RSASHA256>(key)),
        ]
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard availableMethods.contains(.publicKey), !offers.isEmpty else {
            nextChallengePromise.succeed(nil)
            return
        }
        let key = offers.removeFirst()
        nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

// MARK: - Parsing

struct ParsedRSAKey {
    var secKey: SecKey
    var modulus: Data
    var exponent: Data
}

enum RSAKeyLoader {
    enum Failure: Error, Equatable {
        case passphraseRequired
        case wrongPassphrase
        case unsupported(String)
    }

    static func isRSA(_ text: String) -> Bool {
        if text.contains("BEGIN RSA PRIVATE KEY") { return true }
        if text.contains("BEGIN OPENSSH PRIVATE KEY") {
            return (try? openSSHKeyType(text)) == "ssh-rsa"
        }
        if text.contains("BEGIN PRIVATE KEY"), let der = try? pemBody(text, label: "PRIVATE KEY").data {
            return (try? DER.unwrapPKCS8RSA(der)) != nil
        }
        // Encrypted PKCS#8 hides the algorithm; ECDSA/ed25519 keys are never stored this way by ssh-keygen.
        return text.contains("BEGIN ENCRYPTED PRIVATE KEY")
    }

    static func load(_ text: String, passphrase: String?) throws -> ParsedRSAKey {
        if text.contains("BEGIN RSA PRIVATE KEY") {
            let pem = try pemBody(text, label: "RSA PRIVATE KEY")
            let der = try decryptLegacyPEM(pem, passphrase: passphrase)
            return try fromPKCS1(der, encrypted: pem.dekInfo != nil)
        }
        if text.contains("BEGIN PRIVATE KEY") {
            let der = try DER.unwrapPKCS8RSA(pemBody(text, label: "PRIVATE KEY").data)
            return try fromPKCS1(der, encrypted: false)
        }
        if text.contains("BEGIN ENCRYPTED PRIVATE KEY") {
            guard let passphrase, !passphrase.isEmpty else { throw Failure.passphraseRequired }
            let info = try decryptPBES2(pemBody(text, label: "ENCRYPTED PRIVATE KEY").data, passphrase: passphrase)
            guard let der = try? DER.unwrapPKCS8RSA(info) else { throw Failure.wrongPassphrase }
            return try fromPKCS1(der, encrypted: true)
        }
        if text.contains("BEGIN OPENSSH PRIVATE KEY") {
            return try fromPKCS1(openSSHToPKCS1(text, passphrase: passphrase), encrypted: false)
        }
        throw Failure.unsupported("Unrecognised RSA key format")
    }

    static func fromPKCS1(_ der: Data, encrypted: Bool) throws -> ParsedRSAKey {
        guard let ints = try? DER.sequenceOfIntegers(der), ints.count >= 9 else {
            throw encrypted ? Failure.wrongPassphrase : Failure.unsupported("Malformed RSA key")
        }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, [
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ] as CFDictionary, &error) else {
            throw encrypted ? Failure.wrongPassphrase : Failure.unsupported("The Security framework rejected this RSA key")
        }
        return ParsedRSAKey(secKey: key, modulus: ints[1], exponent: ints[2])
    }

    // MARK: PEM

    struct PEM {
        var data: Data
        var dekInfo: (cipher: String, iv: Data)?
    }

    static func pemBody(_ text: String, label: String) throws -> PEM {
        guard let start = text.range(of: "-----BEGIN \(label)-----"),
              let end = text.range(of: "-----END \(label)-----", range: start.upperBound..<text.endIndex) else {
            throw Failure.unsupported("Malformed PEM")
        }
        var dek: (String, Data)?
        var base64 = ""
        for line in text[start.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("DEK-Info:") {
                let parts = l.dropFirst(9).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let iv = Data(hex: parts[1]) { dek = (parts[0].uppercased(), iv) }
            } else if !l.contains(":") {
                base64 += l
            }
        }
        guard let data = Data(base64Encoded: base64) else { throw Failure.unsupported("Malformed PEM base64") }
        return PEM(data: data, dekInfo: dek)
    }

    /// OpenSSL "traditional" PEM encryption: key = EVP_BytesToKey(MD5, salt = IV[0..<8]).
    static func decryptLegacyPEM(_ pem: PEM, passphrase: String?) throws -> Data {
        guard let (cipher, iv) = pem.dekInfo else { return pem.data }
        guard let passphrase, !passphrase.isEmpty else { throw Failure.passphraseRequired }
        let (alg, keyLength, blockSize): (CCAlgorithm, Int, Int)
        switch cipher {
        case "AES-128-CBC": (alg, keyLength, blockSize) = (CCAlgorithm(kCCAlgorithmAES), 16, 16)
        case "AES-192-CBC": (alg, keyLength, blockSize) = (CCAlgorithm(kCCAlgorithmAES), 24, 16)
        case "AES-256-CBC": (alg, keyLength, blockSize) = (CCAlgorithm(kCCAlgorithmAES), 32, 16)
        case "DES-EDE3-CBC": (alg, keyLength, blockSize) = (CCAlgorithm(kCCAlgorithm3DES), 24, 8)
        default: throw Failure.unsupported("PEM cipher \(cipher)")
        }
        guard iv.count == blockSize else { throw Failure.unsupported("Bad PEM IV") }
        let key = evpBytesToKey(password: Data(passphrase.utf8), salt: iv.prefix(8), length: keyLength)
        guard let plain = crypt(CCOperation(kCCDecrypt), alg, CCOptions(kCCOptionPKCS7Padding), key: key, iv: iv, data: pem.data) else {
            throw Failure.wrongPassphrase
        }
        return plain
    }

    /// PKCS#8 EncryptedPrivateKeyInfo with PBES2 (PBKDF2 + AES/3DES-CBC), as written by OpenSSL 3.
    static func decryptPBES2(_ der: Data, passphrase: String) throws -> Data {
        let oidPBES2 = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D])
        let oidPBKDF2 = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0C])
        func child(_ d: Data, _ index: inout Int, tag: UInt8) throws -> Data {
            let (t, v) = try DER.read(d, at: &index)
            guard t == tag else { throw Failure.unsupported("Unsupported encrypted PKCS#8 key") }
            return v
        }
        do {
            var i = 0
            let top = try child(der, &i, tag: 0x30)
            var a = 0
            let algId = try child(top, &a, tag: 0x30)
            let encrypted = try child(top, &a, tag: 0x04)
            var b = 0
            guard try child(algId, &b, tag: 0x06) == oidPBES2 else { throw Failure.unsupported("Only PBES2-encrypted PKCS#8 keys are supported") }
            let params = try child(algId, &b, tag: 0x30)
            var c = 0
            let kdf = try child(params, &c, tag: 0x30)
            let scheme = try child(params, &c, tag: 0x30)

            var k = 0
            guard try child(kdf, &k, tag: 0x06) == oidPBKDF2 else { throw Failure.unsupported("Only PBKDF2 is supported") }
            let kdfParams = try child(kdf, &k, tag: 0x30)
            var m = 0
            let salt = try child(kdfParams, &m, tag: 0x04)
            let iterations = try child(kdfParams, &m, tag: 0x02).reduce(0) { ($0 << 8) | Int($1) }
            var prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
            while m < kdfParams.count {
                let (t, v) = try DER.read(kdfParams, at: &m)
                if t == 0x30 { // prf AlgorithmIdentifier: hmacWithSHA1/224/256/384/512 = 1.2.840.113549.2.{7,8,9,10,11}
                    var n = 0
                    let oid = try child(v, &n, tag: 0x06)
                    switch oid.last {
                    case 0x08: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA224)
                    case 0x09: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)
                    case 0x0A: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA384)
                    case 0x0B: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)
                    default: break
                    }
                }
            }

            var e = 0
            let cipherOID = try child(scheme, &e, tag: 0x06)
            let iv = try child(scheme, &e, tag: 0x04)
            let aesPrefix = Data([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01])
            let des3OID = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x03, 0x07])
            let (alg, keyLength): (CCAlgorithm, Int)
            if cipherOID == des3OID {
                (alg, keyLength) = (CCAlgorithm(kCCAlgorithm3DES), 24)
            } else if cipherOID.count == 9, cipherOID.prefix(8) == aesPrefix {
                switch cipherOID.last {
                case 0x02: (alg, keyLength) = (CCAlgorithm(kCCAlgorithmAES), 16)
                case 0x16: (alg, keyLength) = (CCAlgorithm(kCCAlgorithmAES), 24)
                case 0x2A: (alg, keyLength) = (CCAlgorithm(kCCAlgorithmAES), 32)
                default: throw Failure.unsupported("Unsupported PKCS#8 cipher")
                }
            } else {
                throw Failure.unsupported("Unsupported PKCS#8 cipher")
            }

            var key = [UInt8](repeating: 0, count: keyLength)
            let pass = Array(passphrase.utf8)
            let status = salt.withUnsafeBytes { sp in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passphrase, pass.count,
                                     sp.bindMemory(to: UInt8.self).baseAddress, salt.count, prf, UInt32(iterations), &key, keyLength)
            }
            guard status == kCCSuccess else { throw Failure.unsupported("PBKDF2 failed") }
            guard let plain = crypt(CCOperation(kCCDecrypt), alg, CCOptions(kCCOptionPKCS7Padding), key: Data(key), iv: iv, data: encrypted) else {
                throw Failure.wrongPassphrase
            }
            return plain
        } catch is DER.Malformed {
            throw Failure.unsupported("Malformed encrypted PKCS#8 key")
        }
    }

    static func evpBytesToKey(password: Data, salt: Data, length: Int) -> Data {
        var out = Data()
        var previous = Data()
        while out.count < length {
            // MD5 is mandated by the legacy format; it only derives the file-encryption key.
            previous = Data(CryptoKit.Insecure.MD5.hash(data: previous + password + salt))
            out += previous
        }
        return out.prefix(length)
    }

    static func crypt(_ op: CCOperation, _ alg: CCAlgorithm, _ options: CCOptions, key: Data, iv: Data, data: Data) -> Data? {
        var out = Data(count: data.count + 32)
        var moved = 0
        let outCapacity = out.count
        let status = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { d in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { v in
                        CCCrypt(op, alg, options, k.baseAddress, key.count, v.baseAddress,
                                d.baseAddress, data.count, o.baseAddress, outCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return out.prefix(moved)
    }

    // MARK: OpenSSH format

    private static let openSSHMagic = Data("openssh-key-v1\0".utf8)

    private static func openSSHBlob(_ text: String) throws -> ByteBuffer {
        let data = try pemBody(text, label: "OPENSSH PRIVATE KEY").data
        guard data.starts(with: openSSHMagic) else { throw Failure.unsupported("Not an OpenSSH key") }
        return ByteBuffer(bytes: data.dropFirst(openSSHMagic.count))
    }

    static func openSSHKeyType(_ text: String) throws -> String {
        var buf = try openSSHBlob(text)
        // cipher, kdf, kdfoptions, nkeys, public key blob → its first string is the key type
        guard SSHWire.readString(&buf) != nil, SSHWire.readString(&buf) != nil, SSHWire.readString(&buf) != nil,
              buf.readInteger(as: UInt32.self) != nil, var pub = SSHWire.readString(&buf).map({ ByteBuffer(bytes: $0) }),
              let type = SSHWire.readString(&pub) else { throw Failure.unsupported("Malformed OpenSSH key") }
        return String(decoding: type, as: UTF8.self)
    }

    static func openSSHToPKCS1(_ text: String, passphrase: String?) throws -> Data {
        var buf = try openSSHBlob(text)
        guard let cipherRaw = SSHWire.readString(&buf), let kdfRaw = SSHWire.readString(&buf),
              let kdfOptions = SSHWire.readString(&buf), let nkeys = buf.readInteger(as: UInt32.self), nkeys == 1,
              SSHWire.readString(&buf) != nil, let encryptedPrivate = SSHWire.readString(&buf) else {
            throw Failure.unsupported("Malformed OpenSSH key")
        }
        let cipher = String(decoding: cipherRaw, as: UTF8.self)
        let kdf = String(decoding: kdfRaw, as: UTF8.self)
        var privateSection = encryptedPrivate
        if cipher != "none" {
            guard kdf == "bcrypt" else { throw Failure.unsupported("KDF \(kdf)") }
            guard let passphrase, !passphrase.isEmpty else { throw Failure.passphraseRequired }
            privateSection = try decryptOpenSSH(privateSection, cipher: cipher, kdfOptions: kdfOptions, passphrase: passphrase)
        }
        var p = ByteBuffer(bytes: privateSection)
        guard let check1 = p.readInteger(as: UInt32.self), let check2 = p.readInteger(as: UInt32.self) else {
            throw Failure.unsupported("Malformed OpenSSH key")
        }
        guard check1 == check2 else { throw cipher == "none" ? Failure.unsupported("Corrupt key") : Failure.wrongPassphrase }
        guard let type = SSHWire.readString(&p), String(decoding: type, as: UTF8.self) == "ssh-rsa",
              let n = SSHWire.readString(&p), let e = SSHWire.readString(&p), let d = SSHWire.readString(&p),
              let iqmp = SSHWire.readString(&p), let pp = SSHWire.readString(&p), let q = SSHWire.readString(&p) else {
            throw Failure.unsupported("Malformed RSA key")
        }
        let dBig = BigUInt(d), pBig = BigUInt(pp), qBig = BigUInt(q)
        let dp = dBig % (pBig - 1), dq = dBig % (qBig - 1)
        return DER.rsaPrivateKey([n, e, d, pp, q, dp.serialize(), dq.serialize(), iqmp])
    }

    private static let installSHA512: Void = {
        citadel_set_crypto_hash_sha512 { out, input, length in
            _ = CC_SHA512(input, CC_LONG(length), out)
        }
    }()

    static func decryptOpenSSH(_ data: Data, cipher: String, kdfOptions: Data, passphrase: String) throws -> Data {
        let (keyLength, ivLength, mode): (Int, Int, CCMode)
        switch cipher {
        case "aes256-ctr": (keyLength, ivLength, mode) = (32, 16, CCMode(kCCModeCTR))
        case "aes192-ctr": (keyLength, ivLength, mode) = (24, 16, CCMode(kCCModeCTR))
        case "aes128-ctr": (keyLength, ivLength, mode) = (16, 16, CCMode(kCCModeCTR))
        case "aes256-cbc": (keyLength, ivLength, mode) = (32, 16, CCMode(kCCModeCBC))
        case "aes128-cbc": (keyLength, ivLength, mode) = (16, 16, CCMode(kCCModeCBC))
        default: throw Failure.unsupported("Key cipher \(cipher)")
        }
        var opts = ByteBuffer(bytes: kdfOptions)
        guard let salt = SSHWire.readString(&opts), let rounds = opts.readInteger(as: UInt32.self) else {
            throw Failure.unsupported("Malformed KDF options")
        }
        _ = installSHA512
        var derived = [UInt8](repeating: 0, count: keyLength + ivLength)
        let pass = Array(passphrase.utf8)
        let saltBytes = Array(salt)
        guard citadel_bcrypt_pbkdf(pass, pass.count, saltBytes, saltBytes.count, &derived, derived.count, rounds) == 0 else {
            throw Failure.unsupported("bcrypt KDF failed")
        }
        let key = Data(derived[..<keyLength]), iv = Data(derived[keyLength...])

        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { k in
            iv.withUnsafeBytes { v in
                CCCryptorCreateWithMode(CCOperation(kCCDecrypt), mode, CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                                        v.baseAddress, k.baseAddress, key.count, nil, 0, 0,
                                        mode == CCMode(kCCModeCTR) ? CCModeOptions(kCCModeOptionCTR_BE) : 0, &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor else { throw Failure.unsupported("Cipher setup failed") }
        defer { CCCryptorRelease(cryptor) }
        var out = Data(count: data.count)
        var moved = 0
        let status = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { d in CCCryptorUpdate(cryptor, d.baseAddress, data.count, o.baseAddress, data.count, &moved) }
        }
        guard status == kCCSuccess else { throw Failure.wrongPassphrase }
        return out.prefix(moved)
    }
}

// MARK: - Wire + DER helpers

enum SSHWire {
    static func readString(_ buf: inout ByteBuffer) -> Data? {
        guard let len = buf.readInteger(as: UInt32.self), let bytes = buf.readBytes(length: Int(len)) else { return nil }
        return Data(bytes)
    }

    @discardableResult
    static func writeString(_ data: Data, to buf: inout ByteBuffer) -> Int {
        buf.writeInteger(UInt32(data.count)) + buf.writeBytes(data)
    }

    /// SSH mpint: minimal big-endian two's complement (leading 0x00 if the high bit is set).
    @discardableResult
    static func writeMPInt(_ unsigned: Data, to buf: inout ByteBuffer) -> Int {
        var bytes = Data(unsigned.drop { $0 == 0 })
        if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
        return writeString(bytes, to: &buf)
    }
}

enum DER {
    struct Malformed: Error {}

    /// Reads one TLV, returning (tag, contents) and advancing `index`.
    static func read(_ d: Data, at index: inout Int) throws -> (UInt8, Data) {
        guard index + 2 <= d.count else { throw Malformed() }
        let tag = d[d.startIndex + index]
        var len = Int(d[d.startIndex + index + 1])
        index += 2
        if len & 0x80 != 0 {
            let count = len & 0x7F
            guard count > 0, count <= 4, index + count <= d.count else { throw Malformed() }
            len = 0
            for i in 0..<count { len = (len << 8) | Int(d[d.startIndex + index + i]) }
            index += count
        }
        guard index + len <= d.count else { throw Malformed() }
        let body = d.subdata(in: (d.startIndex + index)..<(d.startIndex + index + len))
        index += len
        return (tag, body)
    }

    /// Unsigned big-endian integers of a top-level SEQUENCE (PKCS#1 RSAPrivateKey).
    static func sequenceOfIntegers(_ d: Data) throws -> [Data] {
        var i = 0
        let (tag, seq) = try read(d, at: &i)
        guard tag == 0x30 else { throw Malformed() }
        var j = 0
        var out: [Data] = []
        while j < seq.count {
            let (t, v) = try read(seq, at: &j)
            guard t == 0x02 else { throw Malformed() }
            out.append(Data(v.drop { $0 == 0 }))
        }
        return out
    }

    /// PKCS#8 PrivateKeyInfo → inner PKCS#1 key, if the algorithm is rsaEncryption.
    static func unwrapPKCS8RSA(_ d: Data) throws -> Data {
        var i = 0
        let (tag, seq) = try read(d, at: &i)
        guard tag == 0x30 else { throw Malformed() }
        var j = 0
        _ = try read(seq, at: &j)                       // version
        let (algTag, alg) = try read(seq, at: &j)       // AlgorithmIdentifier
        guard algTag == 0x30 else { throw Malformed() }
        var k = 0
        let (oidTag, oid) = try read(alg, at: &k)
        let rsaOID = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01])
        guard oidTag == 0x06, oid == rsaOID else { throw Malformed() }
        let (octTag, inner) = try read(seq, at: &j)
        guard octTag == 0x04 else { throw Malformed() }
        return inner
    }

    static func length(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func integer(_ unsigned: Data) -> Data {
        var v = Data(unsigned.drop { $0 == 0 })
        if v.isEmpty { v = Data([0]) }
        if v.first! & 0x80 != 0 { v.insert(0, at: 0) }
        return Data([0x02]) + length(v.count) + v
    }

    static func sequence(_ parts: [Data]) -> Data {
        let body = parts.reduce(Data(), +)
        return Data([0x30]) + length(body.count) + body
    }

    /// PKCS#1 RSAPrivateKey from n, e, d, p, q, dp, dq, qinv.
    static func rsaPrivateKey(_ components: [Data]) -> Data {
        sequence([integer(Data([0]))] + components.map(integer))
    }

    static func rsaPublicKey(modulus: Data, exponent: Data) throws -> Data {
        sequence([integer(modulus), integer(exponent)])
    }
}

extension Data {
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        self.init(bytes)
    }
}
