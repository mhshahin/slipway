import Foundation
import Testing
@testable import SlipwayKit

@Suite("DNS messages")
struct DNSMessageTests {
    @Test func queryEncodesLabels() throws {
        let query = try DNSMessage.query("a.example.com.", id: 0x1234)
        #expect([UInt8](query) == [0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0,
                                   1, 97, 7, 101, 120, 97, 109, 112, 108, 101, 3, 99, 111, 109, 0, 0, 1, 0, 1])
        #expect(throws: DNSMessage.Failure.self) { try DNSMessage.query("bad..name", id: 1) }
    }

    @Test func readsARecordsAfterCNAME() throws {
        var response = try [UInt8](DNSMessage.query("a.example.com", id: 7))
        response[2] = 0x81; response[3] = 0x80
        response[7] = 3
        // CNAME a.example.com -> b.example.com (compressed pointers)
        response += [0xC0, 12, 0, 5, 0, 1, 0, 0, 0, 60, 0, 4, 1, 98, 0xC0, 14]
        response += [0xC0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 203, 0, 113, 9]
        response += [0xC0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 203, 0, 113, 10]
        #expect(try DNSMessage.addresses(in: Data(response), id: 7) == ["203.0.113.9", "203.0.113.10"])
        #expect(throws: DNSMessage.Failure.self) { try DNSMessage.addresses(in: Data(response), id: 8) }
        #expect(throws: DNSMessage.Failure.self) { try DNSMessage.addresses(in: Data(response.prefix(40)), id: 7) }
    }
}
