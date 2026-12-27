import TunnelCore
import Foundation
import Network

enum ProbeError: Error {
    case invalidResponse, timeout, wrongInterface, noInterface
}

func parseAddress(_ response: String) throws -> IPv4Address {
    let parts = response.components(separatedBy: "\r\n\r\n")
    guard parts.count == 2, parts[0].hasPrefix("HTTP/1.1 200 ") || parts[0].hasPrefix("HTTP/1.0 200 "),
          let line = parts[1].split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("ip=") }),
          let address = IPv4Address(String(line.dropFirst(3))) else {
        throw ProbeError.invalidResponse
    }
    return address
}

func probe(_ interface: NWInterface?) async throws -> (IPv4Address, String) {
    let parameters = NWParameters.tls
    parameters.requiredInterface = interface
    let connection = NWConnection(host: "1.1.1.1", port: 443, using: parameters)
    defer { connection.cancel() }
    let request = "GET /cdn-cgi/trace HTTP/1.0\r\nHost: 1.1.1.1\r\nConnection: close\r\n\r\n"
    let response = AsyncThrowingStream<Data, Error> { stream in
        @Sendable func readChunk() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, done, error in
                if let data { stream.yield(data) }
                if let error { stream.finish(throwing: error) }
                else if done { stream.finish() }
                else { readChunk() }
            }
        }
        connection.start(queue: .global())
        connection.send(content: Data(request.utf8), completion: .contentProcessed { error in
            if let error { stream.finish(throwing: error) }
            else { readChunk() }
        })
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) {
            stream.finish(throwing: ProbeError.timeout)
        }
    }
    var body = Data()
    for try await chunk in response {
        body.append(chunk)
        guard body.count <= 32768 else { throw ProbeError.invalidResponse }
    }
    guard let path = connection.currentPath, let used = path.availableInterfaces.first,
          interface == nil || used.name == interface?.name else { throw ProbeError.wrongInterface }
    return (try parseAddress(String(decoding: body, as: UTF8.self)), used.name)
}

@main
struct AppTunnelProbe {
    static func main() async {
        do {
            let list = try await interfaces()
            let args = CommandLine.arguments
            if let mode = args.dropFirst().first, mode == "socks" || mode == "chat" {
                guard args.count == 4, let nic = list.first(where: { $0.name == args[2] }),
                      let number = UInt16(args[3]), number >= 1024,
                      let port = NWEndpoint.Port(rawValue: number) else {
                    print("AppTunnelProbe socks <интерфейс> <порт 1024…65535>")
                    exit(2)
                }
                try await SocksServer(interface: nic, port: port, allowConnect: mode == "chat").run()
                return
            }
            guard args.count == 3, args[1].hasPrefix("utun"),
                  let vpn = list.first(where: { $0.name == args[1] }),
                  let direct = list.first(where: { $0.name == args[2] && [.wifi, .wiredEthernet].contains($0.type) })
            else {
                print("Укажите VPN и физический интерфейс. Доступны:", Set(list.map(\.name)).sorted())
                exit(2)
            }
            var addresses: [IPv4Address] = []
            for item in [nil, vpn, direct] {
                let name = item?.name ?? "По умолчанию"
                do {
                    let (ip, route) = try await probe(item)
                    let label = addresses.first == nil ? "эталонный IP" :
                        (addresses.first == ip ? "совпадает с эталоном" : "отличается от эталона")
                    addresses.append(ip)
                    print("\(name) → \(route), HTTPS 200, \(label)")
                } catch {
                    print("\(name) — ошибка: \(error)")
                }
            }
            guard addresses.count == 3 else { exit(2) }
            guard addresses[0] == addresses[1], addresses[1] != addresses[2] else {
                print("Ожидаемое разделение адресов не подтверждено.")
                exit(1)
            }
            print("Внешние IPv4 через VPN и физический интерфейс различаются.")
        } catch {
            print(error)
            exit(2)
        }
    }
}
