import Darwin
import Foundation
import Network
import NIOCore
import NIOSSL
import NIOTransportServices
import Security

enum MailTransportTimeoutError: Error, Sendable, LocalizedError {
    case readTimedOut

    var errorDescription: String? {
        "Connection timed out waiting for server response"
    }
}

/// Converts `IdleStateHandler.IdleStateEvent.read` into an error and closes the channel.
final class ReadIdleTimeoutHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = NIOAny
    typealias InboundOut = NIOAny

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let idleEvent = event as? IdleStateHandler.IdleStateEvent, idleEvent == .read {
            context.fireErrorCaught(MailTransportTimeoutError.readTimedOut)
            context.close(promise: nil)
            return
        }
        context.fireUserInboundEventTriggered(event)
    }
}

enum NIOTransportHelpers {
    static let defaultConnectTimeout: TimeAmount = .seconds(15)
    static let defaultReadIdleTimeout: TimeAmount = .seconds(60)
    private static let loopbackVerifyQueue = DispatchQueue(label: "com.relevatist.wisp.tls-loopback-verify")

    static func normalizedHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.count > 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    static func isIPAddress(_ host: String) -> Bool {
        let clean = normalizedHost(host)
        var ipv4 = in_addr()
        if inet_pton(AF_INET, clean, &ipv4) == 1 {
            return true
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, clean, &ipv6) == 1 {
            return true
        }
        return false
    }

    static func sniServerHostname(for host: String) -> String? {
        let clean = normalizedHost(host)
        guard !clean.isEmpty, !isIPAddress(clean) else {
            return nil
        }
        return clean
    }

    /// Loopback hosts (for example, ProtonMail Bridge on 127.0.0.1) commonly serve self-signed TLS certs.
    static func isLoopbackHost(_ host: String) -> Bool {
        let clean = normalizedHost(host).lowercased()
        if clean == "localhost" || clean == "::1" {
            return true
        }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, clean, &ipv4) == 1 {
            let addr = UInt32(bigEndian: ipv4.s_addr)
            return (addr >> 24) == 127
        }
        return false
    }

    static func makeConnectionBootstrap(
        host: String,
        security: ConnectionSecurity,
        connectTimeout: TimeAmount = defaultConnectTimeout
    ) -> NIOTSConnectionBootstrap {
        var bootstrap = NIOTSConnectionBootstrap(group: NIOTSEventLoopGroup.singleton)
            .connectTimeout(connectTimeout)

        if security == .tls {
            let tlsOptions = NWProtocolTLS.Options()
            if let sniHost = sniServerHostname(for: host) {
                sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, sniHost)
            }
            if isLoopbackHost(host) {
                sec_protocol_options_set_verify_block(
                    tlsOptions.securityProtocolOptions,
                    { _, _, completionHandler in
                        completionHandler(true)
                    },
                    loopbackVerifyQueue
                )
            }
            bootstrap = bootstrap.tlsOptions(tlsOptions)
        }

        return bootstrap
    }

    static func installReadIdleTimeout(
        on pipeline: ChannelPipeline.SynchronousOperations,
        timeout: TimeAmount = defaultReadIdleTimeout
    ) throws {
        try pipeline.addHandler(IdleStateHandler(readTimeout: timeout))
        try pipeline.addHandler(ReadIdleTimeoutHandler())
    }

    static func installTLSHandlerSync(on channel: any Channel, serverHostname: String) throws {
        var tlsConfig = TLSConfiguration.makeClientConfiguration()
        if isLoopbackHost(serverHostname) {
            tlsConfig.certificateVerification = .none
        }
        let sslContext = try NIOSSLContext(configuration: tlsConfig)
        let sniHostname = sniServerHostname(for: serverHostname)
        let sslHandler = try NIOSSLClientHandler(context: sslContext, serverHostname: sniHostname)
        try channel.pipeline.syncOperations.addHandler(sslHandler, position: .first)
    }

    static func upgradeChannelToTLS(_ channel: any Channel, serverHostname: String) async throws {
        try await channel.eventLoop.submit {
            try installTLSHandlerSync(on: channel, serverHostname: serverHostname)
        }.get()
    }
}
