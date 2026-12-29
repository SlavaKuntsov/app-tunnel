import Foundation
import Testing
@testable import AppTunnel

@Test @MainActor func savesSelectedAppsAndRoutes() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = Controller(defaults: defaults)
    for app in model.apps { model.removeApp(app) }
    let editor = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    model.addApp(editor)
    model.addApp(editor)
    model.addApp(editor.deletingLastPathComponent())
    try #require(model.apps.count == 1)
    let first = model.apps[0]
    await model.toggle(first, vpn: false)
    model.addApp(URL(fileURLWithPath: "/System/Applications/Calculator.app"))
    let restored = Controller(defaults: defaults)
    try #require(restored.apps.count == 2)
    #expect(restored.apps[0].bundleID == "com.apple.TextEdit")
    #expect(!restored.apps[0].choice.vpn)
    #expect(restored.apps[1].choice.vpn)
    restored.removeApp(restored.apps[0])
    restored.addApp(editor)
    #expect(restored.apps.last?.choice.vpn == true)
    for app in restored.apps { restored.removeApp(app) }
    #expect(Controller(defaults: defaults).apps.isEmpty)
}

@Test func chromiumFlagsAreLimitedToCompatibleApps() throws {
    let editor = try #require(AppChoice(URL(fileURLWithPath: "/System/Applications/TextEdit.app")))
    #expect(editor.launchArguments(port: 19854).isEmpty)
    for name in ["Ghostty", "ChatGPT", "OpenCode"] {
        let url = URL(fileURLWithPath: "/Applications/\(name).app")
        guard FileManager.default.fileExists(atPath: url.path) else { continue }
        let app = try #require(AppChoice(url))
        let expected = name == "Ghostty" ? [] : ["--proxy-server=socks5://127.0.0.1:19854", "--disable-quic"]
        #expect(app.launchArguments(port: 19854) == expected)
    }
}

@Test @MainActor func selectedModeRequiresConfirmedRoutes() {
    let model = Controller()
    #expect(!model.canStartSelected)
    model.state.vpn = "utun5"
    model.state.vpnDefault = true
    #expect(model.canStartSelected)
    #expect(model.modeTitle == "Системный VPN")
    model.session = Process()
    model.state.ready = true
    model.state.direct = true
    #expect(!model.active)
    #expect(!model.canStartSelected)
    model.state.scoped = true
    #expect(model.active)
    #expect(model.modeTitle == "VPN только для выбранных")
    model.session = nil
    #expect(!model.canStartSelected)
    #expect(model.modeTitle == "Проверьте маршруты IPv4")
}
