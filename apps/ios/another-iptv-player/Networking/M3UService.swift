import Compression
import Foundation

enum M3UServiceError: LocalizedError {
    case invalidURL(String)
    case networkError(Error)
    case serverError(Int)
    case fileReadError(Error)
    case encodingUnsupported

    /// Build 95 (security): the invalid-URL error is displayed in
    /// alerts — an M3U address commonly carries credentials in its
    /// query/path, so the message names only scheme + host, never
    /// the full string (mirrors XtreamAPIClient's redaction rule).
    private static func displayableURL(_ raw: String) -> String {
        guard let comps = URLComponents(string: raw),
              let host = comps.host, !host.isEmpty else { return "<invalid-url>" }
        return "\(comps.scheme ?? "http")://\(host)"
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return L("net.error.invalid_url", Self.displayableURL(url))
        case .networkError(let err): return L("net.error.network", err.localizedDescription)
        case .serverError(let code): return L("net.error.server", code)
        case .fileReadError(let err): return L("net.error.file_read", err.localizedDescription)
        case .encodingUnsupported: return L("net.error.encoding_unsupported")
        }
    }
}

/// Downloads M3U/M3U8 content from a remote URL or reads it from a local file.
struct M3UService {
    let urlSession: URLSession

    init(urlSession: URLSession = PanelURLSession.shared) {
        self.urlSession = urlSession
    }

    /// Build 61 (B10, G2): when a playlist is supplied, its custom
    /// headers + User-Agent ride on the fetch. Callers without a
    /// playlist keep the previous behaviour exactly.
    func fetchRemote(urlString: String, playlist: Playlist? = nil) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw M3UServiceError.invalidURL(urlString)
        }

        do {
            let data: Data
            let response: URLResponse
            if let playlist, (!playlist.customHeaders.isEmpty || playlist.trimmedUserAgent != nil) {
                var request = URLRequest(url: url)
                playlist.applyCustomHeaders(to: &request)
                (data, response) = try await urlSession.data(for: request)
            } else {
                (data, response) = try await urlSession.data(from: url)
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw M3UServiceError.serverError(http.statusCode)
            }
            return try decode(data: data)
        } catch let e as M3UServiceError {
            throw e
        } catch {
            throw M3UServiceError.networkError(error)
        }
    }

    // nonisolated: runs inside the detached task in `readLocalAsync`.
    nonisolated func readLocal(url: URL) throws -> String {
        // Security-scoped resource (required for fileImporter URLs).
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            return try decode(data: data)
        } catch let e as M3UServiceError {
            throw e
        } catch {
            throw M3UServiceError.fileReadError(error)
        }
    }

    /// Off-main variant: `Data(contentsOf:)` + decode can take seconds for tens-of-MB
    /// playlists (or iCloud files that download on first read) and would freeze the UI.
    /// The security-scope bracket is per-process, so it is safe inside the detached task.
    func readLocalAsync(url: URL) async throws -> String {
        let service = self
        return try await Task.detached(priority: .userInitiated) {
            try service.readLocal(url: url)
        }.value
    }

    // MARK: - Decoding

    nonisolated private func decode(data: Data) throws -> String {
        // Build 94 (compat, gap 3): a playlist delivered as a `.m3u.gz`
        // FILE (provider download or a local Files import) is not
        // transport Content-Encoding, so URLSession never inflates it
        // and the bytes below would decode as Latin-1 garbage. Inflate
        // first when the gzip magic is present; on any inflation
        // failure fall through to the existing chain unchanged.
        let source = inflateGzipIfPresent(data) ?? data
        // BOM first: UTF-16 files decode "successfully" from isoLatin1 but full of NULs
        // and #EXTM3U would never match. Because isoLatin1 succeeds for EVERY byte sequence,
        // it must come last (last resort, with mojibake risk).
        if source.count >= 2 {
            let b0 = source[source.startIndex], b1 = source[source.index(after: source.startIndex)]
            if b0 == 0xFF, b1 == 0xFE, let s = String(data: source, encoding: .utf16LittleEndian) {
                return String(s.drop(while: { $0 == "\u{FEFF}" }))
            }
            if b0 == 0xFE, b1 == 0xFF, let s = String(data: source, encoding: .utf16BigEndian) {
                return String(s.drop(while: { $0 == "\u{FEFF}" }))
            }
        }
        if let s = String(data: source, encoding: .utf8) { return s }
        if let s = String(data: source, encoding: .utf16) { return s }
        // Turkish lists usually arrive as Windows-1254; try it before Latin1.
        if let s = String(data: source, encoding: .windowsCP1254) { return s }
        if let s = String(data: source, encoding: .isoLatin1) { return s }
        throw M3UServiceError.encodingUnsupported
    }

    /// Inflates a gzip member, or returns nil when the data is not
    /// gzip (magic `1F 8B` absent) or inflation fails for any reason —
    /// the caller then runs the plain decoding chain on the original
    /// bytes, exactly as before.
    ///
    /// A gzip member is a raw DEFLATE stream (RFC 1951) wrapped in a
    /// variable-length header and an 8-byte trailer (CRC32 + ISIZE).
    /// The Compression framework's `COMPRESSION_ZLIB` consumes exactly
    /// that raw DEFLATE payload, so the work is: walk the header
    /// (honouring the FLG optional fields), hand it the payload
    /// between header end and trailer, and size the output buffer
    /// from the trailer's ISIZE (exact for any playlist under 4 GB).
    nonisolated private func inflateGzipIfPresent(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B else { return nil }
        // CM must be 8 (deflate); anything else is not a stream we can inflate.
        guard bytes[2] == 8 else { return nil }
        let flg = bytes[3]
        var offset = 10 // fixed header: magic(2) CM FLG MTIME(4) XFL OS
        if flg & 0x04 != 0 { // FEXTRA: 2-byte little-endian length + payload
            guard offset + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if flg & 0x08 != 0 { // FNAME: zero-terminated
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flg & 0x10 != 0 { // FCOMMENT: zero-terminated
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flg & 0x02 != 0 { // FHCRC: 2-byte header CRC
            offset += 2
        }
        let payloadEnd = bytes.count - 8 // trailer: CRC32(4) + ISIZE(4)
        guard offset < payloadEnd else { return nil }
        let isize = Int(bytes[payloadEnd + 4])
            | (Int(bytes[payloadEnd + 5]) << 8)
            | (Int(bytes[payloadEnd + 6]) << 16)
            | (Int(bytes[payloadEnd + 7]) << 24)
        // A playlist is text; refuse absurd declared sizes rather
        // than allocating against a corrupt trailer.
        guard isize > 0, isize <= 128 * 1024 * 1024 else { return nil }
        let payload = Array(bytes[offset..<payloadEnd])
        var dst = [UInt8](repeating: 0, count: isize)
        let written = dst.withUnsafeMutableBufferPointer { dstPtr -> Int in
            guard let dstBase = dstPtr.baseAddress else { return 0 }
            return payload.withUnsafeBufferPointer { srcPtr -> Int in
                guard let srcBase = srcPtr.baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase, dstPtr.count,
                    srcBase, srcPtr.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        // Single-member gzip: the decode must produce exactly ISIZE
        // bytes. Anything else means a corrupt or multi-member file
        // this path does not claim — fall through unchanged.
        guard written == isize else { return nil }
        return Data(dst)
    }
}
