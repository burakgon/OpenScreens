import Testing
@testable import OpenScreensCore

struct LocalNetworkAddressTests {
    @Test(arguments: [
        "mac-studio.local", "Mac-Studio.local.", " studio.LOCAL ", "nas", "nas.lan", "printer.home.arpa",
        "192.168.1.42", "10.0.0.7", "172.16.0.1", "172.31.255.254", "169.254.10.20",
        "fe80::1", "fe80::1%en0", "[fe80::1]", "fd12:3456:789a::1",
    ])
    func isOnTheNetworkAround(_ host: String) {
        #expect(LocalNetworkAddress.contains(host))
    }

    @Test(arguments: [
        "example.com", "local.example.com", "studio.locally.org", "8.8.8.8", "172.15.0.1", "172.32.0.1",
        "192.169.1.1", "2001:db8::1", "127.0.0.1", "::1", "localhost", "",
        // Tailscale's own, which look like others and are reached another way.
        "100.64.0.11", "fd7a:115c:a1e0::1", "studio.tail1234.ts.net",
    ])
    func mayBeAnywhere(_ host: String) {
        #expect(!LocalNetworkAddress.contains(host))
    }
}
