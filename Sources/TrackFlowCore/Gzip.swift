import Foundation

public enum GzipError: Error { case notGzip, truncated, inflateFailed }

/// Minimal gzip reader: parses the RFC 1952 header and inflates the raw DEFLATE payload with Apple's Compression.
public enum Gzip {
    public static func decompress(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count >= 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { throw GzipError.notGzip }
        let flags = b[3]
        var i = 10
        if flags & 0x04 != 0 {  // FEXTRA
            guard i + 2 <= b.count else { throw GzipError.truncated }
            i += 2 + Int(b[i]) + Int(b[i + 1]) << 8
        }
        if flags & 0x08 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }  // FNAME
        if flags & 0x10 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }  // FCOMMENT
        if flags & 0x02 != 0 { i += 2 }  // FHCRC
        guard i < b.count - 8 else { throw GzipError.truncated }
        let payload = data.subdata(in: (data.startIndex + i)..<(data.endIndex - 8))
        do {
            // NSData's .zlib algorithm is raw DEFLATE (no zlib header), which is what gzip wraps.
            return try (payload as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw GzipError.inflateFailed
        }
    }
}
