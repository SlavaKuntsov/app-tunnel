import Foundation
import Network

public func interfaces() async throws -> [NWInterface] {
    let monitor = NWPathMonitor()
    defer { monitor.cancel() }
    let changes = AsyncStream<[NWInterface]> { stream in
        monitor.pathUpdateHandler = { path in stream.yield(path.availableInterfaces) }
        monitor.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { stream.finish() }
    }
    for await list in changes { return list }
    throw CocoaError(.fileReadUnknown)
}

// Listener and session callbacks run exclusively on the main dispatch queue.
public final class SocksServer: @unchecked Sendable {
    private let listener: NWListener
    public var port: NWEndpoint.Port? { listener.port }
    private var interface: NWInterface
    private let allowConnect: Bool
    private var sessions: [UUID: Session] = [:]

    public init(interface: NWInterface, port: NWEndpoint.Port, allowConnect: Bool = false) throws {
        self.allowConnect = allowConnect
        self.interface = interface
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        listener = try NWListener(using: config)
    }

    @MainActor public func route(to newInterface: NWInterface) {
        interface = newInterface
    }

    @MainActor public func stop() {
        listener.cancel()
        for session in Array(sessions.values) { session.close() }
    }

    @MainActor public func start(_ onState: @escaping @Sendable (NWListener.State) -> Void) {
        listener.stateUpdateHandler = onState
        listener.newConnectionHandler = { [weak self] client in
            guard let self else { client.cancel(); return }
            guard sessions.count < 128 else { client.cancel(); return }
            let id = UUID()
            let session = Session(client, interface) { [weak self] in self?.sessions[id] = nil }
            sessions[id] = session
            session.start(allowConnect: allowConnect)
        }
        listener.start(queue: .main)
    }

    @MainActor public func run() async throws {
        start { [self] state in
            switch state {
            case .ready: print("SOCKS5 127.0.0.1:\(listener.port?.rawValue ?? 0) → \(interface.name)")
            case .failed(let error), .waiting(let error):
                print("Ошибка запуска SOCKS5: \(error)")
                exit(2)
            default: break
            }
        }
        let owner = getppid()
        while true {
            try await Task.sleep(for: .seconds(2))
            if ProcessInfo.processInfo.environment["APPTUNNEL_MANAGED"] == "1", getppid() != owner {
                return
            }
        }
    }
}

