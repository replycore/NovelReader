import XCTest
@testable import NovelReader

/// D-44：.itts 容器导入。向量由 Python pyzipper 独立生成
/// （WinZip AES，口令 test-password，内含 configs.json，
/// 配置名 ITTS样本），与 Swift 解密实现不共享代码。
final class Wave9ITTSTests: XCTestCase {

    private let aes256Base64 =
        "UEsDBBQAAQBjAFpTk10AAAAA6wAAABYBAAAMAAsAY29uZmlncy5qc29uAZkHAAIAQUUDCAAqIPcbuz0p4qSiSCbCupBBaQ/jsnusnh6dNQMNXy8c/wa0/bVA0jTNH6+roFpcDvDsP8RRIvXHWY2RUEE2arfcbZv/j0rGsOueGDzQKuI1Ikno0/y5PWN5t5ADAghquAoNUy/22OQs2ErpKDSJgkm9mpm6cNAJenXZBQUvAJ+XDrqgsg6v34Pywu98ZVuUIOaPrlnud+Q3dD8utkijAeBH54ACZ+6TKI/bOQAO0/0+TZNrN6e7P0KG4uYfrYFN5xugQncZrkgkmAVwCAAQZh77JbjoHdnVZgYC4WwOA+Np75O1LynDoUGNZkdlUEsBAhQDFAABAGMAWlOTXQAAAADrAAAAFgEAAAwACwAAAAAAAAAAAIABAAAAAGNvbmZpZ3MuanNvbgGZBwACAEFFAwgAUEsFBgAAAAABAAEARQAAACABAAAAAA=="
    private let aes128Base64 =
        "UEsDBBQAAQBjAFpTk10AAAAA4wAAABYBAAAMAAsAY29uZmlncy5qc29uAZkHAAIAQUUBCABgllTmVvSpNyVOfL2u47/ikHVIAsd6JAyOLriIy2cXkfQbjPbiUEfDHh8isdewRceQWQoP5O9RUUqYR2IXabvI42gd+4Fd7gFHO00x9SUiY7LKw01hNmFzryOEsyrXTFQJTGpmdBastSAGbexjmiXzGEbjuyfdQrW8JiQiIfYTTWTv/Rr4YiairyIX0VYDSsyoXRbScmV+kj7J7IqJ6MTmO1FRxcxjnSyK3z2UmFedGIXwT8A/7yT+j0K6qGSndQyX7rATZfabL4gbF2FL8hi742GWYwaPrhtVUPT+VrQF3lCqaVBLAQIUAxQAAQBjAFpTk10AAAAA4wAAABYBAAAMAAsAAAAAAAAAAACAAQAAAABjb25maWdzLmpzb24BmQcAAgBBRQEIAFBLBQYAAAAAAQABAEUAAAAYAQAAAAA="
    private let plainZipBase64 =
        "UEsDBBQAAAAIAFpTk10EVjWXzwAAABYBAAAMAAAAY29uZmlncy5qc29uNY9NbsIwEEavgiyxK4RuWVEFCajULtrsUIVG8eRHsmPLM1RBkW/CogfonhtxDjyJWHk87/ue5UGdcgNEn2BRrWfqvddv+jc/EztbFN/qZaZO6cxdV7X1YSuRsqoXLTM92bN6SPP973a//gtJgT102iAldhxU5cIO+QO5cTptXlPEB1ciUXHx0l+lzTkYMTXMntZZlhxL7MF6g8vS2Qx8K2oPAaxoB8XYszTmGxUnQhhG4g1ctsAg9AvJu45wvEtOHpi+NGkaBI1hnGOMP/EBUEsBAhQDFAAAAAgAWlOTXQRWNZfPAAAAFgEAAAwAAAAAAAAAAAAAAIABAAAAAGNvbmZpZ3MuanNvblBLBQYAAAAAAQABADoAAAD5AAAAAAA="

    private func data(_ base64: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: base64))
    }

    func testAES256CorrectPasswordExtractsAndParses() throws {
        let json = try ITTSArchive.extractConfigJSON(
            data: data(aes256Base64), password: "test-password")
        let configs = try NRSConfigParser.parse(data: json,
                                                sourceFileName: "261017.itts")
        XCTAssertEqual(configs.count, 1)
        XCTAssertEqual(configs[0].id, "cfg-itts")
        XCTAssertEqual(configs[0].name, "ITTS样本")
        XCTAssertEqual(configs[0].handles.count, 1)
    }

    func testAES128CorrectPassword() throws {
        let json = try ITTSArchive.extractConfigJSON(
            data: data(aes128Base64), password: "test-password")
        XCTAssertTrue(String(decoding: json, as: UTF8.self).contains("cfg-itts"))
    }

    func testEncryptedWithoutPasswordAsks() throws {
        XCTAssertThrowsError(try ITTSArchive.extractConfigJSON(
            data: data(aes256Base64), password: nil)) {
            XCTAssertEqual($0 as? ITTSArchiveError, .passwordRequired)
        }
        XCTAssertThrowsError(try ITTSArchive.extractConfigJSON(
            data: data(aes256Base64), password: "")) {
            XCTAssertEqual($0 as? ITTSArchiveError, .passwordRequired)
        }
    }

    func testWrongPassword() throws {
        XCTAssertThrowsError(try ITTSArchive.extractConfigJSON(
            data: data(aes256Base64), password: "wrong")) {
            XCTAssertEqual($0 as? ITTSArchiveError, .wrongPassword)
        }
    }

    func testPlainZipNoPassword() throws {
        let json = try ITTSArchive.extractConfigJSON(
            data: data(plainZipBase64), password: nil)
        let configs = try NRSConfigParser.parse(data: json)
        XCTAssertEqual(configs.first?.name, "ITTS样本")
    }

    func testNotZipAndNoJSONEntry() throws {
        XCTAssertThrowsError(try ITTSArchive.extractConfigJSON(
            data: Data("not a zip".utf8), password: nil)) {
            XCTAssertEqual($0 as? ITTSArchiveError, .notZip)
        }
        XCTAssertFalse(ITTSArchive.isZip(Data("{}".utf8)))
        XCTAssertTrue(ITTSArchive.isZip(try data(plainZipBase64)))
    }
}
