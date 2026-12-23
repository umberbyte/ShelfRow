//
//  ArchiveReader.swift
//  ShelfRow
//

import Darwin
import Foundation
import OSLog

/// Reads RAR and 7z archives, through the libarchive that macOS ships.
///
/// In-process, for the reason `ZipExtractor` is: access to a file on an external
/// volume is not inherited by a child process under the App Sandbox, so handing
/// the archive to a command line tool would not work.
///
/// Unlike a ZIP, these have no table of contents to seek by. Reaching an entry
/// means walking the ones before it, so anything that wants several pages should
/// ask for them in one walk — see `firstData(in:orderedNames:where:)`.
nonisolated enum ArchiveReader {
    /// The formats read here rather than by `ZipExtractor`.
    static let fileExtensions: Set<String> = ["rar", "7z"]

    static func handles(_ url: URL) -> Bool {
        fileExtensions.contains(url.pathExtension.lowercased())
    }

    /// Lists all file paths inside the archive (directories and links excluded).
    static func listFiles(at archiveURL: URL) -> [String] {
        var names: [String] = []
        walk(archiveURL) { entry in
            names.append(entry.name)
            return true
        }
        return names
    }

    /// Extracts the raw bytes of a specific file.
    static func extractFile(archiveURL: URL, fileName: String) -> Data? {
        var data: Data?
        walk(archiveURL) { entry in
            guard entry.name == fileName else { return true }
            data = entry.read()
            return false
        }
        return data
    }

    /// The first of these files, in the order given, whose contents are accepted.
    ///
    /// Asking for each in turn would walk the archive once per page. This walks
    /// it once, skipping whatever could no longer be the answer, and stops as
    /// soon as nothing earlier in the order is left to see.
    static func firstData(
        in archiveURL: URL,
        orderedNames: [String],
        where accepts: (Data) -> Bool
    ) -> Data? {
        let positions = Dictionary(
            orderedNames.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen = Array(repeating: false, count: orderedNames.count)
        var firstUnseen = 0
        var best: (position: Int, data: Data)?

        walk(archiveURL) { entry in
            guard let position = positions[entry.name], !seen[position] else { return true }
            seen[position] = true
            while firstUnseen < seen.count, seen[firstUnseen] { firstUnseen += 1 }

            if position < (best?.position ?? .max), let data = entry.read(), accepts(data) {
                best = (position, data)
            }
            return firstUnseen < (best?.position ?? orderedNames.count)
        }
        return best?.data
    }

    // MARK: - libarchive

    private static let logger = Logger(subsystem: "com.eureka.ShelfRow", category: "ArchiveReader")

    /// libarchive's result codes, which are macros in the header the SDK omits.
    private enum Status {
        static let endOfArchive: Int32 = 1
        static let retry: Int32 = -10
        /// Something was off, but the entry is usable.
        static let warning: Int32 = -20
    }

    private static let blockSize = 128 * 1024
    /// No page is this large. An archive claiming otherwise is damaged, or
    /// built to exhaust memory.
    private static let maximumEntrySize = 512 * 1024 * 1024

    private struct Entry {
        let name: String
        let archive: OpaquePointer

        /// The contents, or nil if they do not decompress whole.
        func read() -> Data? {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: ArchiveReader.blockSize)
            while true {
                let count = buffer.withUnsafeMutableBytes { bytes -> Int in
                    guard let base = bytes.baseAddress else { return -1 }
                    return archive_read_data(archive, base, bytes.count)
                }
                if count == Int(Status.retry) { continue }
                guard count >= 0 else {
                    ArchiveReader.logger.error("Could not read a page: \(ArchiveReader.message(of: archive), privacy: .public)")
                    return nil
                }
                if count == 0 { return data.isEmpty ? nil : data }
                guard data.count + count <= ArchiveReader.maximumEntrySize else {
                    ArchiveReader.logger.error("Skipped a page larger than any page is")
                    return nil
                }
                data.append(contentsOf: buffer[0..<count])
            }
        }
    }

    /// Visits each file in the order stored, until the visitor answers false.
    private static func walk(_ url: URL, visit: (Entry) -> Bool) {
        // An app starts in the C locale, in which libarchive cannot represent a
        // Japanese file name and hands back none. The locale is set for this
        // thread only, and put back.
        let utf8 = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil)
        let previous = utf8.map { uselocale($0) }
        defer {
            if let previous { _ = uselocale(previous) }
            if let utf8 { freelocale(utf8) }
        }

        guard let archive = archive_read_new() else { return }
        defer { _ = archive_read_free(archive) }

        _ = archive_read_support_filter_none(archive)
        _ = archive_read_support_format_rar(archive)
        _ = archive_read_support_format_rar5(archive)
        _ = archive_read_support_format_7zip(archive)
        // Archives renamed to the wrong extension are common enough to allow for.
        _ = archive_read_support_format_zip(archive)

        let opened = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return Status.retry }
            return archive_read_open_filename(archive, path, blockSize)
        }
        guard opened >= Status.warning, opened != Status.retry else {
            logger.error("Could not open an archive: \(message(of: archive), privacy: .public)")
            return
        }

        while true {
            var header: OpaquePointer?
            let status = archive_read_next_header(archive, &header)
            if status == Status.endOfArchive { return }
            if status == Status.retry { continue }
            guard status >= Status.warning else {
                logger.error("Stopped reading an archive: \(message(of: archive), privacy: .public)")
                return
            }
            // Directories and links are left out by name rather than files let in:
            // some archivers record no type at all.
            guard let header,
                  ![S_IFDIR, S_IFLNK].contains(archive_entry_filetype(header)),
                  let name = name(of: header) else { continue }
            guard visit(Entry(name: name, archive: archive)) else { return }
        }
    }

    private static func name(of header: OpaquePointer) -> String? {
        if let utf8 = archive_entry_pathname_utf8(header), let name = String(validatingCString: utf8) {
            return name
        }
        // Old archives made on Japanese Windows store the name in its own
        // encoding, without saying so.
        guard let raw = archive_entry_pathname(header) else { return nil }
        return decodeName(Data(bytes: raw, count: strlen(raw)))
    }

    /// Reads a name as UTF-8, or failing that as Shift JIS.
    ///
    /// The second byte of 表, ソ, 能 and others is a backslash, which libarchive
    /// takes for a Windows path separator and turns into a slash. No Shift JIS
    /// character has a slash there, so one found there can be put back.
    static func decodeName(_ bytes: Data) -> String {
        if let name = String(data: bytes, encoding: .utf8) { return name }

        var restored = [UInt8](bytes)
        var index = 0
        while index < restored.count {
            let isLeadByte = (0x81...0x9F).contains(restored[index]) || (0xE0...0xFC).contains(restored[index])
            guard isLeadByte, index + 1 < restored.count else {
                index += 1
                continue
            }
            if restored[index + 1] == 0x2F { restored[index + 1] = 0x5C }
            index += 2
        }
        return String(data: Data(restored), encoding: .shiftJIS)
            ?? String(decoding: bytes, as: UTF8.self)
    }

    private static func message(of archive: OpaquePointer) -> String {
        archive_error_string(archive).map { String(cString: $0) } ?? "unknown error"
    }
}
