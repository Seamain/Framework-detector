import Foundation
import SwiftUI

// MARK: - Architecture Type
enum ArchType: String, Hashable, CaseIterable, Sendable {
    case x86_64
    case arm64
    case arm64e
    case arm64_32
    case i386
    case arm
    case powerpc
    case unknown

    /// Part of the Intel family (runs under Rosetta 2 on Apple Silicon).
    var isIntel: Bool {
        switch self {
        case .x86_64, .i386: return true
        default: return false
        }
    }

    /// Runs natively on Apple Silicon.
    var isARM: Bool {
        switch self {
        case .arm64, .arm64e, .arm64_32, .arm: return true
        default: return false
        }
    }
}

// MARK: - Architecture Category
enum ArchCategory: String, Hashable, CaseIterable, Sendable {
    case intel        = "Intel"
    case applesilicon = "Apple Silicon"
    case universal    = "Universal"
    case unknown      = "Unknown"

    var color: Color {
        switch self {
        case .intel:        return .orange
        case .applesilicon: return .blue
        case .universal:    return .green
        case .unknown:      return .gray
        }
    }

    var systemImage: String {
        switch self {
        case .intel:        return "cpu"
        case .applesilicon: return AppDevice.currentSiliconIcon
        case .universal:    return "checkmark.seal.fill"
        case .unknown:      return "questionmark.circle"
        }
    }

    /// Classifies a set of architectures.
    init(architectures: Set<ArchType>) {
        let hasIntel = architectures.contains { $0.isIntel }
        let hasARM   = architectures.contains { $0.isARM }
        if hasIntel && hasARM { self = .universal }
        else if hasIntel      { self = .intel }
        else if hasARM        { self = .applesilicon }
        else                  { self = .unknown }
    }
}

// MARK: - Mach-O Slice

/// One architecture slice of a Mach-O binary.
struct MachOSlice: Hashable, Sendable {
    let arch: ArchType
    let cpuType: Int32
    let cpuSubtype: Int32
    let is64Bit: Bool
    /// Byte offset of the slice inside the file (0 for thin binaries).
    let offset: UInt64
    /// Byte length of the slice (the whole file for thin binaries).
    let size: UInt64
}

// MARK: - Mach-O Reader

/// Reads the architecture of a Mach-O binary by parsing only its header,
/// so even multi-gigabyte binaries are inspected in microseconds.
struct MachOReader {

    // Magic numbers as they appear in the first four bytes of the file.
    private static let MH_MAGIC: UInt32     = 0xFEEDFACE  // 32-bit thin, host byte order
    private static let MH_CIGAM: UInt32     = 0xCEFAEDFE  // 32-bit thin, swapped
    private static let MH_MAGIC_64: UInt32  = 0xFEEDFACF  // 64-bit thin, host byte order
    private static let MH_CIGAM_64: UInt32  = 0xCFFAEDFE  // 64-bit thin, swapped
    private static let FAT_MAGIC: UInt32    = 0xCAFEBABE  // fat header (always big-endian)
    private static let FAT_MAGIC_64: UInt32 = 0xCAFEBABF  // fat header, 64-bit offsets

    // CPU types (from <mach/machine.h>)
    private static let CPU_TYPE_I386:       Int32 = 7
    private static let CPU_TYPE_X86_64:     Int32 = 0x0100_0007
    private static let CPU_TYPE_ARM:        Int32 = 12
    private static let CPU_TYPE_ARM64:      Int32 = 0x0100_000C
    private static let CPU_TYPE_ARM64_32:   Int32 = 0x0200_000C
    private static let CPU_TYPE_POWERPC:    Int32 = 18
    private static let CPU_TYPE_POWERPC64:  Int32 = 0x0100_0012

    private static let CPU_SUBTYPE_ARM64E: Int32 = 2
    /// Capability bits (e.g. CPU_SUBTYPE_PTRAUTH_ABI) that are not part of the subtype id.
    private static let CPU_SUBTYPE_MASK: Int32 = Int32(bitPattern: 0xFF00_0000)

    private static let fatArchSize: Int    = 20  // fat_arch
    private static let fatArch64Size: Int  = 32  // fat_arch_64
    /// Real-world binaries have at most a handful of slices; this only guards
    /// against a corrupt header asking for a huge allocation.
    private static let maxFatSlices = 32

    // MARK: Public API

    /// Architectures contained in the binary at `path`. Empty for anything
    /// that is not a Mach-O file (scripts, text files, unreadable paths).
    static func architectures(for path: String) -> Set<ArchType> {
        Set(slices(for: path).map(\.arch))
    }

    /// Every architecture slice of the binary at `path`.
    static func slices(for path: String) -> [MachOSlice] {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return [] }
        defer { try? handle.close() }

        guard let prefix = try? handle.read(upToCount: 8), prefix.count == 8 else { return [] }

        // Fat headers are big-endian and describe how much more we need to read.
        if let beMagic = uint32(prefix, at: 0, bigEndian: true),
           beMagic == FAT_MAGIC || beMagic == FAT_MAGIC_64,
           let rawCount = uint32(prefix, at: 4, bigEndian: true) {
            let count = Int(rawCount)
            guard count > 0, count <= maxFatSlices else { return [] }
            let entrySize = beMagic == FAT_MAGIC_64 ? fatArch64Size : fatArchSize
            let remaining = count * entrySize
            guard let rest = try? handle.read(upToCount: remaining) else { return [] }
            return parse(data: prefix + rest)
        }

