import Foundation
import CryptoKit

// S3-style SigV4 uploader. Works for S3 and for GCS (storage.googleapis.com, HMAC keys, S3 interop).
// ponytail: no resume across app restarts; a failed file is re-uploaded from scratch on next launch.
// Set a bucket lifecycle rule to abort incomplete multipart uploads after 1 day.

enum SigV4 {
    static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    static func sha256Hex(_ d: Data) -> String { hex(SHA256.hash(data: d)) }
    static func hmac(_ key: Data, _ msg: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
    }

    static func encode(_ s: String, keepSlash: Bool = false) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if keepSlash { allowed.insert("/") }
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Returns the Authorization header value. `headers` are extra signed headers (lowercase names).
    static func authorization(method: String, host: String, path: String, query: [(String, String)],
                              headers extra: [String: String] = [:], payloadHash: String, date: Date,
                              region: String, accessKey: String, secret: String) -> (auth: String, amzDate: String) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = f.string(from: date)
        let day = String(amzDate.prefix(8))

        var h = extra
        h["host"] = host
        h["x-amz-content-sha256"] = payloadHash
        h["x-amz-date"] = amzDate
        let names = h.keys.sorted()
        let canonHeaders = names.map { "\($0):\(h[$0]!.trimmingCharacters(in: .whitespaces))\n" }.joined()
        let signed = names.joined(separator: ";")
        let canonQuery = query.map { (encode($0.0), encode($0.1)) }.sorted { $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let canonical = [method, encode(path, keepSlash: true), canonQuery, canonHeaders, signed, payloadHash]
            .joined(separator: "\n")

        let scope = "\(day)/\(region)/s3/aws4_request"
        let sts = "AWS4-HMAC-SHA256\n\(amzDate)\n\(scope)\n\(sha256Hex(Data(canonical.utf8)))"
        var k = hmac(Data("AWS4\(secret)".utf8), day)
        for part in [region, "s3", "aws4_request"] { k = hmac(k, part) }
        let sig = hex(hmac(k, sts))
        return ("AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signed), Signature=\(sig)", amzDate)
    }

    /// Query-string ("presigned") GET URL, valid for `expires` seconds (max 604800 = 7 days on S3 and GCS).
    static func presign(host: String, path: String, expires: Int, date: Date, region: String,
                        accessKey: String, secret: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = f.string(from: date), day = String(amzDate.prefix(8))
        let scope = "\(day)/\(region)/s3/aws4_request"
        let query: [(String, String)] = [("X-Amz-Algorithm", "AWS4-HMAC-SHA256"), ("X-Amz-Credential", "\(accessKey)/\(scope)"),
                                         ("X-Amz-Date", amzDate), ("X-Amz-Expires", "\(expires)"), ("X-Amz-SignedHeaders", "host")]
        let canonQuery = query.map { (encode($0.0), encode($0.1)) }.sorted { $0.0 < $1.0 }.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let canonical = ["GET", encode(path, keepSlash: true), canonQuery, "host:\(host)\n", "host", "UNSIGNED-PAYLOAD"].joined(separator: "\n")
        let sts = "AWS4-HMAC-SHA256\n\(amzDate)\n\(scope)\n\(sha256Hex(Data(canonical.utf8)))"
        var k = hmac(Data("AWS4\(secret)".utf8), day)
        for part in [region, "s3", "aws4_request"] { k = hmac(k, part) }
        return "https://\(host)\(encode(path, keepSlash: true))?\(canonQuery)&X-Amz-Signature=\(hex(hmac(k, sts)))"
    }

