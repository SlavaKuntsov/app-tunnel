import TunnelCore
import Network
import ChromeLink
import SwiftUI
import AppKit

private func tool(_ path: String, _ arguments: [String]) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    return process
}

private func output(_ path: String, _ arguments: [String]) throws -> String {
    let process = tool(path, arguments)
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return String(decoding: data, as: UTF8.self)
}

struct Snapshot: Sendable {
    var vpn = ""
    var direct = false
    var scoped = false
    var ready = false
    var telegram = false

    static func read(pid: Int32?) throws -> Snapshot {
        var state = Snapshot()
        let status = try output("/usr/sbin/scutil", ["--nc", "status", "Urban VPN Desktop"])
        if status.hasPrefix("Connected\n"),
           let line = status.split(separator: "\n").first(where: { $0.contains("InterfaceName :") }),
           let name = line.split(separator: " ").last, name.wholeMatch(of: /utun[0-9]+/) != nil {
            state.vpn = String(name)
        }
        let rows = try output("/usr/sbin/netstat", ["-rn", "-f", "inet"]).split(separator: "\n")
            .map { $0.split(separator: " ") }.filter { $0.count >= 4 && $0[0].hasSuffix("/1") }
        state.direct = rows.filter { $0[3] == "en0" && !$0[2].contains("I") }.count == 2
        state.scoped = rows.filter { $0[3] == state.vpn && $0[2].contains("I") }.count == 2
        if let pid {
            let sockets = try output("/usr/sbin/lsof", ["-nP", "-iTCP:19851", "-Fpcn"])
            var command = ""
            var owner = ""
            for line in sockets.split(separator: "\n") {
                if line.first == "p" { owner = String(line.dropFirst()) }
                if line.first == "c" { command = String(line.dropFirst()) }
                if line == "n127.0.0.1:19851", owner == String(pid) { state.ready = true }
                if line.hasSuffix("->127.0.0.1:19851") {
                    if command == "Telegram" { state.telegram = true }
                }
            }
        }
        return state
    }
}

@MainActor
final class Controller: ObservableObject {
    @Published var chrome = Mode.offline
    @Published var switching = false
    private var directProxy: Process?
    var chromeStatus: String {
        switch chrome {
        case .vpn: "Через Urban VPN"
        case .direct: "Напрямую · en0"
        case .system: "Настройки браузера"
        case .blocked: "Прокси занят другим расширением или политикой"
        case .offline: "Расширение не подключено"
        case .error: "Ошибка настройки прокси"
        }
    }

    private func launchProxy(_ nic: String, port: String) throws -> Process {
        guard let helper = Bundle.main.path(forAuxiliaryExecutable: "AppTunnelProbe") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let child = tool(helper, ["socks", nic, port])
        child.environment = ["APPTUNNEL_MANAGED": "1"]
        try child.run()
        return child
    }

