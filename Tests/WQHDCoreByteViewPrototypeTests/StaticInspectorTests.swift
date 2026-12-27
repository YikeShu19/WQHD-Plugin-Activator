import Foundation
import XCTest
@testable import WQHDCoreByteViewPrototype

private final class InspectionCancellationSpy: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelOnCheck: Int
    private var checks = 0
    init(cancelOnCheck: Int) { self.cancelOnCheck = cancelOnCheck }
    func shouldCancel() -> Bool {
        lock.lock(); defer { lock.unlock() }
        checks += 1
        return checks >= cancelOnCheck
    }
    var checkCount: Int {
        lock.lock(); defer { lock.unlock() }
        return checks
    }
}

final class StaticInspectorTests: XCTestCase {
    private func put16(_ value: UInt16, into bytes: inout [UInt8]) {
        bytes += [UInt8(value & 0xff), UInt8((value >> 8) & 0xff)]
    }

    private func put32(_ value: UInt32, into bytes: inout [UInt8]) {
        bytes += [UInt8(value & 0xff), UInt8((value >> 8) & 0xff),
                  UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)]
    }

    private func put32BE(_ value: UInt32, into bytes: inout [UInt8]) {
        bytes += [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
                  UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
    }

    private func minimalMachO64(cpu: UInt32 = 0x0100000c, subtype: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe]
        put32(cpu, into: &bytes)
        put32(subtype, into: &bytes)
        put32(2, into: &bytes)
        put32(0, into: &bytes)
        put32(0, into: &bytes)
        put32(0, into: &bytes)
        put32(0, into: &bytes)
        return bytes
    }


    private func makeCStringMachO64(payload: [UInt8], cpu: UInt32 = 0x0100000c,
                                    sectionOffsetOverride: UInt32? = nil,
                                    sectionFlagsOverride: UInt32? = nil,
                                    segmentFileOffsetOverride: UInt64? = nil,
                                    segmentFileSizeOverride: UInt64? = nil) -> [UInt8] {
        let sectionOffset = sectionOffsetOverride ?? 184
        var bytes: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe]
        put32(cpu, into: &bytes); put32(0, into: &bytes)
        put32(6, into: &bytes); put32(1, into: &bytes)
        put32(152, into: &bytes); put32(0, into: &bytes); put32(0, into: &bytes)
        put32(0x19, into: &bytes); put32(152, into: &bytes)
        bytes += Array("__TEXT".utf8) + Array(repeating: 0, count: 10)
        put64LE(0, into: &bytes); put64LE(UInt64(184 + payload.count), into: &bytes)
        put64LE(segmentFileOffsetOverride ?? 0, into: &bytes)
        put64LE(segmentFileSizeOverride ?? UInt64(184 + payload.count), into: &bytes)
        put32(7, into: &bytes); put32(5, into: &bytes); put32(1, into: &bytes); put32(0, into: &bytes)
        bytes += Array("__cstring".utf8) + Array(repeating: 0, count: 7)
        bytes += Array("__TEXT".utf8) + Array(repeating: 0, count: 10)
        put64LE(184, into: &bytes); put64LE(UInt64(payload.count), into: &bytes)
        put32(sectionOffset, into: &bytes); put32(0, into: &bytes)
        put32(0, into: &bytes); put32(0, into: &bytes); put32(sectionFlagsOverride ?? 2, into: &bytes)
        put32(0, into: &bytes); put32(0, into: &bytes); put32(0, into: &bytes)
        bytes += payload
        return bytes
    }

    private func makeZIP(name: String = "Payload/Test.dylib", descriptor: [UInt8]? = nil, crc: UInt32 = 0) -> Data {
        let nameBytes = Array(name.utf8)
        var local: [UInt8] = [0x50, 0x4b, 0x03, 0x04]
        put16(20, into: &local); put16(descriptor == nil ? 0 : 8, into: &local); put16(0, into: &local)
        put16(0, into: &local); put16(0, into: &local)
        put32(0, into: &local); put32(0, into: &local); put32(0, into: &local)
        put16(UInt16(nameBytes.count), into: &local); put16(0, into: &local)
        local += nameBytes
        if let descriptor { local += descriptor }

        let centralOffset = UInt32(local.count)
        var central: [UInt8] = [0x50, 0x4b, 0x01, 0x02]
        put16(20, into: &central); put16(20, into: &central)
        put16(descriptor == nil ? 0 : 8, into: &central); put16(0, into: &central)
        put16(0, into: &central); put16(0, into: &central)
        put32(crc, into: &central); put32(0, into: &central); put32(0, into: &central)
        put16(UInt16(nameBytes.count), into: &central)
        put16(0, into: &central); put16(0, into: &central); put16(0, into: &central)
        put16(0, into: &central); put32(0, into: &central); put32(0, into: &central)
        central += nameBytes

        var eocd: [UInt8] = [0x50, 0x4b, 0x05, 0x06]
        put16(0, into: &eocd); put16(0, into: &eocd)
        put16(1, into: &eocd); put16(1, into: &eocd)
        put32(UInt32(central.count), into: &eocd)
        put32(centralOffset, into: &eocd)
        put16(0, into: &eocd)
        return Data(local + central + eocd)
    }

    private func makeMultiEntryZIP(_ names: [String]) -> Data {
        precondition(names.count <= Int(UInt16.max))
        var local = [UInt8]()
        var central = [UInt8]()
        var offsets: [UInt32] = []

        for name in names {
            let nameBytes = Array(name.utf8)
            precondition(nameBytes.count <= Int(UInt16.max))
            offsets.append(UInt32(local.count))
            local += [0x50, 0x4b, 0x03, 0x04]
            put16(20, into: &local); put16(0, into: &local); put16(0, into: &local)
            put16(0, into: &local); put16(0, into: &local)
            put32(0, into: &local); put32(0, into: &local); put32(0, into: &local)
            put16(UInt16(nameBytes.count), into: &local); put16(0, into: &local)
            local += nameBytes
        }

        let centralOffset = UInt32(local.count)
        for (index, name) in names.enumerated() {
            let nameBytes = Array(name.utf8)
            central += [0x50, 0x4b, 0x01, 0x02]
            put16(20, into: &central); put16(20, into: &central)
            put16(0, into: &central); put16(0, into: &central)
            put16(0, into: &central); put16(0, into: &central)
            put32(0, into: &central); put32(0, into: &central); put32(0, into: &central)
            put16(UInt16(nameBytes.count), into: &central)
            put16(0, into: &central); put16(0, into: &central); put16(0, into: &central)
            put16(0, into: &central); put32(0, into: &central); put32(offsets[index], into: &central)
            central += nameBytes
        }

        var eocd: [UInt8] = [0x50, 0x4b, 0x05, 0x06]
        put16(0, into: &eocd); put16(0, into: &eocd)
        put16(UInt16(names.count), into: &eocd); put16(UInt16(names.count), into: &eocd)
        put32(UInt32(central.count), into: &eocd)
        put32(centralOffset, into: &eocd)
        put16(0, into: &eocd)
        return Data(local + central + eocd)
    }

    private func makeOverlappingLocalRangesZIP() -> Data {
        func localHeader(name: String, dataSize: UInt32) -> [UInt8] {
            let nameBytes = Array(name.utf8)
            precondition(nameBytes.count <= Int(UInt16.max))
            var header: [UInt8] = [0x50, 0x4b, 0x03, 0x04]
            put16(20, into: &header)
            put16(0, into: &header)
            put16(0, into: &header)
            put16(0, into: &header)
            put16(0, into: &header)
            put32(0, into: &header)
            put32(dataSize, into: &header)
            put32(dataSize, into: &header)
            put16(UInt16(nameBytes.count), into: &header)
            put16(0, into: &header)
            header += nameBytes
            return header
        }

        // Entry "b" is deliberately embedded in entry "a"'s declared data.
        // Both local headers remain individually valid, but their byte ranges overlap.
        let secondLocal = localHeader(name: "b", dataSize: 0)
        var local = localHeader(name: "a", dataSize: UInt32(secondLocal.count))
        let secondOffset = UInt32(local.count)
        local += secondLocal
        let centralOffset = UInt32(local.count)

        func centralRecord(name: String, dataSize: UInt32, localOffset: UInt32) -> [UInt8] {
            let nameBytes = Array(name.utf8)
            var record: [UInt8] = [0x50, 0x4b, 0x01, 0x02]
            put16(20, into: &record)
            put16(20, into: &record)
            put16(0, into: &record)
            put16(0, into: &record)
            put16(0, into: &record)
            put16(0, into: &record)
            put32(0, into: &record)
            put32(dataSize, into: &record)
            put32(dataSize, into: &record)
            put16(UInt16(nameBytes.count), into: &record)
            put16(0, into: &record)
            put16(0, into: &record)
            put16(0, into: &record)
            put16(0, into: &record)
            put32(0, into: &record)
            put32(localOffset, into: &record)
            record += nameBytes
            return record
        }

        var central = centralRecord(name: "a", dataSize: UInt32(secondLocal.count), localOffset: 0)
        central += centralRecord(name: "b", dataSize: 0, localOffset: secondOffset)

        var eocd: [UInt8] = [0x50, 0x4b, 0x05, 0x06]
        put16(0, into: &eocd)
        put16(0, into: &eocd)
        put16(2, into: &eocd)
        put16(2, into: &eocd)
        put32(UInt32(central.count), into: &eocd)
        put32(centralOffset, into: &eocd)
        put16(0, into: &eocd)
        return Data(local + central + eocd)
    }

    private func makeZIPDescriptor(
        signature: Bool,
        crc: UInt32 = 0,
        compressedSize: UInt32 = 0,
        uncompressedSize: UInt32 = 0
    ) -> [UInt8] {
        var bytes: [UInt8] = []
        if signature { bytes += [0x50, 0x4b, 0x07, 0x08] }
        put32(crc, into: &bytes)
        put32(compressedSize, into: &bytes)
        put32(uncompressedSize, into: &bytes)
        return bytes
    }

    private func makeARMember(name: String, payload: [UInt8]) -> [UInt8] {
        var header = Array(repeating: UInt8(ascii: " "), count: 60)
        let encodedName = Array((name + "/").utf8)
        header.replaceSubrange(0..<encodedName.count, with: encodedName)
        let size = Array(String(payload.count).utf8)
        header.replaceSubrange(48..<(48 + size.count), with: size)
        header[58] = 0x60
        header[59] = 0x0a
        return header + payload + (payload.count % 2 == 1 ? [0x0a] : [])
    }


    private func put64BE(_ value: UInt64, into bytes: inout [UInt8]) {
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((value >> UInt64(shift)) & 0xff))
        }
    }

    private func makeARRawMember(nameField: String, payload: [UInt8]) -> [UInt8] {
        var header = Array(repeating: UInt8(ascii: " "), count: 60)
        let name = Array(nameField.utf8)
        header.replaceSubrange(0..<name.count, with: name)
        let size = Array(String(payload.count).utf8)
        header.replaceSubrange(48..<(48 + size.count), with: size)
        header[58] = 0x60
        header[59] = 0x0a
        return header + payload + (payload.count % 2 == 1 ? [0x0a] : [])
    }


    private func makeDylibCommand(_ command: UInt32, path: String) -> [UInt8] {
        var bytes: [UInt8] = []
        put32(command, into: &bytes)
        put32(0, into: &bytes)
        put32(24, into: &bytes)
        put32(0, into: &bytes)
        put32(0x0001_0000, into: &bytes)
        put32(0x0001_0000, into: &bytes)
        bytes += Array(path.utf8) + [0]
        while bytes.count % 8 != 0 { bytes.append(0) }
        let size = UInt32(bytes.count)
        bytes[4] = UInt8(size & 0xff)
        bytes[5] = UInt8((size >> 8) & 0xff)
        bytes[6] = UInt8((size >> 16) & 0xff)
        bytes[7] = UInt8((size >> 24) & 0xff)
        return bytes
    }

    private func makeRPathCommand(_ path: String) -> [UInt8] {
        var bytes: [UInt8] = []
        put32(0x8000001c, into: &bytes)
        put32(0, into: &bytes)
        put32(12, into: &bytes)
        bytes += Array(path.utf8) + [0]
        while bytes.count % 8 != 0 { bytes.append(0) }
        let size = UInt32(bytes.count)
        bytes[4] = UInt8(size & 0xff)
        bytes[5] = UInt8((size >> 8) & 0xff)
        bytes[6] = UInt8((size >> 16) & 0xff)
        bytes[7] = UInt8((size >> 24) & 0xff)
        return bytes
    }

    private func makeMachO64(commands: [[UInt8]], trailing: [UInt8] = [], cpuType: UInt32 = 0x0100000c, cpuSubtype: UInt32 = 0, fileType: UInt32 = 2) -> [UInt8] {
        let loadBytes = commands.flatMap { $0 }
        var bytes: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe]
        put32(cpuType, into: &bytes)
        put32(cpuSubtype, into: &bytes)
        put32(fileType, into: &bytes)
        put32(UInt32(commands.count), into: &bytes)
        put32(UInt32(loadBytes.count), into: &bytes)
        put32(0, into: &bytes)
        put32(0, into: &bytes)
        bytes += loadBytes
        bytes += trailing
        return bytes
    }

    private func makeSymbolTableMachO64(symbolName: String) -> [UInt8] {
        let symbolOffset: UInt32 = 56
        let stringTable = [UInt8(0)] + Array(symbolName.utf8) + [0]
        let stringOffset = symbolOffset + 16
        var symtab: [UInt8] = []
        put32(0x2, into: &symtab)
        put32(24, into: &symtab)
        put32(symbolOffset, into: &symtab)
        put32(1, into: &symtab)
        put32(stringOffset, into: &symtab)
        put32(UInt32(stringTable.count), into: &symtab)
        var symbol: [UInt8] = []
        put32(1, into: &symbol)
        symbol += [0x0f, 0, 0, 0]
        for _ in 0..<8 { symbol.append(0) }
        return makeMachO64(commands: [symtab], trailing: symbol + stringTable)
    }

    func testZIPInspectionObservesDeterministicCancellationDuringParsing() throws {
        let entries = (0..<128).map { "Payload/\($0)/Plugin.dylib" }
        let data = makeMultiEntryZIP(entries)
        let cancellation = InspectionCancellationSpy(cancelOnCheck: 100)
        XCTAssertThrowsError(try StaticInspector().inspect(data: data, fileName: "many-entries.zip", cancellationCheck: { cancellation.shouldCancel() })) {
            XCTAssertEqual($0 as? StaticInspectionError, .cancelled)
        }
        XCTAssertGreaterThanOrEqual(cancellation.checkCount, 100)
    }

    func testDetectsZIPWithoutExecutingContents() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "sample.zip")
        XCTAssertEqual(report.kind, .zipArchive)
        XCTAssertTrue(report.facts.joined().contains("Payload/Test.dylib"))
        XCTAssertTrue(report.renderedText.contains("未解压"))
    }

    func testRejectsZIPPathTraversal() {
        XCTAssertThrowsError(try StaticInspector().inspect(data: makeZIP(name: "../evil"), fileName: "bad.zip"))
    }

    func testRejectsTruncatedZIPCentralDirectory() {
        var data = makeZIP()
        data.removeLast(8)
        XCTAssertThrowsError(try StaticInspector().inspect(data: data, fileName: "truncated.zip"))
    }

    func testDetectsUniversalMachOAndListsSlices() throws {
        var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbe]
        put32BE(1, into: &fat)
        put32BE(0x0100000c, into: &fat)
        put32BE(0, into: &fat)
        put32BE(32, into: &fat)
        put32BE(32, into: &fat)
        put32BE(2, into: &fat)
        fat += [UInt8](repeating: 0, count: 4)
        fat += minimalMachO64()
        let report = try StaticInspector().inspect(data: Data(fat), fileName: "universal")
        XCTAssertEqual(report.kind, .universalMachO)
        XCTAssertTrue(report.facts.joined().contains("架构切片数量：1"))
    }

    func testRejectsUniversalMachOOverlappingSlices() {
        var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbe]
        put32BE(2, into: &fat)
        for _ in 0..<2 {
            put32BE(0x0100000c, into: &fat); put32BE(0, into: &fat)
            put32BE(48, into: &fat); put32BE(32, into: &fat); put32BE(2, into: &fat)
        }
        fat += [UInt8](repeating: 0, count: 8)
        fat += minimalMachO64()
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(fat), fileName: "overlap"))
    }

    func testDetectsDebArMembers() throws {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARMember(name: "debian-binary", payload: Array("2.0\n".utf8))
        bytes += makeARMember(name: "control.tar.xz", payload: [1, 2])
        bytes += makeARMember(name: "data.tar.xz", payload: [3, 4])
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "sample.deb")
        XCTAssertEqual(report.kind, .arArchive)
        XCTAssertTrue(report.facts.joined().contains("Deb结构候选：匹配"))
    }

    func testDetectsUniversalMachO() throws {
        let data = Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 1])
        XCTAssertThrowsError(try StaticInspector().inspect(data: data, fileName: "short-fat"))
    }

    func testRejectsOversizedInput() {
        let inspector = StaticInspector(maximumInputBytes: 4)
        XCTAssertThrowsError(try inspector.inspect(data: Data(repeating: 0, count: 5), fileName: "large"))
    }

    func testDefaultInputLimitAcceptsExact64MiBAndRejectsPlusOne() throws {
        let limit = StaticInspector.defaultMaximumInputBytes
        let inspector = StaticInspector()
        let exact = Data(repeating: 0, count: limit)
        XCTAssertNoThrow(try inspector.inspect(data: exact, fileName: "exact-limit.bin"))
        let over = Data(repeating: 0, count: limit + 1)
        XCTAssertThrowsError(try inspector.inspect(data: over, fileName: "over-limit.bin")) { error in
            guard case StaticInspectionError.inputTooLarge = error else {
                return XCTFail("Expected inputTooLarge, got \(error)")
            }
        }
    }

    func testRejectsTruncatedMachO() {
        let data = Data([0xcf, 0xfa, 0xed, 0xfe, 0, 0, 0, 0])
        XCTAssertThrowsError(try StaticInspector().inspect(data: data, fileName: "short"))
    }

    func testParsesMinimalValidMachO64() throws {
        let report = try StaticInspector().inspect(data: Data(minimalMachO64()), fileName: "sample")
        XCTAssertEqual(report.kind, .machO)
        XCTAssertTrue(report.facts.contains("位数：64-bit"))
    }

    func testRejectsMalformedLoadCommandSize() {
        var bytes = [UInt8](repeating: 0, count: 40)
        bytes[0...3] = [0xcf, 0xfa, 0xed, 0xfe]
        bytes[16...19] = [1, 0, 0, 0]
        bytes[20...23] = [8, 0, 0, 0]
        bytes[32...35] = [1, 0, 0, 0]
        bytes[36...39] = [4, 0, 0, 0]
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "bad"))
    }

    func testAcceptsZIPDataDescriptorWithSignature() throws {
        let data = makeZIP(descriptor: makeZIPDescriptor(signature: true))
        XCTAssertNoThrow(try StaticInspector().inspect(data: data, fileName: "signed-descriptor.zip"))
    }

    func testAcceptsZIPDataDescriptorWithoutSignature() throws {
        let data = makeZIP(descriptor: makeZIPDescriptor(signature: false))
        XCTAssertNoThrow(try StaticInspector().inspect(data: data, fileName: "unsigned-descriptor.zip"))
    }

    func testAcceptsZIPDataDescriptorWithoutSignatureWhenCRCEqualsSignature() throws {
        let signatureValue: UInt32 = 0x08074b50
        let descriptor = makeZIPDescriptor(signature: false, crc: signatureValue)
        let data = makeZIP(descriptor: descriptor, crc: signatureValue)
        XCTAssertNoThrow(try StaticInspector().inspect(data: data, fileName: "crc-equals-descriptor-signature.zip"))
    }

    func testRejectsNonzeroLocalZIPDescriptorCRC() {
        var bytes = [UInt8](makeZIP(descriptor: makeZIPDescriptor(signature: false)))
        bytes[14] = 1
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "local-crc-nonzero.zip"))
    }

    func testRejectsNonzeroLocalZIPDescriptorCompressedSize() {
        var bytes = [UInt8](makeZIP(descriptor: makeZIPDescriptor(signature: false)))
        bytes[18] = 1
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "local-compressed-nonzero.zip"))
    }

    func testRejectsNonzeroLocalZIPDescriptorUncompressedSize() {
        var bytes = [UInt8](makeZIP(descriptor: makeZIPDescriptor(signature: false)))
        bytes[22] = 1
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "local-uncompressed-nonzero.zip"))
    }

    func testRejectsTruncatedZIPDataDescriptor() {
        let data = makeZIP(descriptor: [0x50, 0x4b, 0x07, 0x08, 0x00, 0x00, 0x00, 0x00])
        XCTAssertThrowsError(try StaticInspector().inspect(data: data, fileName: "truncated-descriptor.zip"))
    }

    func testRejectsZIPDataDescriptorFieldMismatch() {
        let data = makeZIP(descriptor: makeZIPDescriptor(signature: true, crc: 1))
        XCTAssertThrowsError(try StaticInspector().inspect(data: data, fileName: "mismatched-descriptor.zip"))
    }

    func testMarksEncryptedZIPEntryWithoutDecrypting() throws {
        var bytes = [UInt8](makeZIP())
        let centralOffset = 30 + "Payload/Test.dylib".utf8.count
        bytes[6] = 1
        bytes[centralOffset + 8] = 1
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "encrypted.zip")
        XCTAssertTrue(report.facts.joined().contains("加密条目：1"))
        XCTAssertTrue(report.facts.joined().contains("（加密）"))
    }

    func testRejectsZIP64SizeSentinel() {
        var bytes = [UInt8](makeZIP())
        let centralOffset = 30 + "Payload/Test.dylib".utf8.count
        bytes[centralOffset + 20] = 0xff
        bytes[centralOffset + 21] = 0xff
        bytes[centralOffset + 22] = 0xff
        bytes[centralOffset + 23] = 0xff
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "zip64.zip"))
    }

    func testParsesUniversalMachO64ArchitectureTable() throws {
        let slice = minimalMachO64()
        var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbf]
        put32BE(1, into: &fat)
        put32BE(0x0100000c, into: &fat)
        put32BE(0, into: &fat)
        put64BE(40, into: &fat)
        put64BE(UInt64(slice.count), into: &fat)
        put32BE(3, into: &fat)
        put32BE(0, into: &fat)
        fat += slice
        let report = try StaticInspector().inspect(data: Data(fat), fileName: "fat64")
        XCTAssertTrue(report.facts.joined().contains("架构切片数量：1"))
    }

    func testRejectsUniversalMachOSliceOutsideFile() {
        var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbe]
        put32BE(1, into: &fat)
        put32BE(0x0100000c, into: &fat)
        put32BE(0, into: &fat)
        put32BE(32, into: &fat)
        put32BE(0xffff_ffff, into: &fat)
        put32BE(2, into: &fat)
        fat += [UInt8](repeating: 0, count: 4)
        fat += minimalMachO64()
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(fat), fileName: "bad-slice"))
    }

    func testParsesGNUAndBSDLongARNames() throws {
        var bytes = Array("!<arch>\n".utf8)
        let nameTable = Array("control.tar.xz/\ndata.tar.xz/\n".utf8)
        bytes += makeARRawMember(nameField: "//", payload: nameTable)
        bytes += makeARRawMember(nameField: "/0", payload: [1, 2])
        let bsdName = Array("debian-binary".utf8)
        bytes += makeARRawMember(nameField: "#1/13", payload: bsdName + Array("2.0\n".utf8))
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "long-names.deb")
        XCTAssertTrue(report.facts.joined().contains("control.tar.xz"))
        XCTAssertTrue(report.facts.joined().contains("debian-binary"))
    }

    func testAcceptsARMemberWithOddPayloadAndCorrectPadding() throws {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARMember(name: "odd-member.o", payload: [0x01])
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "odd-padding.a")
        XCTAssertTrue(report.facts.joined().contains("odd-member.o"))
    }

    func testRejectsARMemberWithMissingOddBytePadding() {
        var bytes = Array("!<arch>\n".utf8)
        var member = makeARMember(name: "missing-pad.o", payload: [0x01])
        member.removeLast()
        bytes += member
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "missing-padding.a"))
    }

    func testRejectsARMemberWithInvalidOddBytePadding() {
        var bytes = Array("!<arch>\n".utf8)
        var member = makeARMember(name: "wrong-pad.o", payload: [0x01])
        member[member.count - 1] = 0x00
        bytes += member
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "wrong-padding.a"))
    }

    func testRejectsDuplicateARMemberNames() {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARMember(name: "control.tar", payload: [1, 2])
        bytes += makeARMember(name: "control.tar", payload: [3, 4])
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "duplicate.deb"))
    }


    func testEncryptedUnknownCompressionMethodRemainsMetadataOnly() throws {
        var bytes = [UInt8](makeZIP())
        let centralOffset = 30 + "Payload/Test.dylib".utf8.count
        bytes[6] = 1
        bytes[8] = 99
        bytes[centralOffset + 8] = 1
        bytes[centralOffset + 10] = 99
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "encrypted-aes.zip")
        XCTAssertTrue(report.facts.joined().contains("加密条目：1"))
        XCTAssertTrue(report.facts.joined().contains("99"))
    }

    func testRejectsZIPEmptyPathComponentsAndMultipleTrailingSlashes() {
        XCTAssertThrowsError(try StaticInspector().inspect(data: makeZIP(name: "a//b"), fileName: "empty-component.zip"))
        XCTAssertThrowsError(try StaticInspector().inspect(data: makeZIP(name: "a//"), fileName: "multiple-trailing-slashes.zip"))
    }

    func testAcceptsExplicitZIPDirectoryPath() throws {
        let report = try StaticInspector().inspect(data: makeZIP(name: "Payload/"), fileName: "directory.zip")
        XCTAssertEqual(report.kind, .zipArchive)
    }

    func testRejectsZIPFileUsedAsParentRegardlessOfEntryOrder() {
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: makeMultiEntryZIP(["a", "a/b"]), fileName: "file-parent-first.zip"
        ))
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: makeMultiEntryZIP(["a/b", "a"]), fileName: "file-parent-last.zip"
        ))
    }

    func testAcceptsZIPExplicitDirectoryAndChild() throws {
        XCTAssertNoThrow(try StaticInspector().inspect(
            data: makeMultiEntryZIP(["a/", "a/b"]), fileName: "directory-parent.zip"
        ))
    }

    func testRejectsZIPFileDirectorySamePathConflict() {
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: makeMultiEntryZIP(["a", "a/"]), fileName: "file-directory-conflict.zip"
        ))
    }

    func testRejectsOverlappingZIPLocalRanges() {
        XCTAssertThrowsError(
            try StaticInspector().inspect(
                data: makeOverlappingLocalRangesZIP(),
                fileName: "overlapping-local-ranges.zip"
            )
        ) { error in
            XCTAssertTrue(
                String(describing: error).contains("ZIP本地条目范围重叠"),
                "Expected the dedicated local-range overlap rejection, got: \(error)"
            )
        }
    }

    func testRejectsZIPControlCharactersInEntryPath() {
        XCTAssertThrowsError(
            try StaticInspector().inspect(data: makeZIP(name: "Payload/\u{001B}escape.dylib"), fileName: "control.zip")
        )
    }

    func testRejectsARControlCharactersInShortMemberName() {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARMember(name: "evil\u{001B}.o", payload: [1, 2])
        XCTAssertThrowsError(
            try StaticInspector().inspect(data: Data(bytes), fileName: "control.a")
        )
    }

    func testRejectsAbsoluteAndBackslashZIPPaths() {
        XCTAssertThrowsError(try StaticInspector().inspect(data: makeZIP(name: "/absolute"), fileName: "absolute.zip"))
        XCTAssertThrowsError(try StaticInspector().inspect(data: makeZIP(name: "folder\\\\evil"), fileName: "backslash.zip"))
    }


    private func put64LE(_ value: UInt64, into bytes: inout [UInt8]) {
        for shift in stride(from: 0, through: 56, by: 8) {
            bytes.append(UInt8((value >> UInt64(shift)) & 0xff))
        }
    }

    func testRejectsDuplicateUniversalMachOCPUDeclarations() {
        var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbe]
        put32BE(2, into: &fat)
        for offset in [48, 80] {
            put32BE(0x0100000c, into: &fat)
            put32BE(0, into: &fat)
            put32BE(UInt32(offset), into: &fat)
            put32BE(32, into: &fat)
            put32BE(2, into: &fat)
        }
        fat += minimalMachO64()
        fat += minimalMachO64()
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(fat), fileName: "duplicate-arch"))
    }

    func testRejectsMisalignedUniversalMachOSlice() {
        var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbe]
        put32BE(1, into: &fat)
        put32BE(0x0100000c, into: &fat)
        put32BE(0, into: &fat)
        put32BE(34, into: &fat)
        put32BE(32, into: &fat)
        put32BE(2, into: &fat)
        fat += [UInt8](repeating: 0, count: 6)
        fat += minimalMachO64()
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(fat), fileName: "misaligned"))
    }

    func testParsesLittleEndianUniversalMachO64() throws {
        let slice = minimalMachO64()
        var fat: [UInt8] = [0xbf, 0xba, 0xfe, 0xca]
        put32(1, into: &fat)
        put32(0x0100000c, into: &fat)
        put32(0, into: &fat)
        put64LE(40, into: &fat)
        put64LE(UInt64(slice.count), into: &fat)
        put32(3, into: &fat)
        put32(0, into: &fat)
        fat += slice
        let report = try StaticInspector().inspect(data: Data(fat), fileName: "fat64-little")
        XCTAssertTrue(report.facts.joined().contains("架构切片数量：1"))
    }

    func testRejectsZIPLocalCentralFilenameMismatch() {
        var bytes = [UInt8](makeZIP())
        bytes[30] = 0x58
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "mismatched-name.zip"))
    }

    func testRejectsGNUARNameOffsetOutsideNameTable() {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARRawMember(nameField: "//", payload: Array("control.tar/\n".utf8))
        bytes += makeARRawMember(nameField: "/999", payload: [1, 2])
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "bad-name-offset.deb"))
    }

    func testRejectsGNUARNameWithoutTerminator() {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARRawMember(nameField: "//", payload: Array("control.tar".utf8))
        bytes += makeARRawMember(nameField: "/0", payload: [1, 2])
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "unterminated-name.deb"))
    }

    func testRejectsDuplicateEmptyGNUARNameTables() {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARRawMember(nameField: "//", payload: [])
        bytes += makeARRawMember(nameField: "//", payload: [])
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "duplicate-empty-table.deb"))
    }

    func testRecognizesDylibDependenciesAndRPaths() throws {
        let commands = [
            makeDylibCommand(0x0000000c, path: "@rpath/Frameworks/Example.framework/Example"),
            makeDylibCommand(0x80000018, path: "/usr/lib/libobjc.A.dylib"),
            makeRPathCommand("@executable_path/Frameworks")
        ]
        let report = try StaticInspector().inspect(
            data: Data(makeMachO64(commands: commands)), fileName: "dependencies"
        )
        let facts = report.facts.joined(separator: "\n")
        XCTAssertTrue(facts.contains("LC_LOAD_DYLIB"))
        XCTAssertTrue(facts.contains("@rpath/Frameworks/Example.framework/Example"))
        XCTAssertTrue(facts.contains("LC_LOAD_WEAK_DYLIB"))
        XCTAssertTrue(facts.contains("LC_RPATH"))
        XCTAssertTrue(facts.contains("@executable_path/Frameworks"))
        let analysis = try XCTUnwrap(report.machOAnalysis)
        XCTAssertEqual(analysis.format, .thin)
        XCTAssertEqual(analysis.slices.count, 1)
        XCTAssertEqual(analysis.slices[0].dependencies.first?.loadCommand, "LC_LOAD_DYLIB")
        XCTAssertEqual(analysis.slices[0].dependencies.first?.installName, "@rpath/Frameworks/Example.framework/Example")
        XCTAssertEqual(analysis.slices[0].runtimeSearchPaths, ["@executable_path/Frameworks"])
    }

    func testExtractsBoundedSymbolNameFromLC_SYMTAB() throws {
        let report = try StaticInspector().inspect(
            data: Data(makeSymbolTableMachO64(symbolName: "_WQHDProbeEntry")),
            fileName: "symbols"
        )
        XCTAssertTrue(report.facts.joined().contains("_WQHDProbeEntry"))
        XCTAssertTrue(report.facts.joined().contains("符号表线索"))
        XCTAssertEqual(report.machOAnalysis?.slices.first?.symbols, ["_WQHDProbeEntry"])
    }

    func testRejectsInvalidDylibNameOffset() {
        var command = makeDylibCommand(0x0000000c, path: "libExample.dylib")
        let commandSize = command.count
        let invalidOffset = UInt32(commandSize + 1)
        command[8] = UInt8(invalidOffset & 0xff)
        command[9] = UInt8((invalidOffset >> 8) & 0xff)
        command[10] = UInt8((invalidOffset >> 16) & 0xff)
        command[11] = UInt8((invalidOffset >> 24) & 0xff)
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeMachO64(commands: [command])), fileName: "bad-dylib-offset"
        ))
    }

    func testRejectsSymbolTableOutsideMachOFile() {
        var command: [UInt8] = []
        put32(0x2, into: &command)
        put32(24, into: &command)
        put32(0xfffffff0, into: &command)
        put32(1, into: &command)
        put32(0xfffffff8, into: &command)
        put32(32, into: &command)
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeMachO64(commands: [command])), fileName: "bad-symtab"
        ))
    }

    func testRejectsMisaligned64BitLoadCommand() {
        var command: [UInt8] = []
        put32(0x12345678, into: &command)
        put32(12, into: &command)
        command += [0, 0, 0, 0]
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeMachO64(commands: [command])), fileName: "bad-command-alignment"
        ))
    }

    func testCapsRenderedLoadCommandList() throws {
        let commands = (0..<140).map { _ -> [UInt8] in
            var command: [UInt8] = []
            put32(0x0000001b, into: &command)
            put32(8, into: &command)
            return command
        }
        let report = try StaticInspector().inspect(
            data: Data(makeMachO64(commands: commands)), fileName: "many-commands"
        )
        XCTAssertTrue(report.facts.joined().contains("另有12条命令未展示"))
    }

    func testRejectsControlCharactersInMachOLoadCommandString() {
        let command = makeDylibCommand(0x0000000c, path: "@rpath/evil\u{001B}name.dylib")
        XCTAssertThrowsError(
            try StaticInspector().inspect(data: Data(makeMachO64(commands: [command])), fileName: "control.dylib")
        )
    }

    func testRejectsOversizedLoadCommandString() {
        let command = makeDylibCommand(0x0000000c, path: String(repeating: "A", count: 4097))
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeMachO64(commands: [command])), fileName: "oversized-dylib-name"
        ))
    }


    func testSanitizesControlCharactersInRenderedFilename() throws {
        let report = try StaticInspector().inspect(data: Data([0, 1, 2]), fileName: "safe\nINJECTED\u{001B}[31m")
        XCTAssertEqual(report.fileName, "safeINJECTED[31m")
        XCTAssertFalse(report.renderedText.contains("\nINJECTED"))
        XCTAssertFalse(report.renderedText.contains("\u{001B}"))
    }

    func testReportFilenameIsTruncatedByUnicodeScalarCount() throws {
        let report = try StaticInspector().inspect(
            data: Data([0, 1, 2]), fileName: String(repeating: "a", count: 257)
        )
        XCTAssertEqual(report.fileName.unicodeScalars.count, 256)
    }

    func testReportEncodingRejectsResourceLimitViolations() {
        let report = InspectionReport(
            fileName: "oversized.json",
            byteCount: 0,
            kind: .unknown,
            facts: Array(repeating: "fact", count: 257),
            evidenceLevel: "E0"
        )
        XCTAssertThrowsError(try JSONEncoder().encode(report))
    }

    func testRejectsControlCharactersInDecodedReportFilename() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "safe.zip")
        let original = try JSONEncoder().encode(report)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        object["fileName"] = "unsafe\nname"
        let changed = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertThrowsError(try InspectionReport.decodeValidatedJSON(changed))
    }

    func testRejectsOversizedBSDArchiveMemberName() {
        let longName = Array(repeating: UInt8(ascii: "x"), count: 4097)
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARRawMember(nameField: "#1/4097", payload: longName + [1])
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data(bytes), fileName: "long-name.a"))
    }

    func testCapsRenderedARMemberNames() throws {
        var bytes = Array("!<arch>\n".utf8)
        for index in 0..<140 {
            bytes += makeARMember(name: "member-\(index)", payload: [UInt8(index & 0xff)])
        }
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "many-members.a")
        XCTAssertTrue(report.facts.joined().contains("另有12项未展示"))
    }

    func testStructuredReportHasVersionedStableFindingIDs() throws {
        let first = try StaticInspector().inspect(data: makeZIP(), fileName: "fixture.zip")
        let second = try StaticInspector().inspect(data: makeZIP(), fileName: "fixture.zip")
        XCTAssertEqual(first.schemaVersion, InspectionReport.currentSchemaVersion)
        XCTAssertEqual(first.findings, second.findings)
        XCTAssertFalse(first.findings.isEmpty)
        XCTAssertEqual(first.findings.first?.id, "zip.observation.001")
        XCTAssertTrue(first.findings.allSatisfy { $0.category == "zip" && !$0.message.isEmpty })
    }

    func testStructuredReportJSONRoundTrip() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "fixture.zip")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let first = try encoder.encode(report)
        let decoded = try JSONDecoder().decode(InspectionReport.self, from: first)
        let second = try encoder.encode(decoded)
        XCTAssertEqual(report, decoded)
        XCTAssertEqual(first, second)
    }

    func testOfflineRegressionFixtureCatalogMaintainsStableAnalysisAndExportContracts() throws {
        struct Fixture {
            let id: String
            let fileName: String
            let data: Data
            let expectedKindCode: String?
            let expectedErrorCode: String?
            let expectedArchiveNodeCount: Int?
            let expectedSliceCount: Int?
            let expectedFileType: UInt32?
            let expectedCPUTypes: [UInt32]?
            let expectedDependencyCount: Int?
        }

        var debBytes = Array("!<arch>\n".utf8)
        debBytes += makeARMember(name: "debian-binary", payload: Array("2.0\n".utf8))
        debBytes += makeARMember(name: "control.tar.xz", payload: [1, 2])
        debBytes += makeARMember(name: "data.tar.xz", payload: [3, 4])

        let thinDylib = Data(makeMachO64(commands: [], fileType: 6))
        let dependencyDylib = Data(makeMachO64(
            commands: [makeDylibCommand(0x0000000c, path: "@rpath/Target.dylib")],
            fileType: 6
        ))

        let arm64Slice = makeMachO64(commands: [], cpuType: 0x0100000c, fileType: 6)
        let x86_64Slice = makeMachO64(commands: [], cpuType: 0x01000007, cpuSubtype: 3, fileType: 6)
        var universalBytes: [UInt8] = [0xca, 0xfe, 0xba, 0xbe]
        put32BE(2, into: &universalBytes)
        put32BE(0x0100000c, into: &universalBytes)
        put32BE(0, into: &universalBytes)
        put32BE(48, into: &universalBytes)
        put32BE(UInt32(arm64Slice.count), into: &universalBytes)
        put32BE(2, into: &universalBytes)
        put32BE(0x01000007, into: &universalBytes)
        put32BE(3, into: &universalBytes)
        put32BE(UInt32(48 + arm64Slice.count), into: &universalBytes)
        put32BE(UInt32(x86_64Slice.count), into: &universalBytes)
        put32BE(2, into: &universalBytes)
        universalBytes += arm64Slice + x86_64Slice

        let fixtures = [
            Fixture(
                id: "zip.valid.single-dylib-entry",
                fileName: "sample.zip",
                data: makeZIP(),
                expectedKindCode: "zip",
                expectedErrorCode: nil,
                expectedArchiveNodeCount: 2,
                expectedSliceCount: nil,
                expectedFileType: nil,
                expectedCPUTypes: nil,
                expectedDependencyCount: nil
            ),
            Fixture(
                id: "ar.deb.outer-members",
                fileName: "sample.deb",
                data: Data(debBytes),
                expectedKindCode: "ar",
                expectedErrorCode: nil,
                expectedArchiveNodeCount: 3,
                expectedSliceCount: nil,
                expectedFileType: nil,
                expectedCPUTypes: nil,
                expectedDependencyCount: nil
            ),
            Fixture(
                id: "macho.thin.arm64-dylib",
                fileName: "Plugin.dylib",
                data: thinDylib,
                expectedKindCode: "macho",
                expectedErrorCode: nil,
                expectedArchiveNodeCount: nil,
                expectedSliceCount: 1,
                expectedFileType: 6,
                expectedCPUTypes: [0x0100000c],
                expectedDependencyCount: 0
            ),
            Fixture(
                id: "macho.universal.arm64-x86_64-dylib",
                fileName: "UniversalPlugin.dylib",
                data: Data(universalBytes),
                expectedKindCode: "universal_macho",
                expectedErrorCode: nil,
                expectedArchiveNodeCount: nil,
                expectedSliceCount: 2,
                expectedFileType: 6,
                expectedCPUTypes: [0x0100000c, 0x01000007],
                expectedDependencyCount: 0
            ),
            Fixture(
                id: "macho.dylib.load-dependency",
                fileName: "Source.dylib",
                data: dependencyDylib,
                expectedKindCode: "macho",
                expectedErrorCode: nil,
                expectedArchiveNodeCount: nil,
                expectedSliceCount: 1,
                expectedFileType: 6,
                expectedCPUTypes: [0x0100000c],
                expectedDependencyCount: 1
            ),
            Fixture(
                id: "zip.invalid.path-traversal",
                fileName: "traversal.zip",
                data: makeMultiEntryZIP(["../escape.dylib"]),
                expectedKindCode: nil,
                expectedErrorCode: "malformed",
                expectedArchiveNodeCount: nil,
                expectedSliceCount: nil,
                expectedFileType: nil,
                expectedCPUTypes: nil,
                expectedDependencyCount: nil
            ),
            Fixture(
                id: "zip.invalid.overlapping-local-ranges",
                fileName: "overlap.zip",
                data: makeOverlappingLocalRangesZIP(),
                expectedKindCode: nil,
                expectedErrorCode: "malformed",
                expectedArchiveNodeCount: nil,
                expectedSliceCount: nil,
                expectedFileType: nil,
                expectedCPUTypes: nil,
                expectedDependencyCount: nil
            )
        ]

        XCTAssertEqual(Set(fixtures.map(\.id)).count, fixtures.count, "Fixture IDs must be unique.")
        for fixture in fixtures {
            if let expectedErrorCode = fixture.expectedErrorCode {
                XCTAssertThrowsError(
                    try StaticInspector().inspect(data: fixture.data, fileName: fixture.fileName),
                    fixture.id
                ) { error in
                    XCTAssertEqual((error as? StaticInspectionError)?.code, expectedErrorCode, fixture.id)
                }
                continue
            }

            let report = try StaticInspector().inspect(data: fixture.data, fileName: fixture.fileName)
            XCTAssertEqual(report.kind.code, fixture.expectedKindCode, fixture.id)
            if let expectedNodeCount = fixture.expectedArchiveNodeCount {
                XCTAssertEqual(report.archiveTree?.nodes.count, expectedNodeCount, fixture.id)
            }
            if let expectedSliceCount = fixture.expectedSliceCount {
                XCTAssertEqual(report.machOAnalysis?.slices.count, expectedSliceCount, fixture.id)
            }
            if let expectedFileType = fixture.expectedFileType {
                XCTAssertTrue(report.machOAnalysis?.slices.allSatisfy { $0.fileType == expectedFileType } == true, fixture.id)
            }
            if let expectedCPUTypes = fixture.expectedCPUTypes {
                XCTAssertEqual(report.machOAnalysis?.slices.map(\.cpuType), expectedCPUTypes, fixture.id)
            }
            if let expectedDependencyCount = fixture.expectedDependencyCount {
                let actual = report.machOAnalysis?.slices.reduce(0) { $0 + $1.dependencies.count }
                XCTAssertEqual(actual, expectedDependencyCount, fixture.id)
            }

            if fixture.id == "ar.deb.outer-members" {
                let references = report.evidenceIndex?.references ?? []
                XCTAssertTrue(
                    references.contains { $0.basis == .archiveMemberName && $0.observedValue == "debian-binary" },
                    "Extensionless ar members must retain member-name evidence."
                )
                XCTAssertFalse(
                    references.contains { $0.basis == .archivePathExtension && $0.observedValue.isEmpty },
                    "An absent extension must not be represented as empty extension evidence."
                )
            }

            let firstJSON = try InspectionReportExporter.encodeJSON(report)
            let secondJSON = try InspectionReportExporter.encodeJSON(report)
            XCTAssertEqual(firstJSON, secondJSON, "\(fixture.id): JSON must be deterministic.")
            XCTAssertEqual(try InspectionReport.decodeValidatedJSON(firstJSON), report, "\(fixture.id): JSON round trip.")
            let firstMarkdown = try InspectionReportExporter.renderMarkdown(report)
            XCTAssertEqual(
                firstMarkdown,
                try InspectionReportExporter.renderMarkdown(report),
                "\(fixture.id): Markdown must be deterministic."
            )
            XCTAssertTrue(firstMarkdown.contains("WQHD离线静态分析报告"), fixture.id)
        }
    }

    func testRejectsOversizedReportJSONBeforeDecoding() {
        let data = Data(repeating: 0x20, count: 8 * 1024 * 1024 + 1)
        XCTAssertThrowsError(try InspectionReport.decodeValidatedJSON(data)) { error in
            XCTAssertEqual((error as? StaticInspectionError)?.code, "input_too_large")
        }
    }

    func testRejectsReportJSONWithExcessiveNesting() {
        let nested = String(repeating: "[", count: 33) + "0" + String(repeating: "]", count: 33)
        XCTAssertThrowsError(try InspectionReport.decodeValidatedJSON(Data(nested.utf8)))
    }

    func testRejectsReportJSONWithInconsistentFactsAndFindings() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "schema.json")
        let original = try JSONEncoder().encode(report)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        object["facts"] = ["tampered observation"]
        let changed = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertThrowsError(try InspectionReport.decodeValidatedJSON(changed))
    }

    func testRejectsUnknownReportSchemaVersions() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "schema.json")
        let original = try JSONEncoder().encode(report)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])

        for version in [0, InspectionReport.currentSchemaVersion + 1] {
            var changed = object
            changed["schemaVersion"] = version
            let data = try JSONSerialization.data(withJSONObject: changed, options: [.sortedKeys])
            XCTAssertThrowsError(try InspectionReport.decodeValidatedJSON(data)) { error in
                XCTAssertEqual((error as? StaticInspectionError)?.code, "unsupported")
            }
        }
    }

    func testStableInspectionErrorCodes() {
        let oversized = StaticInspector(maximumInputBytes: 1)
        XCTAssertThrowsError(try oversized.inspect(data: Data([1, 2]), fileName: "large")) { error in
            XCTAssertEqual((error as? StaticInspectionError)?.code, "input_too_large")
        }
        XCTAssertThrowsError(try StaticInspector().inspect(data: Data([0xcf, 0xfa, 0xed, 0xfe]), fileName: "short")) { error in
            XCTAssertEqual((error as? StaticInspectionError)?.code, "truncated")
        }
        XCTAssertThrowsError(try StaticInspector().inspect(data: makeZIP(name: "../escape"), fileName: "bad.zip")) { error in
            XCTAssertEqual((error as? StaticInspectionError)?.code, "malformed")
        }
    }

    func testZIPArchiveTreeBuildsImplicitDirectoriesAndPreservesMetadata() throws {
        let data = makeMultiEntryZIP([
            "Payload/Frameworks/Example.dylib",
            "Payload/Info.plist"
        ])
        let report = try StaticInspector().inspect(data: data, fileName: "tree.zip")
        let tree = try XCTUnwrap(report.archiveTree)
        XCTAssertEqual(tree.format, .zip)
        XCTAssertEqual(tree.schemaVersion, ArchiveTree.currentSchemaVersion)

        let payload = try XCTUnwrap(tree.nodes.first(where: { $0.path == "Payload" }))
        XCTAssertEqual(payload.kind, .directory)
        XCTAssertTrue(payload.isImplicit)
        let frameworks = try XCTUnwrap(tree.nodes.first(where: { $0.path == "Payload/Frameworks" }))
        XCTAssertEqual(frameworks.parentPath, "Payload")
        XCTAssertTrue(frameworks.isImplicit)
        let dylib = try XCTUnwrap(tree.nodes.first(where: { $0.path == "Payload/Frameworks/Example.dylib" }))
        XCTAssertEqual(dylib.parentPath, "Payload/Frameworks")
        XCTAssertEqual(dylib.kind, .file)
        XCTAssertEqual(dylib.sourceIndex, 0)
        XCTAssertEqual(dylib.compressionMethod, 0)
        XCTAssertEqual(dylib.compressedByteCount, 0)
        XCTAssertEqual(dylib.uncompressedByteCount, 0)
        XCTAssertEqual(dylib.isEncrypted, false)
        XCTAssertEqual(dylib.fileClassification?.kind, .dynamicLibraryCandidate)
        XCTAssertEqual(dylib.fileClassification?.basis, .pathExtension)
        XCTAssertEqual(dylib.fileClassification?.observedValue, "dylib")
        XCTAssertTrue(tree.scopeDescription.contains("仅依据路径后缀推断"))
        XCTAssertTrue(tree.scopeDescription.contains("未解压"))
    }

    func testZIPArchiveTreeExplicitDirectoryReplacesImplicitNode() throws {
        let data = makeMultiEntryZIP([
            "Payload/Frameworks/Example.dylib",
            "Payload/",
            "Payload/Frameworks/"
        ])
        let tree = try XCTUnwrap(StaticInspector().inspect(data: data, fileName: "dirs.zip").archiveTree)
        let payload = try XCTUnwrap(tree.nodes.first(where: { $0.path == "Payload" }))
        let frameworks = try XCTUnwrap(tree.nodes.first(where: { $0.path == "Payload/Frameworks" }))
        XCTAssertFalse(payload.isImplicit)
        XCTAssertFalse(frameworks.isImplicit)
        XCTAssertEqual(payload.kind, .directory)
        XCTAssertEqual(frameworks.kind, .directory)
    }

    func testEncryptedZIPArchiveTreeOnlyMarksEncryptionMetadata() throws {
        var bytes = [UInt8](makeZIP())
        let centralOffset = 30 + "Payload/Test.dylib".utf8.count
        bytes[6] = 1
        bytes[centralOffset + 8] = 1
        let tree = try XCTUnwrap(StaticInspector().inspect(
            data: Data(bytes), fileName: "encrypted-tree.zip"
        ).archiveTree)
        let file = try XCTUnwrap(tree.nodes.first(where: { $0.path == "Payload/Test.dylib" }))
        XCTAssertEqual(file.isEncrypted, true)
    }

    func testARDebTreeListsOnlyOuterMembersWithoutUnpackingNestedTar() throws {
        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARMember(name: "debian-binary", payload: Array("2.0\n".utf8))
        bytes += makeARMember(name: "control.tar.xz", payload: [0x1f, 0x8b, 0x08, 0x00])
        bytes += makeARMember(name: "data.tar.xz", payload: [0xfd, 0x37, 0x7a, 0x58])
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "sample.deb")
        let tree = try XCTUnwrap(report.archiveTree)
        XCTAssertEqual(tree.format, .ar)
        XCTAssertEqual(tree.nodes.map(\.path), ["debian-binary", "control.tar.xz", "data.tar.xz"])
        XCTAssertTrue(tree.nodes.allSatisfy { $0.kind == .archiveMember && $0.parentPath == nil })
        XCTAssertEqual(tree.nodes[1].uncompressedByteCount, 4)
        XCTAssertEqual(tree.nodes[1].fileClassification?.kind, .nestedArchiveCandidate)
        XCTAssertEqual(tree.nodes[1].fileClassification?.basis, .pathExtension)
        XCTAssertEqual(tree.nodes[1].fileClassification?.observedValue, "xz")
        XCTAssertTrue(tree.scopeDescription.contains("未读取成员内容"))
        XCTAssertTrue(tree.scopeDescription.contains("未解包"))
    }

    func testArchiveTreeIsIncludedInValidatedJSONRoundTrip() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "tree-roundtrip.zip")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let encoded = try encoder.encode(report)
        let decoded = try InspectionReport.decodeValidatedJSON(encoded)
        XCTAssertEqual(decoded.archiveTree, report.archiveTree)
        XCTAssertEqual(try encoder.encode(decoded), encoded)
    }

    func testArchiveTreeLegacyNodeWithoutFileClassificationStillDecodes() throws {
        let json = """
        {"schemaVersion":1,"format":"zip","scopeDescription":"仅列出ZIP条目结构与中央目录元数据；未解压、未读取条目内容。","nodes":[
          {"id":"zip:Payload","path":"Payload","parentPath":null,"kind":"directory","isImplicit":true,"sourceIndex":null,"compressedByteCount":null,"uncompressedByteCount":null,"compressionMethod":null,"isEncrypted":null},
          {"id":"zip:Payload/Legacy.dylib","path":"Payload/Legacy.dylib","parentPath":"Payload","kind":"file","isImplicit":false,"sourceIndex":0,"compressedByteCount":1,"uncompressedByteCount":1,"compressionMethod":0,"isEncrypted":false}
        ]}
        """
        let legacy = try JSONDecoder().decode(ArchiveTree.self, from: Data(json.utf8))
        XCTAssertNil(legacy.nodes.last?.fileClassification)
        XCTAssertNoThrow(try legacy.validate())
    }

    func testMachOAnalysisRejectsInvalidCStringRecordIndexesAndBudgets() throws {
        let valid = MachOSliceAnalysis(
            cpuType: 0x0100000c, cpuSubtype: 0, fileType: 6, is64Bit: true,
            byteOrder: .littleEndian, loadCommandCount: 0, dependencies: [],
            runtimeSearchPaths: [], symbols: [],
            stringLiterals: [
                MachOStringLiteral(sectionName: "__cstring", sectionIndex: 0, recordIndex: 0, fileOffset: 100, value: "A"),
                MachOStringLiteral(sectionName: "__cstring", sectionIndex: 0, recordIndex: 1, fileOffset: 102, value: "B")
            ]
        )
        XCTAssertNoThrow(try MachOAnalysis(format: .thin, slices: [valid]))
        let duplicateIndex = MachOSliceAnalysis(
            cpuType: 0x0100000c, cpuSubtype: 0, fileType: 6, is64Bit: true,
            byteOrder: .littleEndian, loadCommandCount: 0, dependencies: [],
            runtimeSearchPaths: [], symbols: [],
            stringLiterals: [
                MachOStringLiteral(sectionName: "__cstring", sectionIndex: 0, recordIndex: 0, fileOffset: 100, value: "A"),
                MachOStringLiteral(sectionName: "__cstring", sectionIndex: 0, recordIndex: 0, fileOffset: 102, value: "B")
            ]
        )
        XCTAssertThrowsError(try MachOAnalysis(format: .thin, slices: [duplicateIndex]))
        let oversized = MachOSliceAnalysis(
            cpuType: 0x0100000c, cpuSubtype: 0, fileType: 6, is64Bit: true,
            byteOrder: .littleEndian, loadCommandCount: 0, dependencies: [],
            runtimeSearchPaths: [], symbols: [],
            stringLiterals: [
                MachOStringLiteral(sectionName: "__cstring", sectionIndex: 0, recordIndex: 0,
                                   fileOffset: 100, value: String(repeating: "A", count: 1024)),
                MachOStringLiteral(sectionName: "__cstring", sectionIndex: 0, recordIndex: 1,
                                   fileOffset: 1125, value: String(repeating: "B", count: 1024))
            ]
        )
        XCTAssertNoThrow(try MachOAnalysis(format: .thin, slices: [oversized]))
    }

    func testMachOAnalysisIsIncludedInValidatedJSONRoundTrip() throws {
        let report = try StaticInspector().inspect(
            data: Data(makeSymbolTableMachO64(symbolName: "_StructuredEntry")), fileName: "structured.dylib"
        )
        let encoded = try JSONEncoder().encode(report)
        let decoded = try InspectionReport.decodeValidatedJSON(encoded)
        XCTAssertEqual(decoded.machOAnalysis, report.machOAnalysis)
        XCTAssertEqual(decoded.machOAnalysis?.slices.first?.symbols, ["_StructuredEntry"])
    }

    func testLegacyReportWithoutMachOAnalysisStillDecodes() throws {
        let report = try StaticInspector().inspect(data: Data([0, 1, 2]), fileName: "legacy.bin")
        let data = try JSONEncoder().encode(report)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "machOAnalysis")
        object.removeValue(forKey: "evidenceIndex")
        let legacy = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let decoded = try InspectionReport.decodeValidatedJSON(legacy)
        XCTAssertNil(decoded.machOAnalysis)
        XCTAssertNil(decoded.evidenceIndex)
    }

    func testEvidenceIndexLocatesArchivePathExtensionAndPreservesUncertainty() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "evidence.zip")
        let reference = try XCTUnwrap(report.evidenceIndex?.references.first(where: {
            $0.basis == .archivePathExtension
        }))
        XCTAssertEqual(reference.subject, "archive.fileClassification")
        XCTAssertEqual(reference.observedValue, "dylib")
        XCTAssertEqual(reference.location.archivePath, "Payload/Test.dylib")
        XCTAssertEqual(reference.location.archiveSourceIndex, 0)
        XCTAssertEqual(reference.level, .e0)
        XCTAssertTrue(reference.limitation.contains("未读取条目内容"))
        XCTAssertNoThrow(try report.evidenceIndex?.validate(archiveTree: report.archiveTree, machOAnalysis: report.machOAnalysis))
    }

    func testEvidenceIndexLocatesMachODependencyBySliceAndRecord() throws {
        let bytes = makeMachO64(commands: [
            makeDylibCommand(0x0000000c, path: "@rpath/libEvidence.dylib")
        ])
        let report = try StaticInspector().inspect(data: Data(bytes), fileName: "evidence.dylib")
        let reference = try XCTUnwrap(report.evidenceIndex?.references.first(where: {
            $0.basis == .machOLoadCommand
        }))
        XCTAssertEqual(reference.subject, "machO.dependency")
        XCTAssertEqual(reference.observedValue, "@rpath/libEvidence.dylib")
        XCTAssertEqual(reference.location.sliceIndex, 0)
        XCTAssertEqual(reference.location.recordIndex, 0)
        XCTAssertTrue(reference.limitation.contains("不证明"))
        XCTAssertNoThrow(try report.evidenceIndex?.validate(archiveTree: report.archiveTree, machOAnalysis: report.machOAnalysis))
    }

    func testEvidenceIndexRoundTripsAndRejectsMismatchedSource() throws {
        let report = try StaticInspector().inspect(data: makeZIP(), fileName: "evidence-roundtrip.zip")
        let encoded = try JSONEncoder().encode(report)
        let decoded = try InspectionReport.decodeValidatedJSON(encoded)
        XCTAssertEqual(decoded.evidenceIndex, report.evidenceIndex)

        let original = try XCTUnwrap(report.evidenceIndex)
        let changedReference = InspectionEvidenceReference(
            id: original.references[0].id,
            subject: original.references[0].subject,
            basis: original.references[0].basis,
            level: original.references[0].level,
            observedValue: "plist",
            limitation: original.references[0].limitation,
            location: original.references[0].location
        )
        let tampered = try InspectionEvidenceIndex(
            references: [changedReference],
            omittedReferenceCount: original.omittedReferenceCount
        )
        XCTAssertThrowsError(try tampered.validate(archiveTree: report.archiveTree, machOAnalysis: report.machOAnalysis))
    }

    func testEvidenceIndexCapsReferencesAndCountsOmissions() throws {
        let slices = (0..<64).map { index in
            MachOSliceAnalysis(
                cpuType: UInt32(index + 1),
                cpuSubtype: 0,
                fileType: 6,
                is64Bit: true,
                byteOrder: .littleEndian,
                loadCommandCount: 0,
                dependencies: [],
                runtimeSearchPaths: [],
                symbols: (0..<64).map { "_symbol_\(index)_\($0)" }
            )
        }
        let analysis = try MachOAnalysis(format: .universal, slices: slices)
        let index = InspectionEvidenceIndex.build(archiveTree: nil, machOAnalysis: analysis)
        XCTAssertEqual(index.references.count, InspectionEvidenceIndex.maximumReferenceCount)
        XCTAssertGreaterThan(index.omittedReferenceCount, 0)
        XCTAssertNoThrow(try index.validate(archiveTree: nil, machOAnalysis: analysis))
    }


    func testExtractsBoundedCStringLiteralsAndBuildsE0FeatureHints() throws {
        let report = try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: Array("https://example.test\0NSUserDefaults\0".utf8))),
            fileName: "strings.dylib"
        )
        let literals = try XCTUnwrap(report.machOAnalysis?.slices.first?.stringLiterals)
        XCTAssertEqual(literals.map(\.value), ["https://example.test", "NSUserDefaults"])
        XCTAssertTrue(literals.allSatisfy { $0.sectionName == "__cstring" && $0.fileOffset >= 184 })
        let stringEvidence = try XCTUnwrap(report.evidenceIndex?.references.filter { $0.basis == .machOCStringLiteral })
        XCTAssertEqual(stringEvidence.count, 2)
        XCTAssertTrue(stringEvidence.allSatisfy { $0.level == .e0 && $0.location.sliceIndex == 0 })
        let hints = try XCTUnwrap(report.staticFeatureHints)
        XCTAssertTrue(hints.hints.contains { $0.domain == .networking && $0.basis == .stringLiteral })
        XCTAssertTrue(hints.hints.contains { $0.domain == .preferences && $0.basis == .stringLiteral })
        XCTAssertTrue(hints.hints.allSatisfy { $0.level == .e0 && !$0.evidenceReferenceIDs.isEmpty })
        XCTAssertTrue(report.renderedText.contains("不代表功能已执行或可生效"))
    }

    func testUniversalMachOExtractsCStringPerSliceWithoutCrossSliceReads() throws {
        let first = makeCStringMachO64(payload: Array("https://one.test\0".utf8), cpu: 0x0100000c)
        let second = makeCStringMachO64(payload: Array("NSUserDefaults\0".utf8), cpu: 0x01000007)
        let firstOffset = 48
        let secondOffset = (firstOffset + first.count + 3) & ~3
        var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbe]
        put32BE(2, into: &fat)
        put32BE(0x0100000c, into: &fat); put32BE(0, into: &fat)
        put32BE(UInt32(firstOffset), into: &fat); put32BE(UInt32(first.count), into: &fat); put32BE(2, into: &fat)
        put32BE(0x01000007, into: &fat); put32BE(0, into: &fat)
        put32BE(UInt32(secondOffset), into: &fat); put32BE(UInt32(second.count), into: &fat); put32BE(2, into: &fat)
        fat += Array(repeating: 0, count: firstOffset - fat.count)
        fat += first
        fat += Array(repeating: 0, count: secondOffset - fat.count)
        fat += second
        let report = try StaticInspector().inspect(data: Data(fat), fileName: "universal.dylib")
        XCTAssertEqual(report.machOAnalysis?.slices.count, 2)
        XCTAssertEqual(report.machOAnalysis?.slices[0].stringLiterals?.map(\.value), ["https://one.test"])
        XCTAssertEqual(report.machOAnalysis?.slices[1].stringLiterals?.map(\.value), ["NSUserDefaults"])
        let evidence = report.evidenceIndex?.references.filter { $0.basis == .machOCStringLiteral } ?? []
        XCTAssertEqual(evidence.map { $0.location.sliceIndex }, [0, 1])
    }

    func testCStringSectionRejectsMissingNULTerminatorAndOutOfBoundsRange() {
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: Array("unterminated".utf8))),
            fileName: "bad-strings"
        ))
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: [65, 0], sectionOffsetOverride: UInt32.max)),
            fileName: "out-of-range"
        ))
    }

    func testCStringSectionRequiresCStringTypeAndOwningSegmentFileRange() {
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: [65, 0], sectionFlagsOverride: 0)),
            fileName: "wrong-section-type"
        ))
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: [65, 0], segmentFileSizeOverride: 184)),
            fileName: "outside-owning-segment"
        ))
        XCTAssertThrowsError(try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: [65, 0], segmentFileOffsetOverride: 185)),
            fileName: "before-owning-segment"
        ))
    }

    func testOrdinaryCStringDoesNotCreateFeatureHintAndLegacyReportRemainsDecodable() throws {
        let report = try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: Array("ordinary text\0".utf8))),
            fileName: "ordinary"
        )
        XCTAssertTrue(try XCTUnwrap(report.staticFeatureHints).hints.isEmpty)
        let encoded = try JSONEncoder().encode(report)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "staticFeatureHints")
        let legacy = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertNoThrow(try InspectionReport.decodeValidatedJSON(legacy))
    }

    func testCStringNonUTF8IsSkippedAndCountedWithoutLossyReplacement() throws {
        let report = try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: [0xff, 0xfe, 0, 65, 66, 0])),
            fileName: "non-utf8"
        )
        let slice = try XCTUnwrap(report.machOAnalysis?.slices.first)
        XCTAssertEqual(slice.stringLiterals?.map(\.value), ["AB"])
        XCTAssertEqual(slice.omittedStringLiteralCount, 1)
    }

    func testStaticFeatureHintRejectsForgedRuleAndEvidenceReference() throws {
        let report = try StaticInspector().inspect(
            data: Data(makeCStringMachO64(payload: Array("https://example.test\0".utf8))),
            fileName: "hint-forgery"
        )
        let encoded = try JSONEncoder().encode(report)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for mutation in ["rule", "evidence"] {
            var changed = original
            var index = try XCTUnwrap(changed["staticFeatureHints"] as? [String: Any])
            var hints = try XCTUnwrap(index["hints"] as? [[String: Any]])
            var first = try XCTUnwrap(hints.first)
            if mutation == "rule" { first["ruleID"] = "invented.rule" }
            else { first["evidenceReferenceIDs"] = ["evidence.9999"] }
            hints[0] = first
            index["hints"] = hints
            changed["staticFeatureHints"] = index
            let data = try JSONSerialization.data(withJSONObject: changed, options: [.sortedKeys])
            XCTAssertThrowsError(try InspectionReport.decodeValidatedJSON(data))
        }
    }

    func testInspectionReportExporterProducesDeterministicJSONAndEvidenceRichMarkdown() throws {
        let command = makeDylibCommand(0x0000000c, path: "/System/Library/Frameworks/Network.framework/Network")
        let report = try StaticInspector().inspect(
            data: Data(makeMachO64(commands: [command])),
            fileName: "Network.dylib"
        )
        let firstJSON = try InspectionReportExporter.encodeJSON(report)
        let secondJSON = try InspectionReportExporter.encodeJSON(report)
        XCTAssertEqual(firstJSON, secondJSON)
        XCTAssertEqual(try InspectionReport.decodeValidatedJSON(firstJSON), report)

        let markdown = try InspectionReportExporter.renderMarkdown(report)
        XCTAssertTrue(markdown.contains("## 证据索引"))
        XCTAssertTrue(markdown.contains("evidence\\."))
        XCTAssertTrue(markdown.contains("## 静态功能候选线索"))
        XCTAssertTrue(markdown.contains("E0"))
        XCTAssertTrue(markdown.contains("不证明插件已加载"))
        XCTAssertTrue(markdown.contains("不验证运行时加载"))
    }

    func testInspectionReportMarkdownEscapesInjectedHeadingsAndControlCharacters() throws {
        let report = InspectionReport(
            fileName: "plugin[one].dylib",
            byteCount: 3,
            kind: .unknown,
            facts: ["first line\n## forged heading\u{001B}[31m"],
            evidenceLevel: "E0"
        )
        let markdown = try InspectionReportExporter.renderMarkdown(report)
        XCTAssertTrue(markdown.contains("first line \\#\\# forged heading\\[31m"))
        XCTAssertFalse(markdown.contains("\n## forged heading"))
    }

    func testInspectionReportExporterSupportsLegacyReportsWithoutEvidenceIndexes() throws {
        let report = InspectionReport(
            fileName: "legacy.bin",
            byteCount: 1,
            kind: .unknown,
            facts: ["legacy observation"],
            evidenceLevel: "E0"
        )
        let currentJSON = try JSONEncoder().encode(report)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: currentJSON) as? [String: Any])
        object.removeValue(forKey: "evidenceIndex")
        object.removeValue(forKey: "staticFeatureHints")
        let legacyJSON = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let legacyReport = try InspectionReport.decodeValidatedJSON(legacyJSON)
        XCTAssertNil(legacyReport.evidenceIndex)
        XCTAssertNil(legacyReport.staticFeatureHints)
        let markdown = try InspectionReportExporter.renderMarkdown(legacyReport)
        XCTAssertTrue(markdown.contains("此旧版报告未包含结构化证据索引"))
        XCTAssertTrue(markdown.contains("此旧版报告未包含功能线索索引"))
        XCTAssertNoThrow(try InspectionReportExporter.encodeJSON(legacyReport))
    }

    func testPluginMaterialSetExporterIncludesDependencyCandidatesAndNestedReports() throws {
        let sourceCommand = makeDylibCommand(0x0000000c, path: "@rpath/Target.dylib")
        let sourceReport = try StaticInspector().inspect(
            data: Data(makeMachO64(commands: [sourceCommand])),
            fileName: "Source.dylib"
        )
        let targetReport = try StaticInspector().inspect(
            data: Data(makeMachO64(commands: [])),
            fileName: "Target.dylib"
        )
        let analysis = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "source", logicalPath: "Source.dylib", report: sourceReport),
            PluginMaterialFile(id: "target", logicalPath: "Frameworks/Target.dylib", report: targetReport)
        ])
        let firstJSON = try InspectionReportExporter.encodeJSON(analysis)
        XCTAssertEqual(firstJSON, try InspectionReportExporter.encodeJSON(analysis))
        XCTAssertEqual(try PluginMaterialSetAnalysis.decodeValidatedJSON(firstJSON), analysis)

        let markdown = try InspectionReportExporter.renderMarkdown(analysis)
        XCTAssertTrue(markdown.contains("WQHD插件材料集离线分析报告"))
        XCTAssertTrue(markdown.contains("source"))
        XCTAssertTrue(markdown.contains("target"))
        XCTAssertTrue(markdown.contains("@rpath/Target\\.dylib"))
        XCTAssertTrue(markdown.contains("uniqueBasenameCandidate"))
        XCTAssertTrue(markdown.contains("不证明依赖会被加载"))
    }

}
