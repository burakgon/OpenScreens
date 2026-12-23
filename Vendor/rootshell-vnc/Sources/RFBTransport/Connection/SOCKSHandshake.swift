import Foundation
import Network
import NIOCore

/// State machine for the SOCKS5 handshake (RFC 1928), including
/// username/password authentication (RFC 1929).
struct SOCKSHandshake {
    enum Step: Equatable {
        /// More bytes are needed to complete the current proxy reply.
        case wait
        case send(ByteBuffer)
        /// The handshake succeeded; any remaining bytes belong to the target server.
        case done
    }

    private enum State {
        case choosingMethod
        case signingIn
        case connecting
    }

    private static let version: UInt8 = 5
    private static let noSignIn: UInt8 = 0
    private static let passwordSignIn: UInt8 = 2

    private let host: String
    private let port: UInt16
    private let signIn: (username: String, password: String)?
    private var state = State.choosingMethod

    /// `host`, `username`, and `password` must each be at most 255 UTF-8 bytes.
    init(host: String, port: UInt16, username: String?, password: String?) {
        self.host = host
        self.port = port
        signIn = username.flatMap { $0.isEmpty ? nil : ($0, password ?? "") }
    }

    /// The initial SOCKS5 greeting advertising supported authentication methods.
    var greeting: ByteBuffer {
        let methods = signIn == nil ? [Self.noSignIn] : [Self.noSignIn, Self.passwordSignIn]
        return ByteBuffer(bytes: [Self.version, UInt8(methods.count)] + methods)
    }

    /// Consumes the next complete proxy reply from `buffer`, leaving any
    /// trailing bytes untouched.
    mutating func receive(_ buffer: inout ByteBuffer) throws(ConnectionProxyError) -> Step {
        let start = buffer.readerIndex
        switch state {
        case .choosingMethod:
            guard let version: UInt8 = buffer.getInteger(at: start) else { return .wait }
            guard version == Self.version else { throw .failed }
            guard let answer = buffer.readBytes(length: 2) else { return .wait }
            switch answer[1] {
            case Self.noSignIn:
                state = .connecting
                return .send(request)
            case Self.passwordSignIn:
                guard let signIn else { throw .signInFailed }
                state = .signingIn
                var message = ByteBuffer(bytes: [1])
                Self.write(signIn.username, to: &message)
                Self.write(signIn.password, to: &message)
                return .send(message)
            case 0xff:
                // No acceptable authentication method: the proxy requires credentials
                // or an unsupported auth method.
                throw .signInFailed
            default:
                throw .failed
            }

        case .signingIn:
            // RFC 1929 specifies version 1, but some proxies echo 5; only the
            // status byte matters.
            guard let answer = buffer.readBytes(length: 2) else { return .wait }
            guard answer[1] == 0 else { throw .signInFailed }
            state = .connecting
            return .send(request)

        case .connecting:
            guard let version: UInt8 = buffer.getInteger(at: start) else { return .wait }
            guard version == Self.version else { throw .failed }
            guard let result: UInt8 = buffer.getInteger(at: start + 1) else { return .wait }
            // Some proxies omit the bound address/port on error replies.
            guard result == 0 else { throw Self.error(for: result) }
            guard let kind: UInt8 = buffer.getInteger(at: start + 3) else { return .wait }
            let addressLength: Int
            switch kind {
            case 1: addressLength = 4
            case 4: addressLength = 16
            case 3:
                guard let length: UInt8 = buffer.getInteger(at: start + 4) else { return .wait }
                addressLength = 1 + Int(length)
            default: throw .failed
            }
            // Discard BND.ADDR and BND.PORT; they are not needed.
            guard buffer.readSlice(length: 4 + addressLength + 2) != nil else { return .wait }
            return .done
        }
    }

    private var request: ByteBuffer {
        var message = ByteBuffer(bytes: [Self.version, 1, 0])
        switch NWEndpoint.Host(host) {
        case .ipv4(let address):
            message.writeInteger(UInt8(1))
            message.writeBytes(address.rawValue)
        case .ipv6(let address):
            message.writeInteger(UInt8(4))
            message.writeBytes(address.rawValue)
        default:
            // Let the proxy resolve the hostname.
            message.writeInteger(UInt8(3))
            Self.write(host, to: &message)
        }
        message.writeInteger(port)
        return message
    }

    private static func write(_ text: String, to message: inout ByteBuffer) {
        message.writeInteger(UInt8(text.utf8.count))
        message.writeString(text)
    }

    private static func error(for result: UInt8) -> ConnectionProxyError {
        switch result {
        // 2: not allowed by ruleset, 3: network unreachable, 4: host unreachable,
        // 5: connection refused, 6: TTL expired.
        case 2, 3, 4, 5, 6: .computerUnreachable
        // 1: general SOCKS server failure, 7: command not supported,
        // 8: address type not supported.
        default: .failed
        }
    }
}

/// Leading channel handler that performs the SOCKS5 handshake before
/// exposing the channel to downstream handlers.
///
/// Once the proxy connects to the target, this handler fires `channelActive`,
/// forwards any trailing bytes received after the SOCKS5 reply, and removes
/// itself from the pipeline. If the handshake fails, downstream handlers are
/// never notified of `channelActive`.
///
/// Calls `context.read()` explicitly during the handshake because the channel
/// may have `autoRead` disabled.
final class SOCKSHandshakeHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let lock = NSLock()
    private var result: Result<Void, ConnectionProxyError>?
    private var waiter: CheckedContinuation<Void, any Error>?

    // Event-loop-confined state below.
    private let deadline: NIODeadline
    private var handshake: SOCKSHandshake
    private var received = ByteBuffer()
    private var timeout: Scheduled<Void>?
    private var hasEnded = false
    private var isDone = false

    init(_ handshake: SOCKSHandshake, deadline: NIODeadline) {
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
        // The bootstrap's connectTimeout only covers dialing the proxy;
        // enforce the same deadline for the handshake itself.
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
