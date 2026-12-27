import ChromeLink
import Foundation

struct Reply: Decodable { let status: Mode }

func receive(_ length: Int) -> Data {
    var data = Data()
    while data.count < length {
        let chunk = FileHandle.standardInput.readData(ofLength: length - data.count)
        guard !chunk.isEmpty else { exit(0) }
        data.append(chunk)
    }
    return data
}

var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
// Browser rules need a direct exit even while the menu routes Chrome through VPN.
var direct: Process?
@MainActor func stopDirect() {
    if let direct, direct.isRunning { direct.terminate() }
    direct = nil
}
defer { stopDirect() }
var previous: Mode?
var lastAvailable = false
while true {
    let desired = Link.read("request", fallback: .system)
    if desired == .vpn && direct == nil {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("AppTunnelProbe")
        process.arguments = ["socks", "en0", "19853"]
        process.environment = ["APPTUNNEL_MANAGED": "1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        direct = process
        usleep(400000)
    } else if desired != .vpn && direct != nil {
        stopDirect()
    }
    let available = direct?.isRunning == true
    if previous != desired || available != lastAvailable {
        let data = try JSONEncoder().encode(["mode": desired.rawValue, "direct": available ? "yes" : "no"])
        var size = UInt32(data.count).littleEndian
        try FileHandle.standardOutput.write(contentsOf: Data(bytes: &size, count: 4) + data)
        previous = desired
        lastAvailable = available
    }
    let count = poll(&input, 1, 400)
    if count < 0 || input.revents & Int16(POLLHUP | POLLERR) != 0 { break }
    if count > 0 {
        let n = receive(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        guard n > 0, n <= 1024 else { exit(2) }
        let reply = try JSONDecoder().decode(Reply.self, from: receive(Int(n)))
        try Link.write("status", reply.status)
    }
}
