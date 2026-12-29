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
    var vpnDefault = false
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
            .map { $0.split(separator: " ") }.filter { $0.count >= 4 }
        state.vpnDefault = rows.contains { $0[0] == "default" && $0[3] == state.vpn && !$0[2].contains("I") }
        let prefixes = rows.filter { $0[0].hasSuffix("/1") }
        state.direct = prefixes.filter { $0[3] == "en0" && !$0[2].contains("I") }.count == 2
        state.scoped = prefixes.filter { $0[3] == state.vpn && $0[2].contains("I") }.count == 2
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

struct AppChoice: Codable {
    let url: URL
    let bundleID: String
    var vpn = true

    func launchArguments(port: UInt16) -> [String] {
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        let chromium = ["Electron Framework", "Chromium Framework", "Google Chrome Framework"]
        guard bundleID == "com.openai.codex" || chromium.contains(where: {
            FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("\($0).framework").path)
        }) else { return [] }
        return ["--proxy-server=socks5://127.0.0.1:\(port)", "--disable-quic"]
    }

    init?(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty,
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        self.url = url
        bundleID = id
    }
}

@MainActor @Observable
final class DesktopApp {
    let name: String
    var choice: AppChoice
    var bundleID: String { choice.bundleID }
    let icon: NSImage
    var port: NWEndpoint.Port = .any
    var server: SocksServer?
    var process: Process?
    var route = ""
    var busy = false
    var running = false
    var managed: Bool { process?.isRunning == true }
    var instance: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    init(_ choice: AppChoice) {
        self.choice = choice
        name = choice.url.deletingPathExtension().lastPathComponent
        icon = NSWorkspace.shared.icon(forFile: choice.url.path)
    }