        // Thin binary: magic + cputype + cpusubtype (12 bytes) is all we need.
        guard let rest = try? handle.read(upToCount: 4) else { return [] }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value
        return parse(data: prefix + rest, thinFileSize: fileSize)
    }

    /// Parses an in-memory Mach-O header (or a complete small binary).
    /// Tolerates short input: slices that are not fully present are skipped.
    /// - Parameter thinFileSize: real file size, used for the slice size of a
    ///   thin binary when only its header was passed in.
    static func parse(data: Data, thinFileSize: UInt64? = nil) -> [MachOSlice] {
        guard data.count >= 8,
              let beMagic = uint32(data, at: 0, bigEndian: true),
              let leMagic = uint32(data, at: 0, bigEndian: false)
        else { return [] }

        if beMagic == FAT_MAGIC || beMagic == FAT_MAGIC_64 {
            return parseFat(data: data, is64: beMagic == FAT_MAGIC_64)
        }

        // A thin binary's magic is read in host (little-endian) order; the
        // "CIGAM" variants mean the remaining fields are byte-swapped.
        let is64: Bool
        let bigEndian: Bool
        switch leMagic {
        case MH_MAGIC:    is64 = false; bigEndian = false
        case MH_MAGIC_64: is64 = true;  bigEndian = false
        case MH_CIGAM:    is64 = false; bigEndian = true
        case MH_CIGAM_64: is64 = true;  bigEndian = true
        default: return []
        }

        guard let cpuType = uint32(data, at: 4, bigEndian: bigEndian),
              let cpuSubtype = uint32(data, at: 8, bigEndian: bigEndian)
        else { return [] }

        return [makeSlice(cpuType: Int32(bitPattern: cpuType),
                          cpuSubtype: Int32(bitPattern: cpuSubtype),
                          is64Bit: is64,
                          offset: 0,
                          size: thinFileSize ?? UInt64(data.count))]
    }

    // MARK: Parsing

    private static func parseFat(data: Data, is64: Bool) -> [MachOSlice] {
        guard let rawCount = uint32(data, at: 4, bigEndian: true) else { return [] }
        let count = Int(rawCount)
        guard count > 0, count <= maxFatSlices else { return [] }

        let entrySize = is64 ? fatArch64Size : fatArchSize
        var slices: [MachOSlice] = []
        slices.reserveCapacity(count)

        for index in 0..<count {
            let base = 8 + index * entrySize
            guard let cpuType = uint32(data, at: base, bigEndian: true),
                  let cpuSubtype = uint32(data, at: base + 4, bigEndian: true)
            else { break }

            let offset: UInt64
            let size: UInt64
            if is64 {
                guard let o = uint64(data, at: base + 8, bigEndian: true),
                      let s = uint64(data, at: base + 16, bigEndian: true)
                else { break }
                offset = o; size = s
            } else {
                guard let o = uint32(data, at: base + 8, bigEndian: true),
                      let s = uint32(data, at: base + 12, bigEndian: true)
                else { break }
                offset = UInt64(o); size = UInt64(s)
            }

            slices.append(makeSlice(cpuType: Int32(bitPattern: cpuType),
                                    cpuSubtype: Int32(bitPattern: cpuSubtype),
                                    is64Bit: is64 || cpuTypeIs64Bit(Int32(bitPattern: cpuType)),
                                    offset: offset,
                                    size: size))
        }
        return slices
    }

    private static func makeSlice(cpuType: Int32, cpuSubtype: Int32,
                                  is64Bit: Bool, offset: UInt64, size: UInt64) -> MachOSlice {
        MachOSlice(arch: archType(cpuType: cpuType, cpuSubtype: cpuSubtype),
                   cpuType: cpuType,
                   cpuSubtype: cpuSubtype,
                   is64Bit: is64Bit,
                   offset: offset,
                   size: size)
    }

    private static func archType(cpuType: Int32, cpuSubtype: Int32) -> ArchType {
        let subtype = cpuSubtype & ~CPU_SUBTYPE_MASK
        switch cpuType {
        case CPU_TYPE_X86_64:   return .x86_64
        case CPU_TYPE_I386:     return .i386
        case CPU_TYPE_ARM:      return .arm
        case CPU_TYPE_ARM64:    return subtype == CPU_SUBTYPE_ARM64E ? .arm64e : .arm64
        case CPU_TYPE_ARM64_32: return .arm64_32
        case CPU_TYPE_POWERPC, CPU_TYPE_POWERPC64: return .powerpc
        default:                return .unknown
        }
    }

    private static func cpuTypeIs64Bit(_ cpuType: Int32) -> Bool {
        cpuType & CPU_ARCH_ABI64 != 0
    }

    private static let CPU_ARCH_ABI64: Int32 = 0x0100_0000

    // MARK: Byte helpers (alignment-safe, explicit endianness)

    private static func uint32(_ data: Data, at offset: Int, bigEndian: Bool) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let start = data.startIndex + offset
        var value: UInt32 = 0
        for index in start..<(start + 4) {
            value = (value << 8) | UInt32(data[index])
        }
        return bigEndian ? value : value.byteSwapped
    }

    private static func uint64(_ data: Data, at offset: Int, bigEndian: Bool) -> UInt64? {
        guard let high = uint32(data, at: offset, bigEndian: bigEndian),
              let low = uint32(data, at: offset + 4, bigEndian: bigEndian)
        else { return nil }
        return (UInt64(high) << 32) | UInt64(low)
    }
}
