//
//  Framework_detectorTests.swift
//  Framework detectorTests
//
//  Created by 张烨轩 on 2026/6/12.
//

import Foundation
import CryptoKit
import Testing
@testable import Framework_detector

// MARK: - Mach-O header parsing

struct MachOReaderTests {

    private static let x86_64: UInt32 = 0x0100_0007
    private static let arm64: UInt32  = 0x0100_000C
    private static let i386: UInt32   = 7
    private static let powerpc: UInt32 = 18

    private static func be32(_ value: UInt32) -> [UInt8] {
        [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
         UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
    }
    private static func le32(_ value: UInt32) -> [UInt8] { be32(value).reversed() }
    private static func be64(_ value: UInt64) -> [UInt8] {
        be32(UInt32((value >> 32) & 0xffff_ffff)) + be32(UInt32(value & 0xffff_ffff))
    }

    /// magic + cputype + cpusubtype + padding
    private static func thin(magic: [UInt8], cpu: UInt32, subtype: UInt32, bigEndian: Bool) -> Data {
        let encode = bigEndian ? be32 : le32
        return Data(magic + encode(cpu) + encode(subtype) + encode(0) + encode(0))
    }

    private static func fat(_ slices: [(UInt32, UInt32)], is64: Bool = false) -> Data {
        var bytes = be32(is64 ? 0xCAFEBABF : 0xCAFEBABE) + be32(UInt32(slices.count))
        for (index, slice) in slices.enumerated() {
            let offset = UInt64(0x1000 * (index + 1))
            let size: UInt64 = 0x100
            if is64 {
                bytes += be32(slice.0) + be32(slice.1) + be64(offset) + be64(size) + be32(0) + be32(0)
            } else {
                bytes += be32(slice.0) + be32(slice.1)
                    + be32(UInt32(offset)) + be32(UInt32(size)) + be32(0)
            }
        }
        return Data(bytes)
    }

    private static func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fd-test-\(UUID().uuidString).bin")
        try data.write(to: url)
        return url
    }

    @Test func thinLittleEndian() {
        #expect(MachOReader.parse(data: Self.thin(magic: Self.le32(0xFEEDFACF), cpu: Self.arm64, subtype: 0, bigEndian: false)).map(\.arch) == [.arm64])
        #expect(MachOReader.parse(data: Self.thin(magic: Self.le32(0xFEEDFACE), cpu: Self.i386, subtype: 3, bigEndian: false)).map(\.arch) == [.i386])
    }

    @Test func thinBigEndian() {
        #expect(MachOReader.parse(data: Self.thin(magic: Self.be32(0xFEEDFACF), cpu: Self.arm64, subtype: 0, bigEndian: true)).map(\.arch) == [.arm64])
        #expect(MachOReader.parse(data: Self.thin(magic: Self.be32(0xFEEDFACE), cpu: Self.powerpc, subtype: 0, bigEndian: true)).map(\.arch) == [.powerpc])
    }

    @Test func arm64eSubtype() {
        let plain = Self.thin(magic: Self.le32(0xFEEDFACF), cpu: Self.arm64, subtype: 0, bigEndian: false)
        let arm64e = Self.thin(magic: Self.le32(0xFEEDFACF), cpu: Self.arm64, subtype: 2, bigEndian: false)
        // Capability bits such as CPU_SUBTYPE_PTRAUTH_ABI must not hide arm64e.
        let signed = Self.thin(magic: Self.le32(0xFEEDFACF), cpu: Self.arm64, subtype: 0x8000_0002, bigEndian: false)
        #expect(MachOReader.parse(data: plain).map(\.arch) == [.arm64])
        #expect(MachOReader.parse(data: arm64e).map(\.arch) == [.arm64e])
        #expect(MachOReader.parse(data: signed).map(\.arch) == [.arm64e])
    }

    @Test func fatAndFat64() {
        let slices = [(Self.x86_64, UInt32(3)), (Self.arm64, UInt32(0))]
        #expect(Set(MachOReader.parse(data: Self.fat(slices)).map(\.arch)) == [.x86_64, .arm64])
        #expect(Set(MachOReader.parse(data: Self.fat(slices, is64: true)).map(\.arch)) == [.x86_64, .arm64])
    }

    /// Regression: the reader used to stop at 256 bytes, silently dropping
    /// every slice past the 12th.
    @Test func fatWithSixteenSlices() throws {
        let slices = (0..<16).map { $0 % 2 == 0 ? (Self.x86_64, UInt32(3)) : (Self.arm64, UInt32(0)) }
        let data = Self.fat(slices)
        #expect(MachOReader.parse(data: data).count == 16)

        let url = try Self.write(data)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(MachOReader.slices(for: url.path).count == 16)
    }

