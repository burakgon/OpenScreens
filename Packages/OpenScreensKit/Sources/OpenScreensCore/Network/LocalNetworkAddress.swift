import Foundation
import Network

/// Telling an address on the network this device is on from one that may be
/// anywhere.
public enum LocalNetworkAddress {
    /// Whether `host` is a name or an address that means something on a
    /// local network only: a Bonjour name, one a router gives out, or a
    /// private or link-local address.
    ///
    /// It goes by how the address is written and asks nobody. A private
    /// address may also be reached through a VPN, which this does not know;
    /// an address of Tailscale's is told apart.
    public static func contains(_ host: String) -> Bool {
        guard !TailscaleAddress.contains(host) else { return false }
        var name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") {
            name = String(name.dropFirst().dropLast())
        }
        while name.hasSuffix(".") { name.removeLast() }
        if let address = IPv4Address(name) {
            let bytes = [UInt8](address.rawValue)
            return switch bytes[0] {
            case 10: true
            case 172: bytes[1] & 0xF0 == 16
            case 192: bytes[1] == 168
            default: address.isLinkLocal
            }
        }
        if let address = IPv6Address(name) {
            return address.isLinkLocal || address.isUniqueLocal
        }
        // A name of one word is one only the network around it knows.
        guard name.contains(".") else { return !name.isEmpty && name != "localhost" }
        return [".local", ".lan", ".home.arpa"].contains { name.hasSuffix($0) }
    }
}
