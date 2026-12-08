import Foundation
import ZIPFoundation

/// The named parts of a Word document. Part bytes are independent of ZIP compression.
public struct DOCXArchive: Sendable {
    public static let mainDocumentPath = "word/document.xml"

    public enum ArchiveError: LocalizedError, Equatable, Sendable {
        case invalidArchive
        case missingMainDocument

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: "Не удалось открыть пакет DOCX."
            case .missingMainDocument: "В пакете DOCX отсутствует основной документ."
            }
        }
    }

    public let originalData: Data
    public let parts: [String: Data]

    public init(data: Data) throws {
        let archive: Archive
        do {
            archive = try Archive(data: data, accessMode: .read, pathEncoding: nil)
        } catch {
            throw ArchiveError.invalidArchive
        }

        var loaded: [String: Data] = [:]
        for entry in archive where entry.type == .file {
            guard loaded[entry.path] == nil else { throw ArchiveError.invalidArchive }
            var value = Data()
            let checksum = try archive.extract(entry) { value.append($0) }
            guard checksum == entry.checksum else { throw ArchiveError.invalidArchive }
            loaded[entry.path] = value
        }

        guard loaded[Self.mainDocumentPath] != nil else { throw ArchiveError.missingMainDocument }
        originalData = data
        parts = loaded
    }

    public func dataByUpdatingParts(
        updating: [String: Data] = [:],
        removing: [String] = []
    ) throws -> Data {
        guard !updating.isEmpty || !removing.isEmpty else { return originalData }
        var result = parts
        for path in removing { result.removeValue(forKey: path) }
        result.merge(updating) { _, replacement in replacement }
        return try Self.make(parts: result)
    }

    /// Packages caller-supplied OPC parts. Callers author the XML and relationships.
    public static func make(parts: [String: Data]) throws -> Data {
        guard parts[mainDocumentPath] != nil else { throw ArchiveError.missingMainDocument }
        let archive = try Archive(accessMode: .create)
        for (path, data) in parts.sorted(by: { $0.key < $1.key }) {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: data.isEmpty ? .none : .deflate,
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        guard let data = archive.data else { throw ArchiveError.invalidArchive }
        return data
    }
}