    @Test func thinSliceSizeFromFile() throws {
        let header = Self.thin(magic: Self.le32(0xFEEDFACF), cpu: Self.arm64, subtype: 0, bigEndian: false)
        let padding = Data(repeating: 0, count: 4096)
        let url = try Self.write(header + padding)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(MachOReader.slices(for: url.path).first?.size == UInt64(header.count + padding.count))
    }

    @Test func nonMachOInput() throws {
        #expect(MachOReader.parse(data: Data([0x01, 0x02, 0x03, 0x04])).isEmpty)
        #expect(MachOReader.parse(data: Data(repeating: 0x41, count: 64)).isEmpty)
        #expect(MachOReader.parse(data: Data()).isEmpty)
        #expect(MachOReader.architectures(for: "/does/not/exist").isEmpty)
        #expect(MachOReader.architectures(for: "/bin").isEmpty)

        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("fd-test-\(UUID().uuidString).sh")
        try "#!/bin/sh\necho hi\n".write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        #expect(MachOReader.architectures(for: script.path).isEmpty)
    }

    @Test func realSystemBinary() {
        // Smoke test: /bin/ls is always a Mach-O file on macOS.
        #expect(!MachOReader.slices(for: "/bin/ls").isEmpty)
    }

    @Test func archCategories() {
        #expect(ArchCategory(architectures: [.x86_64]) == .intel)
        #expect(ArchCategory(architectures: [.i386]) == .intel)
        #expect(ArchCategory(architectures: [.arm64, .arm64e]) == .applesilicon)
        #expect(ArchCategory(architectures: [.arm64_32]) == .applesilicon)
        #expect(ArchCategory(architectures: [.x86_64, .arm64]) == .universal)
        #expect(ArchCategory(architectures: [.x86_64, .arm64, .arm64e]) == .universal)
        #expect(ArchCategory(architectures: [.powerpc]) == .unknown)
        #expect(ArchCategory(architectures: []) == .unknown)
    }
}

// MARK: - Version comparison

struct SemanticVersionTests {

    private func v(_ raw: String) throws -> SemanticVersion {
        try #require(SemanticVersion(raw))
    }

    @Test func numericOrdering() throws {
        #expect(try v("1.10") > v("1.9"))
        #expect(try v("10.0") > v("9.9.9"))
        #expect(try v("1.2.1") > v("1.2"))
        #expect(try v("1.2") < v("1.2.1"))
    }

    @Test func prereleaseOrdering() throws {
        #expect(try v("2.0") > v("2.0-beta1"))
        #expect(try v("3b1") < v("3"))
        #expect(try v("1.0-rc1") < v("1.0-rc2"))
    }

    @Test func normalisation() throws {
        #expect(try v("1.2") == v("1.2.0"))
        #expect(try v("1.2").hashValue == v("1.2.0").hashValue)
        #expect(try v("v1.2") == v("1.2"))
        #expect(try v("1.2.3+build5") == v("1.2.3"))
        #expect(try v(" 1.2 ") == v("1.2"))
    }

    @Test func rejectsGarbage() {
        #expect(SemanticVersion("") == nil)
        #expect(SemanticVersion("beta") == nil)
        #expect(SemanticVersion("1..2") == nil)
    }
}

// MARK: - Sparkle feed

struct SparkleFeedTests {

    private static let feed = """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
     <channel>
      <item>
        <title>1.0</title>
        <sparkle:minimumSystemVersion>10.13</sparkle:minimumSystemVersion>
        <enclosure url="https://example.com/a-1.0.zip" length="100"
                   sparkle:version="100" sparkle:shortVersionString="1.0" sparkle:edSignature="sigA"/>
      </item>
      <item>
        <title>2.0</title>
        <sparkle:minimumSystemVersion>11.0</sparkle:minimumSystemVersion>
        <enclosure url="https://example.com/a-2.0.zip" length="200"
                   sparkle:version="200" sparkle:shortVersionString="2.0" sparkle:edSignature="sigB"/>
      </item>
      <item sparkle:channel="beta">
        <title>3.0-beta</title>
        <enclosure url="https://example.com/a-3.0b1.zip" length="300"
                   sparkle:version="300" sparkle:shortVersionString="3.0-beta1" sparkle:edSignature="sigC"/>
      </item>
      <item>
        <title>9.0</title>
        <sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion>
        <enclosure url="https://example.com/a-9.0.zip" length="400"
                   sparkle:version="900" sparkle:shortVersionString="9.0" sparkle:edSignature="sigD"/>
      </item>
      <item><title>no enclosure</title></item>
     </channel>
    </rss>
    """

