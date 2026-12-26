import Foundation
import Testing
@testable import WispCore

@Suite("DNSRecordParser")
struct DNSRecordParserTests {
    private func wireName(_ name: String) -> Data {
        if name == "." { return Data([0]) }
        var data = Data()
        for label in name.split(separator: ".") {
            let bytes = Array(label.utf8)
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        data.append(0)
        return data
    }

    private func uint16Bytes(_ value: UInt16) -> [UInt8] {
        [UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
    }

    @Test("Parses wire-format SRV RDATA including root target")
    func parsesSRVRData() {
        var rdata = Data()
        rdata.append(contentsOf: uint16Bytes(10))
        rdata.append(contentsOf: uint16Bytes(20))
        rdata.append(contentsOf: uint16Bytes(993))
        rdata.append(wireName("imap.example.com"))

        let record = DNSRecordParser.parseSRV(rdata: rdata)
        #expect(record == SRVRecord(priority: 10, weight: 20, port: 993, target: "imap.example.com"))

        var rootRData = Data()
        rootRData.append(contentsOf: uint16Bytes(0))
        rootRData.append(contentsOf: uint16Bytes(0))
        rootRData.append(contentsOf: uint16Bytes(0))
        rootRData.append(0)
        #expect(DNSRecordParser.parseSRV(rdata: rootRData) == SRVRecord(priority: 0, weight: 0, port: 0, target: "."))

        // Truncated SRV RDATA is rejected.
        #expect(DNSRecordParser.parseSRV(rdata: Data([0, 1, 0, 2, 0])) == nil)
    }

    @Test("Parses wire-format MX RDATA and rejects truncated input")
    func parsesMXRData() {
        var rdata = Data()
        rdata.append(contentsOf: uint16Bytes(5))
        rdata.append(wireName("ASPMX.L.GOOGLE.COM"))

        let record = DNSRecordParser.parseMX(rdata: rdata)
        #expect(record == MXRecord(preference: 5, exchange: "aspmx.l.google.com"))

        #expect(DNSRecordParser.parseMX(rdata: Data([0, 10])) == nil)
    }

    @Test("Parses compressed DNS domain name and rejects pointer cycles")
    func parsesCompressedNameAndRejectsCycles() {
        // Offset 0: example.com\0
        var packet = wireName("example.com")
        let targetOffset = packet.count
        // Offset 13: imap + pointer to offset 0 (0xC0, 0x00)
        packet.append(4)
        packet.append(contentsOf: "imap".utf8)
        packet.append(contentsOf: [0xC0, 0x00])

        let parsed = DNSRecordParser.parseDomainName(in: packet, at: targetOffset)
        #expect(parsed?.name == "imap.example.com")
        #expect(parsed?.nextOffset == packet.count)

        // Self-pointing compression loop.
        let loopPacket = Data([0xC0, 0x00])
        #expect(DNSRecordParser.parseDomainName(in: loopPacket, at: 0) == nil)
    }

    @Test("Sorts SRV by lowest priority then highest weight and filters dot targets")
    func sortsAndFiltersSRV() {
        let records = [
            SRVRecord(priority: 20, weight: 100, port: 993, target: "slow.example.com"),
            SRVRecord(priority: 10, weight: 10, port: 993, target: "light.example.com"),
            SRVRecord(priority: 0, weight: 0, port: 0, target: "."),
            SRVRecord(priority: 10, weight: 50, port: 993, target: "heavy.example.com"),
            SRVRecord(priority: 5, weight: 1, port: 993, target: "   "),
        ]

        let sorted = DNSRecordParser.selectSRV(from: records)
        #expect(sorted.map(\.target) == [
            "heavy.example.com",
            "light.example.com",
            "slow.example.com",
        ])
    }

    @Test("Sorts MX by lowest preference and filters dot exchanges")
    func sortsAndFiltersMX() {
        let records = [
            MXRecord(preference: 20, exchange: "mx2.example.com"),
            MXRecord(preference: 0, exchange: "."),
            MXRecord(preference: 10, exchange: "mx1.example.com"),
        ]

        let sorted = DNSRecordParser.selectMX(from: records)
        #expect(sorted.map(\.exchange) == ["mx1.example.com", "mx2.example.com"])
    }

    @Test("Rejects wire labels containing embedded dots")
    func rejectsDotInsideWireLabel() {
        var data = Data([7])
        data.append(contentsOf: "a.b.com".utf8)
        data.append(0)
        #expect(DNSRecordParser.parseDomainName(in: data, at: 0) == nil)

        var srv = Data([0, 10, 0, 5, 0x03, 0xE1])
        srv.append(data)
        #expect(DNSRecordParser.parseSRV(rdata: srv) == nil)
    }
}
