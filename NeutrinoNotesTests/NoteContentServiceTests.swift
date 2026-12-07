import XCTest
import Sodium
import NeutrinoCrypto
@testable import NeutrinoNotes

/// Tests for NoteContentService's crypto helpers (encrypt/decrypt, seal/unsealDEK,
/// encryptMetadata). These exercise the real XChaCha20-Poly1305 secretstream and
/// crypto_box_seal primitives via libsodium — no network involved — mirroring how
/// KeyImportServiceTests exercises real CryptoKit key pairs.
@MainActor
final class NoteContentServiceTests: XCTestCase {

    private let sodium = Sodium()

    // MARK: - Lifecycle

    override func setUp() {
        super.setUp()
        KeyringTestSupport.clear()
    }

    override func tearDown() {
        super.tearDown()
        KeyringTestSupport.clear()
    }

    // MARK: - Helpers

    /// Installs a real single-version keyring and returns its key pair.
    @discardableResult
    @MainActor
    private func storeRealKeyPair() -> Box.KeyPair {
        KeyringTestSupport.installKeyring()
    }

    // MARK: - encrypt / decrypt round trip

    func test_encryptThenDecrypt_returnsOriginalText() throws {
        let sut = NoteContentService()
        let xcss = sodium.secretStream.xchacha20poly1305
        let dek = xcss.key()

        let encrypted = try sut.encrypt(text: "# Hello\n\nWorld", dek: dek, xcss: xcss)
        let decrypted = try sut.decrypt(data: encrypted, dek: dek)

        XCTAssertEqual(decrypted, "# Hello\n\nWorld")
        // Every save is NEB1, the chunked format every client reads (neutrino#350).
        XCTAssertTrue(encrypted.starts(with: DriveFileCrypto.neb1Magic))
    }

    /// Another client may write the body as NEB1, the chunked format (neutrino#318).
    func test_decrypt_opensANEB1Body() throws {
        let sut = NoteContentService()
        let dek = sodium.secretStream.xchacha20poly1305.key()
        let original = String(repeating: "- a line of a long note\n", count: 600)
        let body = try DriveFileCrypto.encryptNEB1(Data(original.utf8), dek: dek, chunkSize: 4096)
        XCTAssertEqual(try sut.decrypt(data: body, dek: dek), original)

        var damaged = body
        damaged[damaged.count - 1] ^= 1
        XCTAssertThrowsError(try sut.decrypt(data: damaged, dek: dek)) { error in
            guard case NoteContentError.decryptionFailed = error else {
                return XCTFail("Expected decryptionFailed, got \(error)")
            }
        }
    }

    func test_encryptThenDecrypt_emptyString_roundTrips() throws {
        let sut = NoteContentService()
        let xcss = sodium.secretStream.xchacha20poly1305
        let dek = xcss.key()

        let encrypted = try sut.encrypt(text: "", dek: dek, xcss: xcss)
        let decrypted = try sut.decrypt(data: encrypted, dek: dek)

        XCTAssertEqual(decrypted, "")
    }

    func test_decrypt_withWrongDEK_throwsDecryptionFailed() throws {
        let sut = NoteContentService()
        let xcss = sodium.secretStream.xchacha20poly1305
        let dek = xcss.key()
        let wrongDEK = xcss.key()

        let encrypted = try sut.encrypt(text: "secret note body", dek: dek, xcss: xcss)

        XCTAssertThrowsError(try sut.decrypt(data: encrypted, dek: wrongDEK)) { error in
            guard case NoteContentError.decryptionFailed = error else {
                return XCTFail("Expected decryptionFailed, got \(error)")
            }
        }
    }

    func test_decrypt_withTruncatedData_throwsDecryptionFailed() {
        let sut = NoteContentService()
        let xcss = sodium.secretStream.xchacha20poly1305
        let dek = xcss.key()

        XCTAssertThrowsError(try sut.decrypt(data: Data([1, 2, 3]), dek: dek)) { error in
            guard case NoteContentError.decryptionFailed = error else {
                return XCTFail("Expected decryptionFailed, got \(error)")
            }
        }
    }

    // MARK: - Bodies older web saves left behind (issue #7)

    /// Before neutrino#90 the server stored the base64url *text* of a web save's ciphertext.
    func test_decrypt_opensABase64URLWrappedBody() throws {
        let sut = NoteContentService()
        let dek = sodium.secretStream.xchacha20poly1305.key()
        let ciphertext = try DriveFileCrypto.encrypt(Data("# From the web\n".utf8), dek: dek)
        let wrapped = sodium.utils.bin2base64(Bytes(ciphertext), variant: .URLSAFE_NO_PADDING)!

        XCTAssertEqual(try sut.decrypt(data: Data(wrapped.utf8), dek: dek), "# From the web\n")
    }

    /// A key ref over a body nothing ever sealed: shown as it is, and sealed by the next save.
    func test_decrypt_returnsAPlaintextBodyAsItIs() throws {
        let sut = NoteContentService()
        let dek = sodium.secretStream.xchacha20poly1305.key()

        XCTAssertEqual(try sut.decrypt(data: Data("# Old note\n\n- item\tone\r\n".utf8), dek: dek),
                       "# Old note\n\n- item\tone\r\n")
        // Text that happens to be all base64url letters is still just text.
        XCTAssertEqual(try sut.decrypt(data: Data("Groceries".utf8), dek: dek), "Groceries")
    }