func validDomain(_ name: String) -> Bool {
    let labels = name.split(separator: ".", omittingEmptySubsequences: false)
    return name.utf8.count <= 253 && labels.count > 1 && labels.last?.contains(where: \.isLetter) == true
        && labels.allSatisfy { label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
}

func allowedIPv4(_ ip: IPv4Address) -> Bool {
    let first = ip.rawValue[0]
    return first != 0 && first != 127 && first < 224 && !ip.isLinkLocal
}

func socksHost(_ name: String) -> NWEndpoint.Host? {
    if let ip = IPv4Address(name) {
        return allowedIPv4(ip) ? .ipv4(ip) : nil
    }
    return validDomain(name) ? .name(name, nil) : nil
}

func connectHost(_ header: Data) -> NWEndpoint.Host? {
    guard header.count <= 8192, header.suffix(4) == Data("\r\n\r\n".utf8),
          let request = String(data: header, encoding: .ascii),
          let line = request.components(separatedBy: "\r\n").first else { return nil }
    let parts = line.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "CONNECT", parts[1].hasSuffix(":443"),
          parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { return nil }
    return socksHost(String(parts[1].dropLast(4)))
}

private final class Session: @unchecked Sendable {
    let client: NWConnection
    let interface: NWInterface
    let onClose: @Sendable () -> Void
    var upstream: NWConnection?
    var httpConnect = false
    var connected = false
    var closed = false
    var finishedSides = 0

    init(_ client: NWConnection, _ interface: NWInterface, onClose: @escaping @Sendable () -> Void) {
        self.client = client
        self.interface = interface
        self.onClose = onClose
    }

    func close() {
        guard !closed else { return }
        closed = true
        client.cancel()
        upstream?.cancel()
        onClose()
    }

    func read(_ count: Int, then: @escaping @Sendable ([UInt8]) -> Void) {
        client.receive(minimumIncompleteLength: count, maximumLength: count) { [self] data, _, _, error in
            guard !closed, error == nil, let data, data.count == count else { close(); return }
            then(Array(data))
        }
    }

    func reply(_ code: UInt8) {
        let response: Data
        if httpConnect {
            let status = code == 0 ? "200 Connection Established" : "502 Bad Gateway"
            response = Data("HTTP/1.1 \(status)\r\n\r\n".utf8)
        } else {
            response = Data([5, code, 0, 1, 0, 0, 0, 0, 0, 0])
        }
        client.send(content: response, completion: .contentProcessed { [self] error in
            guard code == 0, error == nil, let upstream, !closed else { close(); return }
            relay(client, upstream)
            relay(upstream, client)
        })
    }

    func start(allowConnect: Bool) {
        client.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            if self?.connected == false { self?.close() }
        }
        read(2) { [self] header in
            if allowConnect, header == Array("CO".utf8) {
                httpConnect = true
                readConnect(Data(header))
                return
            }
            guard header[0] == 5, header[1] > 0 else { close(); return }
            read(Int(header[1])) { [self] methods in
                let allowed = methods.contains(0)
                client.send(content: Data([5, allowed ? 0 : 255]), completion: .contentProcessed { [self] error in
                    guard allowed, error == nil else { close(); return }
                    request()
                })
            }
        }
    }

    func readConnect(_ prefix: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192 - prefix.count) { [self] data, _, done, error in
            guard !closed, error == nil, !done, let data else { close(); return }
            let header = prefix + data
            if header.range(of: Data("\r\n\r\n".utf8)) == nil && header.count < 8192 {
                readConnect(header)
                return
            }
            guard let host = connectHost(header) else { close(); return }
            openRemote(host, port: 443)
        }
    }

    func request() {
        read(4) { [self] header in
            guard header[0] == 5, header[2] == 0 else { close(); return }
            guard header[1] == 1 else { reply(7); return }
            switch header[3] {
            case 1:
                read(4) { [self] bytes in
                    guard let ip = IPv4Address(Data(bytes)), allowedIPv4(ip) else { reply(2); return }
                    connect(.ipv4(ip))
                }
            case 3:
                read(1) { [self] length in
                    guard length[0] > 0 else { reply(8); return }
                    read(Int(length[0])) { [self] bytes in
                        let name = String(decoding: bytes, as: UTF8.self)
                        guard let host = socksHost(name) else { reply(8); return }
                        connect(host)
                    }
                }
            default: reply(8)
            }
        }
    }

    func connect(_ host: NWEndpoint.Host) {
        read(2) { [self] bytes in
            let number = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            guard number > 0, let port = NWEndpoint.Port(rawValue: number) else { reply(2); return }
            openRemote(host, port: port)
        }
    }

    func openRemote(_ host: NWEndpoint.Host, port: NWEndpoint.Port) {
        let config = NWParameters.tcp
        config.requiredInterface = interface
        (config.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let remote = NWConnection(host: host, port: port, using: config)
        upstream = remote
        remote.stateUpdateHandler = { [weak self, weak remote] state in
            guard let self, !closed else { return }
            switch state {
            case .ready:
                guard !connected else { return }
                connected = true
                reply(0)
            case .failed, .waiting:
                remote?.stateUpdateHandler = nil
                if connected { close() } else { reply(5) }
            default: break
            }
        }
        remote.start(queue: .main)
    }

    func relay(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, error in
            guard !closed, error == nil else { close(); return }
            to.send(content: data, contentContext: done ? .finalMessage : .defaultMessage,
                    isComplete: true, completion: .contentProcessed { [self] error in
                guard !closed, error == nil else { close(); return }
                if done {
                    finishedSides += 1
                    if finishedSides == 2 { close() }
                } else {
                    relay(from, to)
                }
            })
        }
    }
}