    func setupChrome() {
        guard let resources = Bundle.main.resourceURL,
              let bridge = Bundle.main.url(forAuxiliaryExecutable: "ChromeBridge") else {
            notice = "Проверьте установку AppTunnel."
            return
        }
        do {
            let template = try Data(contentsOf: resources.appendingPathComponent("ChromeHost.json"))
            guard var host = try JSONSerialization.jsonObject(with: template) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            host["path"] = bridge.path
            let folder = URL.applicationSupportDirectory.appendingPathComponent("Google/Chrome/NativeMessagingHosts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: host, options: .prettyPrinted)
            try data.write(to: folder.appendingPathComponent("local.apptunnel.chrome.json"), options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([resources.appendingPathComponent("ChromeExtension")])
            notice = "Перетащите папку ChromeExtension в chrome://extensions в режиме разработчика."
        } catch {
            notice = "Не удалось настроить Chrome. " + error.localizedDescription
        }
    }

    func selectChrome(_ mode: Mode) async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        do {
            if mode == .vpn && !state.ready {
                await start(split: false)
                guard state.ready else { throw CocoaError(.fileReadUnknown) }
            }
            if mode == .direct && directProxy?.isRunning != true {
                let child = try launchProxy("en0", port: "19852")
                directProxy = child
                try await Task.sleep(for: .milliseconds(500))
                let listener = try output("/usr/sbin/lsof", ["-nP", "-a", "-p", String(child.processIdentifier), "-iTCP:19852", "-sTCP:LISTEN", "-Fn"])
                guard child.isRunning, listener.contains("n127.0.0.1:19852") else { throw CocoaError(.fileReadUnknown) }
            }
            try Link.write("request", mode)
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(100))
                chrome = Link.read("status", fallback: .offline)
                if chrome == mode {
                    if mode != .direct { stopDirect() }
                    notice = ""
                    return
                }
            }
            throw CocoaError(.fileReadUnknown)
        } catch {
            resetChrome()
            notice = "Chrome не подтвердил переключение. Проверьте расширение и интерфейс en0."
        }
    }

    private func stopDirect() {
        if let directProxy, directProxy.isRunning { directProxy.terminate() }
        directProxy = nil
    }

    private func resetChrome() {
        do { try Link.write("request", .system) }
        catch { notice = "Не удалось сбросить прокси. Отключите расширение AppTunnel в Chrome." }
        stopDirect()
    }

    @Published var confirm = false
    @Published var state = Snapshot()
    @Published var notice = ""
    @Published var proxy: Process?
    @Published var session: Process?
    private var bound = ""
    private var chatServer: SocksServer?
    private var chatApp: Process?
    @Published var chatRoute = ""
    @Published var chatBusy = false
    @Published var chatRunning = false
    var managedChat: Bool { chatApp?.isRunning == true }
    private var stopping = false
    var active: Bool { session != nil && state.direct && state.scoped && state.ready }
    var running: Bool { proxy != nil || session != nil || directProxy != nil || chatServer != nil }

    func refresh() async {
        chrome = Link.read("status", fallback: .offline)
        if directProxy?.isRunning == false { resetChrome() }
        let pid = proxy?.processIdentifier
        do {
            let next = try await Task.detached { try Snapshot.read(pid: pid) }.value
            guard pid == proxy?.processIdentifier else { return }
            state = next
            chatRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").isEmpty
            if !chatRoute.isEmpty && chatRoute != "en0" && chatRoute != next.vpn {
                stopChat()
                notice = "Интерфейс VPN изменился. Повторно включите прокси ChatGPT."
            }
            if pid != nil && (next.vpn != bound || !next.ready) {
                stop()
                notice = "Проверьте Urban VPN и порт 19851."
            }
        } catch {
            guard pid == proxy?.processIdentifier else { return }
            if pid != nil { stop() }
            state = Snapshot()
            notice = "Не удалось проверить сеть или подключение прокси."
        }
    }

    func start(split: Bool) async {
        guard session == nil, !state.vpn.isEmpty, !state.direct else { return }
        do {
            notice = ""
            stopping = false
            if proxy == nil {
                bound = state.vpn
                proxy = try launchProxy(bound, port: "19851")
                try await Task.sleep(for: .milliseconds(500))
                await refresh()
            }
            guard split, session == nil, let proxy, proxy.isRunning, state.ready,
                  let resource = Bundle.main.url(forResource: "routes", withExtension: "sh") else { return }
            let script = try String(contentsOf: resource, encoding: .utf8)
            let auth = """
            on run argv
                set cmd to "/bin/sh -c " & quoted form of (item 1 of argv) & " routes session " & quoted form of (item 2 of argv) & " " & quoted form of (item 3 of argv) & " " & quoted form of (item 4 of argv)
                do shell script cmd with administrator privileges
            end run
            """
            let job = tool("/usr/bin/osascript", ["-e", auth, script, String(getpid()), String(proxy.processIdentifier), bound])
            job.terminationHandler = { process in
                Task { @MainActor in
                    self.session = nil
                    await self.refresh()
                    if self.state.direct || self.state.scoped {
                        self.notice = "Проверьте маршруты вручную. Остались записи /1."
                    } else if process.terminationStatus != 0 {
                        self.notice = "Проверьте разрешение macOS и сеть en0."
                    } else if !self.stopping {
                        self.notice = "Сеанс завершён из-за изменения сети."
                    }
                }
            }
            try job.run()
            session = job
        } catch {
            notice = "Не удалось запустить AppTunnel. Проверьте сборку и подключение."
        }
    }

    func stop() {
        stopping = true
        resetChrome()
        if let proxy, proxy.isRunning { proxy.terminate() }
        proxy = nil
        state.ready = false
        stopChat()
        state.telegram = false
    }

    private func stopChat() {
        chatServer?.stop()
        chatServer = nil
        chatRoute = ""
    }

    func openChat() async {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first {
            app.activate()
            if !managedChat { notice = "Завершите ChatGPT через ⌘Q и запустите его из AppTunnel." }
            return
        }
        await setChat(vpn: true)
    }

    func setChat(vpn: Bool) async {
        guard !chatBusy else { return }
        chatBusy = true
        defer { chatBusy = false }
        let name = vpn ? state.vpn : "en0"
        do {
            guard let nic = try await interfaces().first(where: { $0.name == name }) else {
                notice = "Нужный интерфейс недоступен. Проверьте Urban VPN и Wi-Fi."
                return
            }
            if let chatServer {
                chatServer.route(to: nic)
                chatRoute = name
                notice = "Новый маршрут действует для новых соединений ChatGPT."
                return
            }
            let server = try SocksServer(interface: nic, port: 19854, allowConnect: true)
            chatServer = server
            server.start { [weak self, weak server] status in
                Task { @MainActor in
                    guard let self, let server, self.chatServer === server else { return }
                    switch status {
                    case .ready:
                        self.chatRoute = name
                        self.launchChat()
                    case .failed, .waiting:
                        self.stopChat()
                        self.notice = "Порт 19854 недоступен."
                    default: break
                    }
                }
            }
        } catch { notice = "Не удалось открыть прокси ChatGPT." }
    }

    private func launchChat() {
        if managedChat { return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").isEmpty else {
            stopChat()
            notice = "Сначала завершите ChatGPT через ⌘Q."
            return
        }
        let child = tool("/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", [
            "--proxy-server=socks5://127.0.0.1:19854", "--disable-quic"
        ])
        var env = ProcessInfo.processInfo.environment
        env["HTTPS_PROXY"] = "http://127.0.0.1:19854"
        env["ALL_PROXY"] = "socks5h://127.0.0.1:19854"
        env["NO_PROXY"] = "localhost,127.0.0.1,::1"
        child.environment = env
        child.terminationHandler = { process in
            Task { @MainActor [weak self] in
                guard let self, self.chatApp === process else { return }
                self.chatApp = nil
                self.stopChat()
            }
        }
        do {
            try child.run()
            chatApp = child
            notice = "Запущен обычный профиль ChatGPT. Оставьте AppTunnel работающим."
        } catch {
            stopChat()
            notice = "Не удалось открыть /Applications/ChatGPT.app."
        }
    }

    func openTelegram() {
        guard state.ready, let url = URL(string: "tg://socks?server=127.0.0.1&port=19851") else { return }
        notice = NSWorkspace.shared.open(url) ? "Подтвердите прокси в Telegram. Перед остановкой отключите его в настройках Telegram." : "Не удалось открыть Telegram."
    }
}
