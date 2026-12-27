import Foundation
@testable import TunnelCore
import Network
import Testing
@testable import AppTunnelProbe

@Test func readsTraceAddress() throws {
    let result = try parseAddress("HTTP/1.1 200 OK\r\n\r\nfl=abc\nip=192.0.2.1\nloc=XX\n")
    #expect(result == IPv4Address("192.0.2.1"))
}

@Test(arguments: [
    "HTTP/1.1 403 Forbidden\r\n\r\nip=192.0.2.1\n",
    "HTTP/1.0 200 OK\r\n\r\nip=invalid\n",
    "HTTP/1.1 200 OK\r\nip=192.0.2.1\r\n\r\n",
    "HTTP/1.1 200 OK"
])
func rejectsInvalidTrace(response: String) {
    #expect(throws: ProbeError.invalidResponse) { try parseAddress(response) }
}

@Test func checksSocksHostnames() {
    #expect(validDomain("telegram.org"))
    #expect(validDomain("cdn-1.example.org"))
    for host in ["", "a..b", "127.0.0.1", "localhost", "-example.com", "x.com\0", String(repeating: "a", count: 64) + ".org"] {
        #expect(!validDomain(host))
    }
}

@Test func handlesIPv4AsSocksName() throws {
    let ip = try #require(IPv4Address("1.1.1.1"))
    #expect(socksHost("1.1.1.1") == .ipv4(ip))
    #expect(socksHost("127.0.0.1") == nil)
    #expect(socksHost("169.254.1.1") == nil)
    #expect(socksHost("example.org") == .name("example.org", nil))
}

@Test func handlesChatLoginConnect() {
    let header = "CONNECT auth.openai.com:443 HTTP/1.1\r\nHost: auth.openai.com:443\r\n\r\n"
    #expect(connectHost(Data(header.utf8)) == .name("auth.openai.com", nil))
    for target in ["localhost:443", "127.0.0.1:443", "auth.openai.com:80", "user@example.com:443"] {
        #expect(connectHost(Data("CONNECT \(target) HTTP/1.1\r\n\r\n".utf8)) == nil)
    }
    #expect(connectHost(Data(header.utf8.dropLast())) == nil)
    #expect(connectHost(Data("GET example.com:443 HTTP/1.1\r\n\r\n".utf8)) == nil)
}
