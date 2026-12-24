import Foundation
import Network
import Security

/// Local TLS terminator on 127.0.0.1 that forwards decrypted traffic to a
/// plain TCP server on another local port, used to test HTTPS proxies.
///
/// Test identities are loaded into memory only (never added to a keychain)
/// and signed by a test-only CA. They were issued in 2019, before Apple
/// capped certificate lifetimes, so they remain valid until 2118.
public final class TLSFront: @unchecked Sendable {
    public enum Certificate: Sendable {
        /// For 127.0.0.1 and `localhost`.
        case valid
        /// For `other.example`.
        case wrongName
        /// Same subject as ``valid``, but expired in June 2019.
        case expired

        fileprivate var pkcs12: String {
            switch self {
            case .valid: """
                MIIDggIBAzCCA0gGCSqGSIb3DQEHAaCCAzkEggM1MIIDMTCCAicGCSqGSIb3DQEHBqCCAhgwggIU
                AgEAMIICDQYJKoZIhvcNAQcBMBwGCiqGSIb3DQEMAQYwDgQIFVEv2TS9/e8CAggAgIIB4OQB0VB3
                ZOxsdS6cERu2U6BSlTcJsrsfKoPMUqb+LJgyzBkyeeYKgPYB920QSvABddT6p/1rWDF4Qnh9oUUp
                W6aWhgptsWpw0CHUnKZRqz0b6LrG7hgDhl1r+/Lc3ACDeVOVYovvoYEWl87w5u80fN6Z0Ml2sCVm
                fo6tC/2htxNQNQLAr/KZqyJP7r/6LhCyhzBdLi4mIjZo3NQXB1Sc1YHkbT/oRBjClCN/8ulxvTvC
                BsmadREDW5oSXqwosYMy9Kq1tdkH16Go+HQA2uPonQjlJQPIfcktUavIiRAVZWordSlkePQJJNdx
                JJH6wWxo0fM+fGtuCeOQbfXuCx6ZGR967Cq5pftmHxkYF0Xr/GKHBbHiTGi4kpnG0JdGwNOwlg6z
                x5DMSsVt4GEXqHOKR/GgQaB4JhixyeM6Tx3QUYQSKoaK9ZcAag63Z4XSwwLy1JB4FeikORdeuj9C
                jTgaB+rl4ZetWr+Mz2syg14gawaatzwuLnJAqxxN50nQj7Tgn7Z+KOO6Z4YBeWH7N5xeknfPZs5A
                yES2/W5ov6sE5lnQJQ5KBs5YacJOtc/9E6R7HjNxFmpDJ29k5AzzCF5HHUJlakQSmxRiXYC3ZHLQ
                Q50mmABvfJwnPIl8LiUuHoANpzCCAQIGCSqGSIb3DQEHAaCB9ASB8TCB7jCB6wYLKoZIhvcNAQwK
                AQKggbQwgbEwHAYKKoZIhvcNAQwBAzAOBAgb1z3f7hTtiwICCAAEgZCZvMW9+QPV9RsYI2nGTkpZ
                cynzw36JUJ0/ceU8HM9CKYDXjhoppkXqk6agrkUb45Q9bEFPih7CAsX65lDfqKSxcOlRSpxoQM0d
                pkW4QPx41gzZ3YshHoTIW4fCoQS5cvuZ181nkmdv5m9/1PnJRVSNCfxmhBSl+2lpIIRJn7Yxtjr9
                6UnBTJg+Rg7rU9xnKhQxJTAjBgkqhkiG9w0BCRUxFgQUmodHZcaLbVhAdQuM9JGKyiod+EQwMTAh
                MAkGBSsOAwIaBQAEFGoth7dGOh90J1leW68mZ8TKk+UGBAgV9n84w3bLwQICCAA=
                """
            case .wrongName: """
                MIIDggIBAzCCA0gGCSqGSIb3DQEHAaCCAzkEggM1MIIDMTCCAicGCSqGSIb3DQEHBqCCAhgwggIU
                AgEAMIICDQYJKoZIhvcNAQcBMBwGCiqGSIb3DQEMAQYwDgQIhpIHFkkxCwcCAggAgIIB4CwGDEHe
                B5EzbPf15CVI2xGM+6vMmgqfSM8j7rArzcmlRQMR2GAI1cojQZLkmS3myI39MRJ7fX6IIX0zV2ym
                efOTvl8MS76f0Xlj6HRJ/lRUb34u3xT+UtOElTGgCIlJ0D6cs8xzbkIO9kD13urKgeLCEoDSeoLv
                80ojbHCuPykEnybPejHNPjT2a5nW2fOwVyxNX1Ee+J6+My3+8kukoHv4r7QOm3s00dssIiWPye6O
                p0tIhSxvM3OvRRpUhbV0aAVVJI3eqOctiWkDLoGs8aJ+YsRAWQGV6y09D54mOu3hziXV4+Uu1gIm
                Ak8GuIFNDonWVCSKnRbXhAYUZqnRpS/78EzKz+29azV4/Pl/VdOmMYM/mQe/FsoAKFyYwwaSc02B
                hrRwlF6xcZw2/NVOQF913PFj5+BKZY5z+UARFlAPnFucjaY4scOnKp9w3iI55S8Um1qEG46p77Y9
                9UnsqOo/PdNjycYPgfLV3WGPNA+V7u2qS59NYHGRFTEpkbMqHitf/YLQDObREwgH8KSlL1r8Rrs2
                Dm2QtojsHd5Q2uDkH5TbaiUreJ3YkiLurcAnVZ33JTrSsOZKfvJceubK3iGJ2KRl6jE2pp9hoMPP
                CvMbS5o5iCbVC1JG9SCNBVFGDjCCAQIGCSqGSIb3DQEHAaCB9ASB8TCB7jCB6wYLKoZIhvcNAQwK
                AQKggbQwgbEwHAYKKoZIhvcNAQwBAzAOBAjYbNZ/0seqKgICCAAEgZDuA/6WalkcJq2GSusz0f2Z
                s7rAfS/ulllymE9gZ0qaPPJ6p+1duQPDZFKdBe71BNZs4lYCe0vEsyvbORcTOWysZB6UlAdyAsB5
                6rNask6roByYHMyrXqkWqn+RxrhorascGHNrRzC4gqMFCbZMl9dyyJMVCFDQ7LoVD3QR5bqleGY8
                Xnc/bQeiK9S3NWNxHNsxJTAjBgkqhkiG9w0BCRUxFgQUuRicq5/EJ2MLaJFRTXjyI5SziiswMTAh
                MAkGBSsOAwIaBQAEFHXMV30xxnk6sZ6LNo9hNWYzSObNBAhMez1MjB9VzAICCAA=
                """
            case .expired: """
                MIIDggIBAzCCA0gGCSqGSIb3DQEHAaCCAzkEggM1MIIDMTCCAicGCSqGSIb3DQEHBqCCAhgwggIU
                AgEAMIICDQYJKoZIhvcNAQcBMBwGCiqGSIb3DQEMAQYwDgQI6Dcerr2Q+KUCAggAgIIB4MfU/Nk/
                HV0FYSvlWPyzghsXUu1P9BzdMlStncqbyRUiJPTEcYczyEfhAHsV6rz8DqHkrwRG/n7txiGS9s1r
                O7uQcJlthumEiebNOwg+/FFq9hL7qqRkz+bC+R2SmtPSZCKOEHDwYtONqX0YFJG2dDvME8B4kYgc
                xyRSCG5aiqb2haLr7gVpERX0rOkbeKgSiW861hNHnkjlot1QRRyd1qJZLvjuO6+gANVd7dfz4iiD
                ZDzU3HMxyE5enU9IcoNRhkFCekdttExTqWYUa9O9A8KubF4ugzvT4Pbm6AeYoi3R4TorLMwKYKZI
                kHBQNaLtTJadVGACph8nSwSi65+GSou4M9Iu5/ir3vDOPkrW3x24RoDQKks0Wa8/MoZ0BlYLmQUq
                P14EepWGdDFciE4D6LfthmW5mUZ3rqeD2S+UGpbDC5mBgrRzSB5BhgYpYRvDiHKaFLzVP++i3sWv
                B1RsNHc4W8M1OsQikrnaC5LrUVTw21i5ReoAvQgpUKqbBLGHFUvqR64pjO0DIIlgzQun9cjMwcq+
                VZkeu4ROavwK58MIr+8yYGFXfaTVNdo4OyjFtIrpu8KbeeE1xlYNtnzfTsIz4EBVzSQm3uuwa6vp
                HxzDlUy1TmHBA8DpsUvmyFGXKzCCAQIGCSqGSIb3DQEHAaCB9ASB8TCB7jCB6wYLKoZIhvcNAQwK
                AQKggbQwgbEwHAYKKoZIhvcNAQwBAzAOBAjkNFj+pisq1QICCAAEgZAm8zcDVP281iIiMcu7okR/
                JvKduONA9d702X6P2oJo5nEA+FPVir5JiLXKD2fDkVas1iMAooyYBT3skm7XWuWWg7OnydI3JEez
                hlPQl9QQParA9vQD2hU4kaPfLTm8zV3/n4GHC37PK4CALqMLINigOJdGpqHE0z8LctOM5/k91Quj
                ev2/SE7/EBhdNybcBNAxJTAjBgkqhkiG9w0BCRUxFgQUgu9hbTx6srHKjB80VOdsHPSN1hEwMTAh
                MAkGBSsOAwIaBQAEFIKhLgwrhrUr8z7qwudVs1mtylH5BAhvgncol5dlJwICCAA=
                """
            }
        }
    }

