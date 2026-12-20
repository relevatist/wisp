import Foundation
import NIOCore
import NIOEmbedded
import Testing
@testable import WispCore

@Suite("NIOTransportHelpers")
struct TransportHelpersTests {
    @Test("Identifies IP literals and omits SNI hostname for them")
    func sniAndIPDetection() {
        #expect(NIOTransportHelpers.isIPAddress("127.0.0.1"))
        #expect(NIOTransportHelpers.isIPAddress("::1"))
        #expect(NIOTransportHelpers.isIPAddress("[::1]"))
        #expect(NIOTransportHelpers.isIPAddress("192.168.1.10"))
        #expect(!NIOTransportHelpers.isIPAddress("localhost"))
        #expect(!NIOTransportHelpers.isIPAddress("imap.gmail.com"))

        #expect(NIOTransportHelpers.sniServerHostname(for: "127.0.0.1") == nil)
        #expect(NIOTransportHelpers.sniServerHostname(for: "::1") == nil)
        #expect(NIOTransportHelpers.sniServerHostname(for: "[::1]") == nil)
        #expect(NIOTransportHelpers.sniServerHostname(for: "localhost") == "localhost")
        #expect(NIOTransportHelpers.sniServerHostname(for: "imap.gmail.com") == "imap.gmail.com")
    }

    @Test("Identifies loopback hosts only")
    func loopbackDetection() {
        #expect(NIOTransportHelpers.isLoopbackHost("127.0.0.1"))
        #expect(NIOTransportHelpers.isLoopbackHost("127.0.0.2"))
        #expect(NIOTransportHelpers.isLoopbackHost("::1"))
        #expect(NIOTransportHelpers.isLoopbackHost("[::1]"))
        #expect(NIOTransportHelpers.isLoopbackHost("localhost"))
        #expect(NIOTransportHelpers.isLoopbackHost("LOCALHOST"))
        #expect(!NIOTransportHelpers.isLoopbackHost("192.168.1.1"))
        #expect(!NIOTransportHelpers.isLoopbackHost("imap.example.com"))
    }

    @Test("Installs STARTTLS handler cleanly for IPv4 loopback 127.0.0.1")
    func installTLSHandlerForLoopbackIP() async throws {
        let channel = NIOAsyncTestingChannel()
        try await NIOTransportHelpers.upgradeChannelToTLS(channel, serverHostname: "127.0.0.1")
        _ = try await channel.finish()
    }

    @Test("Installs STARTTLS handler cleanly for standard hostname")
    func installTLSHandlerForHostname() async throws {
        let channel = NIOAsyncTestingChannel()
        try await NIOTransportHelpers.upgradeChannelToTLS(channel, serverHostname: "imap.example.com")
        _ = try await channel.finish()
    }
}
