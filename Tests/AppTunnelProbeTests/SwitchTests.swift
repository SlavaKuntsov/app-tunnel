import Foundation
import Testing
import TunnelCore

private func trace(port: UInt16) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    task.arguments = ["-q", "-fsS", "--max-time", "8", "--noproxy", "", "--proxy",
                      "socks5h://127.0.0.1:\(port)", "https://1.1.1.1/cdn-cgi/trace"]
    let pipe = Pipe()
    task.standardOutput = pipe
    try task.run()
    let response = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    guard task.terminationStatus == 0,
          let address = response.split(separator: "\n").first(where: { $0.hasPrefix("ip=") }) else {
        throw URLError(.badServerResponse)
    }
    return String(address)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_URBAN"] != nil))
@MainActor func switchWithoutRestart() async throws {
    let list = try await interfaces()
    let vpn = try #require(list.first { $0.name == ProcessInfo.processInfo.environment["TEST_URBAN"] })
    let wifi = try #require(list.first { $0.name == "en0" })
    let server = try SocksServer(interface: vpn, port: .any)
    defer { server.stop() }
    let states = AsyncStream<Bool> { stream in
        server.start { state in
            switch state {
            case .ready: stream.yield(true)
            case .failed, .waiting: stream.yield(false)
            default: break
            }
        }
    }
    for await ready in states { try #require(ready); break }
    let port = try #require(server.port?.rawValue)
    let first = try await Task.detached { try trace(port: port) }.value
    server.route(to: wifi)
    let second = try await Task.detached { try trace(port: port) }.value
    server.route(to: vpn)
    let third = try await Task.detached { try trace(port: port) }.value
    let changed = first != second && first == third
    #expect(changed)
}
