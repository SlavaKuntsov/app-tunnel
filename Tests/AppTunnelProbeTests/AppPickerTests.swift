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