    func stop() {
        server?.stop()
        server = nil
        if !managed { port = .any }
        route = ""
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

    @Published private(set) var wholeMac = false
    @Published private(set) var changingMode = false
    private var attemptedVPN = ""
    private var previousChrome: Mode?
    private var routeLifetime: Process?

    var canStartSelected: Bool {
        state.vpnDefault && !state.direct && !state.scoped && session == nil && !changingMode
    }

    var modeTitle: String {
        if active && !wholeMac { return "VPN только для выбранных" }
        if session != nil || changingMode { return "Переключение режима…" }
        if state.direct || state.scoped { return "Проверьте маршруты IPv4" }
        return state.vpnDefault ? (wholeMac ? "VPN для всего Mac" : "Системный VPN") : "Системные настройки"
    }

    func applyDefaultMode() async {
        if state.vpn.isEmpty { attemptedVPN = ""; return }
        guard !wholeMac, canStartSelected, attemptedVPN != state.vpn else { return }
        attemptedVPN = state.vpn
        await start(split: true)
    }

    func useWholeMac() async {
        guard active, !changingMode, !switching, !apps.contains(where: { $0.busy }) else { return }
        changingMode = true
        defer { changingMode = false }
        do {
            guard let vpn = try await interfaces().first(where: { $0.name == bound }), active else {
                notice = "Проверьте Urban VPN."
                return
            }
            if chrome == .direct || chrome == .vpn {
                let saved = chrome
                try Link.write("request", .system)
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(100))
                    chrome = Link.read("status", fallback: .offline)
                    if chrome == .system { break }
                }
                guard chrome == .system, active else {
                    try Link.write("request", saved)
                    notice = "Chrome не подтвердил смену режима."
                    return
                }
                previousChrome = saved
            }
            for app in apps where app.server != nil {
                app.server?.route(to: vpn)
                app.route = bound
            }
            wholeMac = true
            stopping = true
            notice = ""
            endRoutes()
        } catch { notice = "Не удалось переключить приложения на VPN." }
    }

    private func restoreChoices() async {
        guard wholeMac, active, !changingMode else { return }
        changingMode = true
        defer { changingMode = false }
        do {
            guard let direct = try await interfaces().first(where: { $0.name == "en0" }), active else {
                notice = "Не удалось восстановить прямое подключение."
                return
            }
            if let previousChrome { try Link.write("request", previousChrome) }
            previousChrome = nil
            for app in apps where app.server != nil && !app.choice.vpn {
                app.server?.route(to: direct)
                app.route = "en0"
            }
            wholeMac = false
        } catch { notice = "Не удалось восстановить настройки приложений." }
    }

    private func endRoutes() {
        if let routeLifetime, routeLifetime.isRunning { routeLifetime.terminate() }
        routeLifetime = nil
    }

    @Published var state = Snapshot()
    @Published var notice = ""
    @Published var proxy: Process?
    @Published var session: Process?
    private var bound = ""
    @Published private(set) var apps: [DesktopApp] = []
    private let defaults: UserDefaults
    private let appsKey = "desktopApps.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: appsKey) {
            do {
                for choice in try JSONDecoder().decode([AppChoice].self, from: data) {
                    apps.append(DesktopApp(choice))
                }
            } catch {
                notice = "Не удалось прочитать список приложений."
            }
        } else {
            for id in ["com.openai.codex", "ai.opencode.desktop"] {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
                   let choice = AppChoice(url), choice.bundleID == id { apps.append(DesktopApp(choice)) }
            }
        }
    }

    private func saveApps() {
        do {
            defaults.set(try JSONEncoder().encode(apps.map(\.choice)), forKey: appsKey)
        } catch {
            notice = "Не удалось сохранить список приложений."
        }
    }

    func addApp(_ url: URL) {
        guard let choice = AppChoice(url) else {
            notice = "Выберите исполняемое приложение macOS."
            return
        }
        switch choice.bundleID {
        case "local.apptunnel.menu": notice = "AppTunnel нельзя добавить в список."
        case "com.google.Chrome": notice = "Для Chrome используйте строку расширения."
        case "com.tdesktop.Telegram", "ru.keepcoder.Telegram": notice = "Для Telegram используйте «Настроить»."
        default:
            guard !apps.contains(where: { $0.bundleID == choice.bundleID }) else {
                notice = "Приложение уже в списке."
                return
            }
            notice = ""
            apps.append(DesktopApp(choice))
            saveApps()
        }
    }

    func removeApp(_ app: DesktopApp) {
        guard !app.managed, !app.busy, app.server == nil else { return }
        apps.removeAll { $0 === app }
        notice = ""
        saveApps()
    }

    func toggle(_ app: DesktopApp, vpn: Bool) async {
        if app.managed {
            await setRoute(for: app, vpn: vpn)
        } else {
            app.choice.vpn = vpn
            saveApps()
        }
    }

    private var stopping = false
    var active: Bool { session != nil && state.direct && state.scoped && state.ready }

    func refresh() async {
        chrome = Link.read("status", fallback: .offline)
        if directProxy?.isRunning == false { resetChrome() }
        let pid = proxy?.processIdentifier
        do {
            let next = try await Task.detached { try Snapshot.read(pid: pid) }.value
            guard pid == proxy?.processIdentifier else { return }
            state = next
            for app in apps {
                app.running = app.instance != nil
                if !app.route.isEmpty && app.route != "en0" && app.route != next.vpn {
                    app.stop()
                    notice = "Интерфейс VPN изменился. Повторно включите прокси \(app.name)."
                }
            }
            if pid != nil && (next.vpn != bound || !next.ready) {
                stop()
                notice = "Проверьте Urban VPN и порт 19851."
            } else if !stopping {
                await restoreChoices()
            }
        } catch {
            guard pid == proxy?.processIdentifier else { return }
            if pid != nil { stop() }
            state = Snapshot()
            notice = "Не удалось проверить сеть или подключение прокси."
        }
    }

    func start(split: Bool) async {
        guard !changingMode, !split || canStartSelected else { return }
        changingMode = true
        defer { changingMode = false }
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
            // Keep the VPN proxy alive for Telegram while the privileged helper rolls back.
            let lifetime = tool("/bin/cat", [])
            lifetime.standardInput = Pipe()
            try lifetime.run()
            routeLifetime = lifetime
            let job = tool("/usr/bin/osascript", ["-e", auth, script, String(getpid()), String(lifetime.processIdentifier), bound])
            job.terminationHandler = { process in
                Task { @MainActor in
                    self.endRoutes()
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
            endRoutes()
            notice = "Не удалось запустить AppTunnel. Проверьте сборку и подключение."
        }
    }

    func stop() {
        stopping = true
        endRoutes()
        wholeMac = false
        previousChrome = nil
        resetChrome()
        if let proxy, proxy.isRunning { proxy.terminate() }
        proxy = nil
        state.ready = false
        for app in apps { app.stop() }
        state.telegram = false
    }

    func open(_ app: DesktopApp) async {
        if !app.managed, let instance = app.instance {
            instance.activate()
            notice = "Завершите \(app.name) через ⌘Q и запустите его из AppTunnel."
            return
        }
        await setRoute(for: app, vpn: app.choice.vpn)
    }

    private func setRoute(for app: DesktopApp, vpn: Bool) async {
        guard apps.contains(where: { $0 === app }), !app.busy else { return }
        app.busy = true
        defer { app.busy = false }
        let name = (wholeMac || vpn) ? state.vpn : "en0"
        do {
            guard let nic = try await interfaces().first(where: { $0.name == name }) else {
                notice = "Нужный интерфейс недоступен. Проверьте Urban VPN и Wi-Fi."
                return
            }
            if let server = app.server {
                guard !app.route.isEmpty else { return }
                server.route(to: nic)
                app.route = name
                app.choice.vpn = vpn
                saveApps()
                notice = "Новый маршрут действует для новых соединений \(app.name)."
                return
            }
            let server = try SocksServer(interface: nic, port: app.port, allowConnect: true)
            app.server = server
            server.start { [weak self, weak server, weak app] status in
                Task { @MainActor in
                    guard let self, let app, let server, app.server === server else { return }
                    switch status {
                    case .ready:
                        guard let port = server.port else {
                            app.stop()
                            self.notice = "Не удалось определить порт прокси."
                            return
                        }
                        app.port = port
                        app.route = name
                        app.choice.vpn = vpn
                        self.saveApps()
                        self.launch(app)
                    case .failed, .waiting:
                        app.stop()
                        self.notice = "Не удалось открыть порт прокси для \(app.name)."
                    default: break
                    }
                }
            }
        } catch { notice = "Не удалось открыть прокси \(app.name)." }
    }

    private func launch(_ app: DesktopApp) {
        if app.managed { return }
        guard app.instance == nil else {
            app.stop()
            notice = "Сначала завершите \(app.name) через ⌘Q."
            return
        }
        guard let bundle = Bundle(url: app.choice.url), bundle.bundleIdentifier == app.bundleID,
              let executable = bundle.executableURL else {
            app.stop()
            notice = "Не удалось найти \(app.name). Удалите запись и добавьте приложение заново."
            return
        }
        let child = tool(executable.path, app.choice.launchArguments(port: app.port.rawValue))
        var env = ProcessInfo.processInfo.environment
        env["HTTPS_PROXY"] = "http://127.0.0.1:\(app.port.rawValue)"
        env["ALL_PROXY"] = "socks5h://127.0.0.1:\(app.port.rawValue)"
        env["NO_PROXY"] = "localhost,127.0.0.1,::1"
        child.environment = env
        child.terminationHandler = { [weak app] process in
            Task { @MainActor in
                guard let app, app.process === process else { return }
                app.process = nil
                app.stop()
            }
        }
        do {
            try child.run()
            app.process = child
            notice = "Запущено приложение \(app.name). Оставьте AppTunnel работающим."
        } catch {
            app.stop()
            notice = "Не удалось открыть \(app.name)."
        }
    }

    func openTelegram() {
        guard state.ready, let url = URL(string: "tg://socks?server=127.0.0.1&port=19851") else { return }
        notice = NSWorkspace.shared.open(url) ? "Подтвердите прокси в Telegram. Перед остановкой отключите его в настройках Telegram." : "Не удалось открыть Telegram."
    }
}