    /// AWS documented GET Object example. Fails loudly if signing ever breaks.
    static func selfTest() {
        let pre = presign(host: "examplebucket.s3.amazonaws.com", path: "/test.txt", expires: 86400,
                          date: ISO8601DateFormatter().date(from: "2013-05-24T00:00:00Z")!, region: "us-east-1",
                          accessKey: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        precondition(pre.hasSuffix("X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"),
                     "presign selftest FAILED: \(pre)")
        print("Presign selftest OK")
        let d = ISO8601DateFormatter().date(from: "2013-05-24T00:00:00Z")!
        let r = authorization(method: "GET", host: "examplebucket.s3.amazonaws.com", path: "/test.txt", query: [],
                              headers: ["range": "bytes=0-9"], payloadHash: sha256Hex(Data()), date: d,
                              region: "us-east-1", accessKey: "AKIAIOSFODNN7EXAMPLE",
                              secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        let want = "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
        precondition(r.auth.hasSuffix("Signature=\(want)"), "SigV4 selftest FAILED: \(r.auth)")
        print("SigV4 selftest OK")
    }
}

struct UploadError: Error, CustomStringConvertible {
    let description: String
}

final class Uploader {
    let cfg: Config, secret: String
    static let partSize = 8 * 1024 * 1024
    private let session = URLSession(configuration: .ephemeral)

    init(cfg: Config, secret: String) { self.cfg = cfg; self.secret = secret }

    private func request(method: String, key: String, query: [(String, String)], body: Data?, contentType: String? = nil) async throws -> (Data, HTTPURLResponse) {
        let path = "/\(cfg.bucket)/\(key)"   // path-style addressing works for S3 and GCS
        let hash = SigV4.sha256Hex(body ?? Data())
        let (auth, amzDate) = SigV4.authorization(method: method, host: cfg.endpoint, path: path, query: query,
                                                  headers: contentType.map { ["content-type": $0] } ?? [:], payloadHash: hash, date: Date(), region: cfg.region,
                                                  accessKey: cfg.accessKey, secret: secret)
        var comps = URLComponents()
        comps.scheme = "https"; comps.host = cfg.endpoint
        comps.percentEncodedPath = SigV4.encode(path, keepSlash: true)
        if !query.isEmpty {
            comps.percentEncodedQuery = query.map { "\(SigV4.encode($0.0))=\(SigV4.encode($0.1))" }.joined(separator: "&")
        }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        req.setValue(hash, forHTTPHeaderField: "x-amz-content-sha256")
        req.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        req.httpBody = body
        let (data, resp) = try await session.data(for: req)
        let http = resp as! HTTPURLResponse
        guard (200..<300).contains(http.statusCode) else {
            throw UploadError(description: "HTTP \(http.statusCode) \(method) \(key): \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")")
        }
        return (data, http)
    }

    private func retry<T>(_ what: String, _ op: () async throws -> T) async throws -> T {
        var last: Error = UploadError(description: what)
        for attempt in 0..<4 {
            do { return try await op() } catch {
                last = error
                try? await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt))) * 1_000_000_000)
            }
        }
        throw last
    }

    /// Single small object; used by "Test connection".
    func put(key: String, data: Data, contentType: String? = nil) async throws {
        _ = try await retry("put") { try await request(method: "PUT", key: key, query: [], body: data, contentType: contentType) }
    }

    /// Private link to an object that stops working after `expires` seconds (max 7 days).
    func presignedURL(key: String, expires: Int = 604_800) -> String {
        SigV4.presign(host: cfg.endpoint, path: "/\(cfg.bucket)/\(key)", expires: min(expires, 604_800), date: Date(),
                      region: cfg.region, accessKey: cfg.accessKey, secret: secret)
    }

    func upload(file: URL, key: String, onProgress: ((Double) -> Void)? = nil) async throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        let total = max(1, (size + Uploader.partSize - 1) / Uploader.partSize)
        let created = try await retry("create") { try await request(method: "POST", key: key, query: [("uploads", "")], body: nil) }
        let xml = String(data: created.0, encoding: .utf8) ?? ""
        guard let uploadId = xml.between("<UploadId>", "</UploadId>") else {
            throw UploadError(description: "no UploadId in response: \(xml.prefix(200))")
        }

        let fh = try FileHandle(forReadingFrom: file)
        defer { try? fh.close() }
        var parts: [(Int, String)] = []
        var n = 1
        while let chunk = try fh.read(upToCount: Uploader.partSize), !chunk.isEmpty {
            let num = n
            let r = try await retry("part \(num)") {
                try await request(method: "PUT", key: key, query: [("partNumber", "\(num)"), ("uploadId", uploadId)], body: chunk)
            }
            guard let etag = r.1.value(forHTTPHeaderField: "ETag") else { throw UploadError(description: "no ETag for part \(num)") }
            parts.append((num, etag))
            onProgress?(min(1, Double(num) / Double(total)))
            n += 1
        }
        guard !parts.isEmpty else { throw UploadError(description: "empty file") }

        let body = "<CompleteMultipartUpload>" + parts.map { "<Part><PartNumber>\($0.0)</PartNumber><ETag>\($0.1)</ETag></Part>" }.joined() + "</CompleteMultipartUpload>"
        let done = try await retry("complete") { try await request(method: "POST", key: key, query: [("uploadId", uploadId)], body: Data(body.utf8)) }
        // S3 can return 200 with an <Error> body on complete
        if let s = String(data: done.0, encoding: .utf8), s.contains("<Error>") {
            throw UploadError(description: "complete failed: \(s.prefix(300))")
        }
    }
}

extension String {
    func between(_ a: String, _ b: String) -> String? {
        guard let r1 = range(of: a), let r2 = range(of: b, range: r1.upperBound..<endIndex) else { return nil }
        return String(self[r1.upperBound..<r2.lowerBound])
    }
}
