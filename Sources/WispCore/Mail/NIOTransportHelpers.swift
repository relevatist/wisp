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

    static func makeConnectionBootstrap(
        host: String,
        security: ConnectionSecurity,
        connectTimeout: TimeAmount = defaultConnectTimeout
    ) -> NIOTSConnectionBootstrap {
        var bootstrap = NIOTSConnectionBootstrap(group: NIOTSEventLoopGroup.singleton)
            .connectTimeout(connectTimeout)

        if security == .tls {
            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, host)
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
        let tlsConfig = TLSConfiguration.makeClientConfiguration()
        let sslContext = try NIOSSLContext(configuration: tlsConfig)
        let sslHandler = try NIOSSLClientHandler(context: sslContext, serverHostname: serverHostname)
        try channel.pipeline.syncOperations.addHandler(sslHandler, position: .first)
    }

    static func upgradeChannelToTLS(_ channel: any Channel, serverHostname: String) async throws {
        try await channel.eventLoop.submit {
            try installTLSHandlerSync(on: channel, serverHostname: serverHostname)
        }.get()
    }
}