    @Test func parsesItems() {
        let releases = SparkleFeedParser.parse(data: Data(Self.feed.utf8))
        #expect(releases.count == 4)
        #expect(releases[1].buildVersion == "200")
        #expect(releases[1].shortVersion == "2.0")
        #expect(releases[1].edSignature == "sigB")
        #expect(releases[1].length == 200)
        #expect(releases[2].channel == "beta")
        #expect(releases[0].minimumSystemVersion == "10.13")
    }

    /// Regression: the first entry is not necessarily the newest, beta channels
    /// must be ignored, and future macOS requirements must be filtered out.
    @Test func picksNewestEligibleRelease() throws {
        let releases = SparkleFeedParser.parse(data: Data(Self.feed.utf8))
        let current = try #require(SemanticVersion("27.2"))
        #expect(SparkleFeed.bestRelease(from: releases, systemVersion: current)?.shortVersion == "2.0")
        #expect(SparkleFeed.bestRelease(from: releases.reversed(), systemVersion: current)?.shortVersion == "2.0")
        #expect(SparkleFeed.bestRelease(from: releases, systemVersion: try #require(SemanticVersion("10.15")))?.shortVersion == "1.0")
        #expect(SparkleFeed.bestRelease(from: [], systemVersion: current) == nil)
    }

    @Test func acceptsAttributeAndElementSpellings() {
        let feed = """
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
         <item>
          <sparkle:channel>beta</sparkle:channel>
          <enclosure url="https://e.com/b5.zip" sparkle:version="500" sparkle:shortVersionString="5.0"/>
         </item>
         <item sparkle:minimumSystemVersion="12.0">
          <enclosure url="https://e.com/b4.zip" sparkle:version="400" sparkle:shortVersionString="4.0"/>
         </item>
         <item>
          <sparkle:minimumSystemVersion>
            11.0
          </sparkle:minimumSystemVersion>
          <enclosure url="https://e.com/b3.zip" sparkle:version="300" sparkle:shortVersionString="3.0"/>
         </item>
        </channel></rss>
        """
        let releases = SparkleFeedParser.parse(data: Data(feed.utf8))
        #expect(releases.count == 3)
        #expect(releases[0].channel == "beta")
        #expect(releases[1].minimumSystemVersion == "12.0")
        #expect(releases[2].minimumSystemVersion == "11.0")
    }

    @Test func toleratesAlternateNamespacePrefix() {
        let feed = """
        <rss version="2.0" xmlns:sp="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
         <item><enclosure url="https://e.com/x.zip" sp:version="7" sp:shortVersionString="0.7"/></item>
        </channel></rss>
        """
        #expect(SparkleFeedParser.parse(data: Data(feed.utf8)).first?.buildVersion == "7")
    }

    /// `generate_appcast` marks arm64-only builds with a hardware requirement;
    /// installing one on an Intel Mac would leave the user without a working app.
    @Test func filtersArm64OnlyReleasesOnIntelHosts() throws {
        let feed = """
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
         <item>
          <title>2.0 (arm64 only)</title>
          <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
          <enclosure url="https://e.com/arm.zip" sparkle:version="200" sparkle:shortVersionString="2.0"/>
         </item>
         <item>
          <title>1.0 (universal)</title>
          <enclosure url="https://e.com/uni.zip" sparkle:version="100" sparkle:shortVersionString="1.0"/>
         </item>
        </channel></rss>
        """
        let releases = SparkleFeedParser.parse(data: Data(feed.utf8))
        let system = try #require(SemanticVersion("27.0"))

        #expect(releases[0].hardwareRequirements == ["arm64"])
        #expect(releases[1].hardwareRequirements.isEmpty)

        // Apple Silicon takes the newest release…
        #expect(SparkleFeed.bestRelease(from: releases, systemVersion: system,
                                        hostSupportsARM64: true)?.shortVersion == "2.0")
        // …an Intel Mac must fall back to the universal one.
        #expect(SparkleFeed.bestRelease(from: releases, systemVersion: system,
                                        hostSupportsARM64: false)?.shortVersion == "1.0")
    }

    @Test func parsesHardwareRequirementLists() {
        let feed = """
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
         <item>
          <sparkle:hardwareRequirements>ARM64, x86_64</sparkle:hardwareRequirements>
          <enclosure url="https://e.com/a.zip" sparkle:version="1"/>
         </item>
        </channel></rss>
        """
        #expect(SparkleFeedParser.parse(data: Data(feed.utf8)).first?.hardwareRequirements == ["arm64", "x86_64"])
    }

    @Test func ignoresGarbage() {
        #expect(SparkleFeedParser.parse(data: Data("not xml".utf8)).isEmpty)
        #expect(SparkleFeedParser.parse(data: Data()).isEmpty)
    }
}