    /// The CA that issued every ``Certificate``, in DER.
    public static let authority = Data(base64Encoded: """
        MIIBbzCCARWgAwIBAgIBATAKBggqhkjOPQQDAjAeMRwwGgYDVQQDDBNvcGVuc2NyZWVucy10ZXN0
        LWNhMCAXDTE5MDEwMTAwMDAwMFoYDzIxMTgwMTAxMDAwMDAwWjAeMRwwGgYDVQQDDBNvcGVuc2Ny
        ZWVucy10ZXN0LWNhMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEVOu3NMIJ4/g9O90KZQ6yJIlN
        SWr+L8ns+EAjm+Zq7m/LBKuy5ss4xKMxvx+Ya6h86pHKICj2GbNbsYTCXhafg6NCMEAwDwYDVR0T
        AQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFLe45ahenflJdDsbBALqgFpQCXfL
        MAoGCCqGSM49BAMCA0gAMEUCIQD2EHh9PHfChfO6HHhe3s6pVzZmFnfdbILKOhx5auuP2QIgIC9t
        oEvnSRfH1THynZUGoH1JuawG/pBaZY0TtZ+U7IM=
        """, options: .ignoreUnknownCharacters)!

    public let port: UInt16
    private let queue = DispatchQueue(label: "TLSFront")
    private let listener: NWListener
    // Only used on `queue`.
    private var connections: [NWConnection] = []
    private var isClosed = false

