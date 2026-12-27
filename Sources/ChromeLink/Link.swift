import Foundation

public enum Mode: String, Codable, Sendable {
    case system, vpn, direct, blocked, error, offline
}

public struct Link: Codable {
    public let mode: Mode
    let pid: Int32
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("AppTunnel/Chrome")

    public static func read(_ name: String, fallback: Mode) -> Mode {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.pid > 1, kill(value.pid, 0) == 0 else { return fallback }
        return value.mode
    }

    public static func write(_ name: String, _ mode: Mode) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(Self(mode: mode, pid: getpid()))
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}