// MARK: - Signature verification

struct SignatureTests {

    @Test func ed25519RoundTrip() throws {
        let key = Curve25519.Signing.PrivateKey()
        let payload = Data("hello update".utf8)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("fd-sig-\(UUID().uuidString).bin")
        try payload.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let signature = try key.signature(for: payload).base64EncodedString()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        #expect(UpgradeManager.verifyEdDSA(file: file, signature: signature, publicKey: publicKey))

        let foreign = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(!UpgradeManager.verifyEdDSA(file: file, signature: signature, publicKey: foreign))
        #expect(!UpgradeManager.verifyEdDSA(file: file, signature: "%%%", publicKey: publicKey))
        #expect(!UpgradeManager.verifyEdDSA(file: file, signature: signature, publicKey: "not-base64!!"))

        try Data("tampered".utf8).write(to: file)
        #expect(!UpgradeManager.verifyEdDSA(file: file, signature: signature, publicKey: publicKey))
    }
}

// MARK: - Helper parsing

struct InstallHelperTests {

    @Test func dmgMountPoint() {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>system-entities</key><array>
        <dict><key>content-hint</key><string>GUID</string></dict>
        <dict><key>mount-point</key><string>/</string></dict>
        <dict><key>mount-point</key><string>/Volumes/Foo 1.2</string></dict>
        </array></dict></plist>
        """
        #expect(UpgradeManager.parseDMGMountPoint(from: plist) == "/Volumes/Foo 1.2")
        #expect(UpgradeManager.parseDMGMountPoint(from: "nope") == nil)
    }
}

// MARK: - Process runner

@MainActor
struct ProcessRunnerTests {

    @Test func capturesOutput() async {
        let manager = UpgradeManager()
        let result = await manager.run("/bin/echo", args: ["hello world"], echo: true)
        #expect(result.success)
        #expect(result.output.contains("hello world"))
        #expect(manager.output.contains("hello world"))
    }

    /// Regression: reading the pipe only after the child exited deadlocked as
    /// soon as the output exceeded the pipe buffer.
    @Test func largeOutputDoesNotDeadlock() async {
        let manager = UpgradeManager()
        let result = await manager.run("/bin/sh", args: ["-c", "yes hello | head -c 300000"], echo: false)
        #expect(result.success)
        #expect(result.output.utf8.count == 300_000)
    }

    @Test func stderrHandling() async {
        let manager = UpgradeManager()
        let merged = await manager.run("/bin/sh", args: ["-c", "echo out; echo err 1>&2"], echo: false)
        #expect(merged.output.contains("out") && merged.output.contains("err"))

        let clean = await manager.run("/bin/sh", args: ["-c", "echo out; echo err 1>&2"],
                                      echo: false, mergeStderr: false)
        #expect(clean.output.contains("out"))
        #expect(!clean.output.contains("err"))
    }

    @Test func timeoutTerminatesChild() async throws {
        let manager = UpgradeManager()
        let start = ContinuousClock.now
        let result = await manager.run("/bin/sleep", args: ["30"], echo: false, timeout: .seconds(1))
        #expect(result.timedOut)
        #expect(!result.success)
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    /// A grandchild that inherited the pipe must not stall the queue.
    @Test func lingeringGrandchildDoesNotStall() async throws {
        let manager = UpgradeManager()
        let start = ContinuousClock.now
        let result = await manager.run("/bin/sh", args: ["-c", "sleep 6 & echo hi"], echo: false)
        #expect(result.output.contains("hi"))
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func cancellationTerminatesChild() async throws {
        let manager = UpgradeManager()
        let start = ContinuousClock.now
        let task = Task { await manager.run("/bin/sleep", args: ["30"], echo: false) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        let result = await task.value
        #expect(!result.success)
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func missingExecutable() async {
        let manager = UpgradeManager()
        let result = await manager.run("/nope/nope", args: [], echo: false)
        #expect(!result.success)
        #expect(result.exitCode == -1)
    }
}
