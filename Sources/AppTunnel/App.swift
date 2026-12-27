import SwiftUI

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
                    Text(model.active ? "Раздельная маршрутизация" : model.session != nil ? "Ожидание macOS или отката…" : state.ready ? "Прокси включён" : "Системные маршруты")
                        .font(.headline)
                    Text(state.direct ? "Обычные IPv4-соединения идут через en0." : "Системные маршруты без изменений.")
                    Text(state.ready ? "SOCKS5  127.0.0.1:19851" : model.chrome == .direct ? "SOCKS5  127.0.0.1:19852" : "SOCKS5 выключен").font(.callout.monospaced()).textSelection(.enabled)
                    HStack {
                        if model.session == nil {
                            Button("Разделить трафик") { model.confirm = true }
                                .buttonStyle(.borderedProminent).disabled(state.vpn.isEmpty || state.direct)
                        }
                        if model.running {
                            Button("Остановить") { model.stop() }.disabled(model.switching || (model.session != nil && model.proxy == nil))
                        } else {
                            Button("Только прокси") { Task { await model.start(split: false) } }.disabled(state.vpn.isEmpty)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            HStack {
                Image(systemName: "globe").foregroundStyle(.teal).frame(width: 26)
                VStack(alignment: .leading) {
                    Text("Google Chrome").bold()
                    Text(model.switching ? "Переключение…" : model.chromeStatus).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.chrome == .offline {
                    Button("Расширение") {
                        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("ChromeExtension")
                        NSWorkspace.shared.open(folder)
                    }
                } else {
                    Button(model.chrome == .system ? "Напрямую" : "Сбросить") {
                        Task { await model.selectChrome(model.chrome == .system ? .direct : .system) }
                    }
                    Toggle("VPN", isOn: Binding(get: { model.chrome == .vpn }, set: { enabled in
                        Task { await model.selectChrome(enabled ? .vpn : .direct) }
                    })).toggleStyle(.switch).disabled(model.chrome == .blocked)
                }
            }.disabled(model.switching)
            Divider()
            HStack {
                Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.teal).frame(width: 26)
                VStack(alignment: .leading) {
                    Text("ChatGPT").bold()
                    Text(model.managedChat ? (model.chatRoute.isEmpty ? "Прокси остановлен" : "Новые соединения · " + model.chatRoute) :
                         model.chatRunning ? "Запущен без AppTunnel" : "Основной профиль").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.managedChat {
                    Toggle("VPN", isOn: Binding(get: { model.chatRoute.hasPrefix("utun") }, set: { enabled in
                        Task { await model.setChat(vpn: enabled) }
                    })).toggleStyle(.switch)
                } else {
                    Button(model.chatRunning ? "Показать окно" : "Запустить с VPN") {
                        Task { await model.openChat() }
                    }
                }
            }.disabled(model.chatBusy)
            Divider()
            row("Telegram", icon: "paperplane", online: state.telegram, action: "Настроить", run: model.openTelegram)
            Text("Для переключения запустите ChatGPT из AppTunnel. Открытые соединения сохраняют прежний маршрут. Звонки, DNS и IPv6 могут идти другим путём.")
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
        .alert("Вывести обычный IPv4-трафик напрямую?", isPresented: $model.confirm) {
            Button("Отмена", role: .cancel) {}
            Button("Включить") { Task { await model.start(split: true) } }
        } message: {
            Text("До остановки сеанса сайты могут видеть IP провайдера. Это затронет и уже открытые приложения. Через VPN пойдут подключения к локальному прокси. macOS запросит права администратора.")
        }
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
            while !Task.isCancelled {
                await model.refresh()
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
