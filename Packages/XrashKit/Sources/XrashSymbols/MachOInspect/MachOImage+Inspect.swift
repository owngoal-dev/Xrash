// Copied from Fila (MIT, same owner): FilaFormats/MachOImage+Inspect.swift,
// with the two bounds constants named from `MachOImage` rather than repeated.

import Foundation
import MachOKit

extension MachOImage {
    /// Display values copied out of bounded structural snapshots. No MachOKit
    /// pointer, mapped file, URL opener or lazy sequence escapes this adapter.
    public struct Inspection: Sendable {
        public var flags: [String] = []
        public var loadCommands: [String] = []
        public var runpaths: [String] = []
        public var segments: [Segment] = []
        public var platform: String?
        public var minimumOS: String?
        public var sdk: String?
        public var sourceVersion: String?
        public var entryOffset: UInt64?
        public var symbolCount: UInt32?
        public var encryptionMethod: UInt32?
        public var encryptedByteCount: UInt32?
        public var signingIdentifier: String?
        public var teamIdentifier: String?
        public var isAdHoc: Bool?
    }

    public struct Segment: Sendable {
        public var name: String
        public var virtualAddress: UInt64
        public var virtualSize: UInt64
        public var fileOffset: UInt64
        public var fileSize: UInt64
        public var protections: String
        public var sections: [String]
    }

    /// The existing parser owns slice bounds and signature locations. MachOKit
    /// supplies typed load commands and the complete command/flag vocabulary.
    /// Only its fixed-layout decoders are called, after validating their size.
    /// Its URL-based MachOFile and live-process MachOImage are deliberately not
    /// used: neither is a substitute for the descriptor the daemon handed back.
    public func inspect(_ slice: Slice) throws -> Inspection {
        guard slices.contains(slice) else { throw FormatFailure.damaged("this architecture is not in the file") }
        let parsed = try Self.readHeader(reader, at: slice.offset, byteCount: slice.byteCount)
        let flags = try parsed.headerWord(24)
        var result = Inspection()
        result.flags = MachHeader.Flags.Bit.allCases.filter { flags & $0.rawValue != 0 }.map(\.description)
        try parsed.forEachCommand(checkCancellation: true) { command, cursor, size in
            let bytes = parsed.commands.subdata(in: cursor ..< cursor + size)
            let name = MachOKit.LoadCommandType(rawValue: command)?.description ?? String(format: "0x%08X", command)
            result.loadCommands.append("\(name) · \(size) B")
            if command == 0x8000_001C {
                guard size >= 12 else { throw FormatFailure.damaged("its runpaths could not be read") }
                let relative: UInt32 = try bytes.integer(at: 8, bigEndian: slice.isBigEndian)
                guard relative >= 12, relative < size else { throw FormatFailure.damaged("a runpath entry is invalid") }
                try result.runpaths.append(Self.terminatedString(bytes, at: Int(relative), limit: size))
            }
            if let minimum = Self.decodedCommandSizes[command] {
                guard size >= minimum else { throw FormatFailure.damaged("a load command is truncated") }
                // One fully validated command per iterator. Unknown commands
                // never enter the upstream pointer conversion dispatch.
                var iterator = MachOFile.LoadCommands.Iterator(
                    data: bytes,
                    numberOfCommands: 1,
                    isSwapped: slice.isBigEndian
                )
                guard let decoded = iterator.next() else {
                    throw FormatFailure.damaged("a load command could not be read")
                }
                try Self.apply(decoded, bytes: bytes, slice: slice, into: &result)
            }
        }
        try readSigningIdentity(slice, into: &result)
        return result
    }

    private static let decodedCommandSizes: [UInt32: Int] = [
        0x1: 56, 0x19: 72, // segments
        0x2: 24, // symbol table
        0x21: 20, 0x2C: 24, // encryption info
        0x24: 16, 0x25: 16, 0x2F: 16, 0x30: 16, // legacy OS versions
        0x32: 24, 0x2A: 16, 0x8000_0028: 24, // build/source versions, entry point
    ]

