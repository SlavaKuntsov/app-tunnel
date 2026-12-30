import SwiftUI
import UniformTypeIdentifiers

struct Panel: View {
    @ObservedObject var model: Controller

    var body: some View {
        let state = model.state
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "arrow.triangle.branch").font(.title).foregroundStyle(.teal)
                VStack(alignment: .leading) {
                    Text("AppTunnel").font(.title2.bold())
                    Text(state.vpn.isEmpty ? "Urban VPN не подключён" : "Urban VPN · " + state.vpn)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Circle().fill(model.active ? Color.green : state.ready ? .teal : .secondary).frame(width: 10)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.modeTitle).font(.headline)
                    Text(model.active && !model.wholeMac
                         ? "Остальные приложения выходят напрямую по IPv4."
                         : model.session != nil || model.changingMode
                         ? "Дождитесь смены режима. macOS может запросить права администратора."
                         : state.vpnDefault ? "Обычные подключения идут через Urban VPN." : "Подключите Urban VPN для выбора режима.")
                        .fixedSize(horizontal: false, vertical: true)
                    if state.ready {
                        Text("SOCKS5  127.0.0.1:19851").font(.callout.monospaced()).textSelection(.enabled)
                    }
                    if model.active && !model.wholeMac {
                        Button("VPN для всего Mac") { Task { await model.useWholeMac() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.switching || model.changingMode || model.apps.contains { $0.busy })
                    } else if model.session == nil {
                        Button("VPN только для выбранных") { Task { await model.start(split: true) } }
                            .buttonStyle(.borderedProminent).disabled(!model.canStartSelected)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            HStack {
                Image(systemName: "globe").foregroundStyle(.teal).frame(width: 26)
                VStack(alignment: .leading) {
                    Text("Google Chrome").bold()
                    Text(model.wholeMac ? "Через Urban VPN" : model.switching ? "Переключение…" : model.chromeStatus).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.chrome == .offline {
                    Button("Расширение", action: model.setupChrome)
                } else {
                    Button(model.chrome == .system ? "Напрямую" : "Сбросить") {
                        Task { await model.selectChrome(model.chrome == .system ? .direct : .system) }
                    }
                    Toggle("VPN", isOn: Binding(get: { model.chrome == .vpn }, set: { enabled in
                        Task { await model.selectChrome(enabled ? .vpn : .direct) }
                    })).toggleStyle(.switch).disabled(model.chrome == .blocked)
                }
            }.disabled(model.switching || model.wholeMac || model.changingMode)
            Divider()
            HStack {
                Text("Приложения").font(.headline)
                Spacer()
                Button("Добавить", systemImage: "plus") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.applicationBundle]
                    panel.directoryURL = URL(fileURLWithPath: "/Applications")
                    panel.prompt = "Добавить"
                    if panel.runModal() == .OK, let url = panel.url { model.addApp(url) }
                }
            }
            if model.apps.isEmpty {
                Text("Добавьте приложение и выберите режим запуска.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.apps, id: \.bundleID) { app in
                            appRow(app).frame(height: 48)
                        }
                    }
                }.frame(height: CGFloat(min(model.apps.count, 3)) * 48)
            }
            Divider()
            row("Telegram", icon: "paperplane", online: state.telegram, action: "Настроить", run: model.openTelegram)
            Text(model.wholeMac ? "Индивидуальные настройки временно приостановлены. Переключение действует на новые подключения." : "Запускайте приложения кнопкой ▶. Режим действует на новые соединения. Приложение может игнорировать прокси.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.notice.isEmpty {
                Text(model.notice).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Скрыть") { NSApp.keyWindow?.orderOut(nil) }
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }
            }
        }
        .padding(20).frame(width: 416)
    }

    private func appRow(_ app: DesktopApp) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: app.icon).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading) {
                Text(app.name).bold().lineLimit(1).help(app.choice.url.path)
                Text(app.managed ? (app.route.isEmpty ? "Прокси остановлен" : "Прокси · " + app.route) :
                     app.running ? "Вне AppTunnel · ⌘Q" : "Режим запуска")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !app.managed || app.route.isEmpty {
                Button {
                    Task { await model.open(app) }
                } label: {
                    Image(systemName: app.running && !app.managed ? "macwindow" : "play.fill")
                }.help(app.running && !app.managed ? "Показать окно" : "Запустить прокси и приложение")
            }
            Toggle("VPN", isOn: Binding(get: { app.choice.vpn }, set: { enabled in
                Task { await model.toggle(app, vpn: enabled) }
            })).toggleStyle(.switch).disabled(model.wholeMac)
            Button {
                model.removeApp(app)
            } label: {
                Image(systemName: "xmark").frame(width: 20, height: 24)
            }.buttonStyle(.borderless).disabled(app.managed)
                .help(app.managed ? "Сначала завершите приложение через ⌘Q" : "Убрать из списка")
        }.disabled(model.changingMode || app.busy || (app.server != nil && app.route.isEmpty))
    }

    private func row(_ title: String, icon: String, online: Bool, action: String, run: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(.teal).frame(width: 26)
            VStack(alignment: .leading) {
                Text(title).bold()
                Text(online ? "Есть соединение" : "Нет соединения с прокси").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action, action: run).disabled(!model.state.ready)
        }
    }
}

@main @MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = Controller()
    private var window: NSWindow!
    private var item: NSStatusItem!

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "AppTunnel")
        item.button?.target = self
        item.button?.action = #selector(show)
        window = NSWindow(contentViewController: NSHostingController(rootView: Panel(model: model)))
        window.styleMask = [.titled, .closable]
        window.title = "AppTunnel"
        window.isReleasedWhenClosed = false
        window.center()
        show()
        Task {
            var pendingChromeVPN = true
            while !Task.isCancelled {
                await model.refresh()
                await model.applyDefaultMode()
                if pendingChromeVPN, model.state.ready, model.chrome != .offline,
                   model.chrome != .blocked, !model.wholeMac, !model.switching {
                    pendingChromeVPN = false
                    await model.selectChrome(.vpn)
                }
                item.button?.contentTintColor = model.active ? .systemGreen : nil
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    @objc func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }
}