    /// Ciphertext another key wrote must still fail, never be shown (and then saved over) as text.
    func test_decrypt_neverPassesCiphertextOffAsText() throws {
        let sut = NoteContentService()
        let dek = sodium.secretStream.xchacha20poly1305.key()
        for _ in 0..<50 {
            let other = try DriveFileCrypto.encrypt(Data("secret".utf8), dek: sodium.secretStream.xchacha20poly1305.key())
            XCTAssertThrowsError(try sut.decrypt(data: other, dek: dek))
            let neb1 = try DriveFileCrypto.encryptNEB1(Data("secret".utf8), dek: sodium.secretStream.xchacha20poly1305.key())
            XCTAssertThrowsError(try sut.decrypt(data: neb1, dek: dek))
        }
    }

    func test_plaintextBody_rejectsControlCharactersAndInvalidUTF8() {
        XCTAssertEqual(NoteContentService.plaintextBody(Data()), "")
        XCTAssertNil(NoteContentService.plaintextBody(Data([0x41, 0x00, 0x42])))
        XCTAssertNil(NoteContentService.plaintextBody(Data([0xFF, 0xFE, 0x41])))
    }

    func test_base64URLDecoded_acceptsPaddedAndUnpadded_rejectsOtherText() {
        XCTAssertEqual(NoteContentService.base64URLDecoded(Data("aGk".utf8)), Data("hi".utf8))
        XCTAssertEqual(NoteContentService.base64URLDecoded(Data("aGk=\n".utf8)), Data("hi".utf8))
        XCTAssertNil(NoteContentService.base64URLDecoded(Data("a note.".utf8)))
        XCTAssertNil(NoteContentService.base64URLDecoded(Data()))
    }

    // MARK: - sealDEK / unsealDEK round trip

    @MainActor
    func test_sealDEKThenUnseal_returnsOriginalDEK() throws {
        storeRealKeyPair()
        let sut = NoteContentService()
        let xcss = sodium.secretStream.xchacha20poly1305
        let dek = xcss.key()

        let sealed = try sut.sealDEK(dek)
        let unsealed = try sut.unsealDEK(sealed.sealed, keyVersion: sealed.keyVersion)

        XCTAssertEqual(unsealed, dek)
    }

    /// Sealing reports which key version it used, so the server can record it on
    /// the key ref and this device can resolve it again later.
    @MainActor
    func test_sealDEK_reportsTheActiveKeyVersion() throws {
        KeyringTestSupport.installRotatedKeyring(versions: 3)
        let sut = NoteContentService()
        let dek = sodium.secretStream.xchacha20poly1305.key()

        XCTAssertEqual(try sut.sealDEK(dek).keyVersion, 3)
    }

    /// The point of keeping retired versions: a note sealed before a rotation
    /// must still open afterwards.
    @MainActor
    func test_unsealDEK_opensADEKSealedToARetiredVersion() throws {
        let pairs = KeyringTestSupport.installRotatedKeyring(versions: 2)
        let sut = NoteContentService()
        let dek = sodium.secretStream.xchacha20poly1305.key()

        // Seal to version 1 by hand — the active version is 2.
        let sealedToV1 = sodium.box.seal(message: dek, recipientPublicKey: pairs[0].publicKey)!
        let b64 = sodium.utils.bin2base64(sealedToV1, variant: .URLSAFE_NO_PADDING)!

        XCTAssertEqual(try sut.unsealDEK(b64, keyVersion: 1), dek)
    }

    /// A version this device does not hold is named, not reported as a bare
    /// decryption failure — the user can act on "restore your recovery kit".
    @MainActor
    func test_unsealDEK_withAnUnknownVersion_namesTheMissingKey() {
        KeyringTestSupport.installKeyring()
        let sut = NoteContentService()

        XCTAssertThrowsError(try sut.unsealDEK("whatever", keyVersion: 4)) { error in
            guard case KeyringError.missingVersion(let version) = error else {
                return XCTFail("Expected KeyringError.missingVersion, got \(error)")
            }
            XCTAssertEqual(version, 4)
        }
    }

    @MainActor
    func test_sealDEK_withNoStoredKeys_throwsNoEncryptionKey() {
        KeyringTestSupport.clear()
        let sut = NoteContentService()
        let xcss = sodium.secretStream.xchacha20poly1305
        let dek = xcss.key()

        XCTAssertThrowsError(try sut.sealDEK(dek)) { error in
            guard case NoteContentError.noEncryptionKey = error else {
                return XCTFail("Expected noEncryptionKey, got \(error)")
            }
        }
    }

    func test_unsealDEK_withNoStoredKeys_throwsNoEncryptionKey() {
        let sut = NoteContentService()

        XCTAssertThrowsError(try sut.unsealDEK("anything")) { error in
            guard case NoteContentError.noEncryptionKey = error else {
                return XCTFail("Expected noEncryptionKey, got \(error)")
            }
        }
    }

    // MARK: - encryptMetadata

    func test_encryptMetadata_thenDecrypted_recoversNameAndMimeType() throws {
        let sut = NoteContentService()
        let xcss = sodium.secretStream.xchacha20poly1305
        let dek = xcss.key()

        let encryptedMetadata = try sut.encryptMetadata(
            name: "Meeting Notes.md", mimeType: NoteItem.markdownMIME, dek: dek, xcss: xcss
        )

        guard let bytes = sodium.utils.base642bin(encryptedMetadata, variant: .URLSAFE_NO_PADDING) else {
            return XCTFail("encryptMetadata must return valid Base64URL")
        }
        let decryptedJSON = try sut.decrypt(data: Data(bytes), dek: dek)
        let obj = try JSONSerialization.jsonObject(with: Data(decryptedJSON.utf8)) as? [String: String]

        XCTAssertEqual(obj?["name"], "Meeting Notes.md")
        XCTAssertEqual(obj?["mimeType"], NoteItem.markdownMIME)
    }
}