    private static func apply(
        _ command: MachOKit.LoadCommand,
        bytes: Data,
        slice: Slice,
        into result: inout Inspection
    ) throws {
        switch command {
        case .segment, .segment64:
            try result.segments.append(segmentSummary(bytes: bytes, is64: command.type == .segment64, slice: slice))
        case let .buildVersion(version):
            guard UInt64(version.layout.ntools) * 8 <= bytes.count - 24 else {
                throw FormatFailure.damaged("its version information is truncated")
            }
            result.platform = version.platform.description
            result.minimumOS = version.minos.description
            result.sdk = version.sdk.description
        case let .versionMinMacosx(version), let .versionMinIphoneos(version),
             let .versionMinTvos(version), let .versionMinWatchos(version):
            result.minimumOS = version.version.description
            // MachOKit 0.52.2's legacy sdk accessor reads the version field;
            // preserve the actual SDK word rather than repeating the minimum OS.
            result.sdk = Self.versionString(version.layout.sdk)
            switch command {
            case .versionMinMacosx: result.platform = "macOS"
            case .versionMinIphoneos: result.platform = "iOS"
            case .versionMinTvos: result.platform = "tvOS"
            default: result.platform = "watchOS"
            }
        case .encryptionInfo, .encryptionInfo64:
            result.encryptedByteCount = try bytes.integer(at: 12, bigEndian: slice.isBigEndian)
            result.encryptionMethod = try bytes.integer(at: 16, bigEndian: slice.isBigEndian)
        case let .sourceVersion(version): result.sourceVersion = version.version.description
        case let .main(entry):
            guard entry.layout.entryoff < slice.byteCount else {
                throw FormatFailure.damaged("its entry offset is outside this architecture")
            }
            result.entryOffset = entry.layout.entryoff
        case let .symtab(table):
            let symbolSize: UInt64 = slice.isSixtyFourBit ? 16 : 12
            guard UInt64(table.layout.symoff) <= slice.byteCount,
                  UInt64(table.layout.nsyms) * symbolSize <= UInt64(slice.byteCount) - UInt64(table.layout.symoff),
                  UInt64(table.layout.stroff) <= slice.byteCount,
                  UInt64(table.layout.strsize) <= UInt64(slice.byteCount) - UInt64(table.layout.stroff)
            else {
                throw FormatFailure.damaged("its symbols are outside this architecture")
            }
            result.symbolCount = table.layout.nsyms
        default: break
        }
    }

    private static func segmentSummary(bytes: Data, is64: Bool, slice: Slice) throws -> Segment {
        let headerSize = is64 ? 72 : 56
        let sectionSize = is64 ? 80 : 68
        func word(_ index: Int) throws -> UInt64 {
            if is64 {
                return try bytes.integer(at: 24 + index * 8, bigEndian: slice.isBigEndian) as UInt64
            }
            return try UInt64(bytes.integer(at: 24 + index * 4, bigEndian: slice.isBigEndian) as UInt32)
        }
        let address = try word(0)
        let size = try word(1)
        let offset = try word(2)
        let fileSize = try word(3)
        let tail = is64 ? 56 : 40
        let protection = try VMProtection(rawValue: bytes.integer(at: tail + 4, bigEndian: slice.isBigEndian))
        let sections: UInt32 = try bytes.integer(at: tail + 8, bigEndian: slice.isBigEndian)
        guard offset <= slice.byteCount, fileSize <= UInt64(slice.byteCount) - offset,
              UInt64(sections) * UInt64(sectionSize) <= bytes.count - headerSize
        else {
            throw FormatFailure.damaged("a segment or section is outside this architecture")
        }
        let names = try (0 ..< Int(sections)).map {
            try bytes.string(at: headerSize + $0 * sectionSize, count: 16)
        }
        let permissions = (protection.contains(.read) ? "r" : "-")
            + (protection.contains(.write) ? "w" : "-") + (protection.contains(.execute) ? "x" : "-")
        return try Segment(
            name: bytes.string(at: 8, count: 16),
            virtualAddress: address,
            virtualSize: size,
            fileOffset: offset,
            fileSize: fileSize,
            protections: permissions,
            sections: names
        )
    }

    private static func terminatedString(_ bytes: Data, at offset: Int, limit: Int) throws -> String {
        guard offset >= 0, offset < limit, limit <= bytes.count,
              let end = bytes[offset ..< limit].firstIndex(of: 0)
        else {
            throw FormatFailure.damaged("a name inside it is truncated")
        }
        return String(decoding: bytes[offset ..< end], as: UTF8.self)
    }

    private static func versionString(_ value: UInt32) -> String {
        "\(value >> 16).\((value >> 8) & 255).\(value & 255)"
    }

    /// Read the superblob index and fixed CodeDirectory fields, then bounded
    /// identifier strings. Page hashes are never loaded into memory.
    private func readSigningIdentity(_ slice: Slice, into result: inout Inspection) throws {
        guard let blob = try signatureBlob(magic: 0xFADE_0C02, in: slice) else { return }
        guard blob.byteCount >= 44 else {
            throw FormatFailure.damaged("its code signature is truncated")
        }
        let directory = try reader.read(at: blob.offset, count: Int(min(blob.byteCount, 52)))
        let version: UInt32 = try directory.bigEndian(at: 8)
        let flags: UInt32 = try directory.bigEndian(at: 12)
        let identifier = try Int64(directory.bigEndian(at: 20) as UInt32)
        func string(_ relative: Int64) throws -> String? {
            guard relative != 0 else { return nil }
            let minimum: Int64 = version >= 0x20200 ? 52 : 44
            guard relative >= minimum, relative < blob.byteCount else {
                throw FormatFailure.damaged("its signing identifier is invalid")
            }
            let bytes = try reader.read(
                at: blob.offset + relative,
                count: Int(min(4096, blob.byteCount - relative))
            )
            return try Self.terminatedString(bytes, at: 0, limit: bytes.count)
        }
        result.isAdHoc = flags & 2 != 0
        result.signingIdentifier = try string(identifier)
        if version >= 0x20200 {
            guard directory.count >= 52 else { throw FormatFailure.damaged("its team identifier is truncated") }
            result.teamIdentifier = try string(Int64(directory.bigEndian(at: 48) as UInt32))
        }
    }
}