    public init(toPort target: UInt16, certificate: Certificate = .valid) throws {
        let data = Data(base64Encoded: certificate.pkcs12, options: .ignoreUnknownCharacters)!
        let options: [CFString: Any] = [
            kSecImportExportPassphrase: "test", kSecImportToMemoryOnly: true,
        ]
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let identity = (items as? [[String: Any]])?.first?[kSecImportItemIdentity as String],
              let secIdentity = sec_identity_create(identity as! SecIdentity)
        else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let started = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: started.signal()
            default: break
            }
        }
        // Replaced below, once `self` can be used.
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: queue)
        started.wait()
        guard let port = listener.port?.rawValue, port != 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        self.port = port
        queue.sync {
            listener.newConnectionHandler = { [weak self] in self?.serve($0, target: target) }
        }
    }

    deinit { close() }

    /// Closes all active connections and stops listening on ``port``.
    public func close() {
        let ended = DispatchSemaphore(value: 0)
        let wasOpen = queue.sync {
            guard !isClosed else { return false }
            isClosed = true
            listener.stateUpdateHandler = { if case .cancelled = $0 { ended.signal() } }
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections = []
            return true
        }
        if wasOpen { _ = ended.wait(timeout: .now() + 5) }
    }

    private func serve(_ client: NWConnection, target: UInt16) {
        guard !isClosed else { return client.cancel() }
        connections.append(client)
        client.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                // Connect to the backend only after TLS succeeds so rejected handshakes
                // never reach the plain server.
                guard let self, !self.isClosed else { return client.cancel() }
                let server = NWConnection(
                    host: "127.0.0.1", port: NWEndpoint.Port(rawValue: target)!, using: .tcp)
                self.connections.append(server)
                server.stateUpdateHandler = { state in
                    switch state {
                    case .waiting, .failed: client.cancel(); server.cancel()
                    default: break
                    }
                }
                server.start(queue: self.queue)
                Self.carry(from: client, to: server)
                Self.carry(from: server, to: client)
            case .waiting, .failed:
                client.cancel()
            default:
                break
            }
        }
        client.start(queue: queue)
    }

    /// Relays bytes from `source` to `sink`, cancelling both when either side closes or errors.
    private static func carry(from source: NWConnection, to sink: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
            let isLast = isComplete || error != nil
            sink.send(content: data, completion: .contentProcessed { error in
                if isLast || error != nil {
                    source.cancel()
                    sink.cancel()
                } else {
                    carry(from: source, to: sink)
                }
            })
        }
    }
}
