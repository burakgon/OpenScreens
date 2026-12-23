import Foundation
import NIOCore
import NIOTLS

enum ProxyHandshakeStep: Equatable {
    /// More bytes are needed before the proxy's response can be parsed.
    case wait
    case send(ByteBuffer)
    /// The proxy tunnel is established; any unread bytes belong to the target peer.
    case done
}

/// Protocol-level state machine for establishing a tunnel through a proxy.
///
/// Network.framework's built-in proxy support is avoided here (verified on
/// macOS 27.3) because it drops initial target bytes that arrive in the same
/// read as a SOCKS5 reply, and it shows a system authentication dialog when an
/// HTTP proxy requires credentials.
protocol ProxyHandshake {
    /// Initial handshake bytes to send once the TCP connection to the proxy opens.
    var greeting: ByteBuffer { get }

    /// Consumes the next complete proxy response from `buffer`, leaving any
    /// trailing bytes unread.
    mutating func receive(
        _ buffer: inout ByteBuffer
    ) throws(ConnectionProxyError) -> ProxyHandshakeStep
}

/// NIO inbound handler that runs a ``ProxyHandshake`` before activating
/// downstream handlers.
///
/// Once the proxy tunnel is established, this handler fires `channelActive`,
/// forwards any trailing bytes already received from the target, and removes
/// itself from the pipeline. If the handshake fails, downstream handlers never
/// see `channelActive`.
///
/// Explicitly calls `context.read()` while waiting for incomplete responses so
/// it works even when auto-read is disabled on the channel.
final class ProxyHandshakeHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let lock = NSLock()
    private var result: Result<Void, ConnectionProxyError>?
    private var waiter: CheckedContinuation<Void, any Error>?

    // What follows is only used on the channel's event loop.
    private let deadline: NIODeadline
    private var handshake: any ProxyHandshake
    private var received = ByteBuffer()
    private var timeout: Scheduled<Void>?
    private var hasEnded = false
    private var isDone = false

    init(_ handshake: any ProxyHandshake, deadline: NIODeadline) {
        self.handshake = handshake
        self.deadline = deadline
    }

    /// Returns once the proxy has connected to the computer.
    func waitUntilDone() async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result.mapError { $0 as any Error })
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    private func end(_ result: Result<Void, ConnectionProxyError>) {
        guard !hasEnded else { return }
        hasEnded = true
        timeout?.cancel()
        timeout = nil
        lock.lock()
        self.result = result
        let waiter = waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(with: result.mapError { $0 as any Error })
    }

    private func fail(_ error: ConnectionProxyError, context: ChannelHandlerContext) {
        guard !hasEnded else { return }
        end(.failure(error))
        received.clear()
        context.close(promise: nil)
    }

    func handlerRemoved(context _: ChannelHandlerContext) {
        end(.failure(.failed))
    }

    func channelActive(context: ChannelHandlerContext) {
        // Up to here the bootstrap has watched the time.
        let channel = context.channel
        timeout = context.eventLoop.assumeIsolated().scheduleTask(deadline: deadline) { [weak self] in
            self?.end(.failure(.timedOut))
            channel.close(promise: nil)
        }
        context.writeAndFlush(wrapOutboundOut(handshake.greeting), promise: nil)
        context.read()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !hasEnded else {
            if isDone { context.fireChannelRead(data) }
            return
        }
        var bytes = unwrapInboundIn(data)
        received.writeBuffer(&bytes)
        do throws(ConnectionProxyError) {
            while true {
                switch try handshake.receive(&received) {
                case .wait:
                    return
                case .send(let message):
                    context.writeAndFlush(wrapOutboundOut(message), promise: nil)
                case .done:
                    finish(context: context)
                    return
                }
            }
        } catch {
            fail(error, context: context)
        }
    }

    private func finish(context: ChannelHandlerContext) {
        isDone = true
        context.fireChannelActive()
        if received.readableBytes > 0, context.channel.isActive {
            context.fireChannelRead(wrapInboundOut(received))
        }
        end(.success(()))
        context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if isDone {
            context.fireChannelReadComplete()
        } else if !hasEnded {
            context.read()
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if !isDone, case ChannelEvent.inputClosed = event {
            fail(.failed, context: context)
        } else if !isDone, event is TLSUserEvent {
            // Swallow the proxy's TLS handshake event so downstream handlers do not
            // mistake it for the target computer's TLS handshake.
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if isDone {
            context.fireErrorCaught(error)
        } else {
            fail(.failed, context: context)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if isDone {
            context.fireChannelInactive()
        } else {
            fail(.failed, context: context)
        }
    }
}
