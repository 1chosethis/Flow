"""Run the actual Relay coordinator with isolated defaults and deterministic transports."""
from pathlib import Path
from tempfile import TemporaryDirectory
from subprocess import run
import sys

root = Path(__file__).resolve().parents[1]
routes = (root/"Routes.swift").read_text()
site = (root/"SiteCheck.swift").read_text()
engine = (root/"RelayEngine.swift").read_text()
panel = (root/"RelayPanel.swift").read_text()
source = """
import SwiftUI
import Network
import WebKit
import UniformTypeIdentifiers
let accent = Color.blue
func L(_ ru:String,_ en:String)->String { ru }
func runShieldCurl(_ args:[String])->(Int32,String) { fatalError() }
let prefs = UserDefaults(suiteName:"relay-fixture-"+UUID().uuidString)!
class Delegate:NSObject,NSApplicationDelegate { func hide() {} }
struct SiteCheck {
"""
source += site[site.index("    static func domain"):site.index("    static func run")] + "}\n"
source += routes[routes.index("struct SiteRoute:"):routes.index("private typealias RouteState")]
source += engine[engine.index("enum RelaySlot:"):engine.index("    static func cautious()")]
source += """
    static var vpn = false
    static func cautious() async -> Bool { vpn }
}
enum RelayHTTP {
    static var answers = [RelayOutcome]()
    static var calls = 0
    static func probe(_ host:String,via route:SiteRoute?) async -> RelayOutcome {
        precondition(!answers.isEmpty)
        calls += 1
        let answer = answers.removeFirst()
        try? await Task.sleep(nanoseconds:10_000_000)
        return answer
    }
}
@MainActor enum RouteWindow {
    static var failure:(()->Void)?
    static func openRelay(host:String,route:SiteRoute?,label:String,failed:@escaping ()->Void) { failure = failed }
    static func closeRelay() { failure = nil }
}
"""
source += panel[panel.index("private typealias DeskState"):panel.index("struct RelayRow:")].replace("UserDefaults.standard","prefs")
source += panel[panel.index("private enum RelayPrompt:"):]
source += """
@MainActor func check() async {
    let d = RelayDesk.shared
    func wait() async {
        for _ in 0..<100 where d.busy { try? await Task.sleep(nanoseconds:5_000_000) }
        precondition(!d.busy)
    }
    d.compare()
    precondition(!d.enabled && RelayHTTP.calls == 0)
    if CommandLine.arguments.count > 1 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        d.show()
        try? await Task.sleep(nanoseconds:700_000_000)
        let v = NSApp.windows.first(where:{$0.title.contains("Relay")})!.contentView!
        v.layoutSubtreeIfNeeded()
        let rep = v.bitmapImageRepForCachingDisplay(in:v.bounds)!
        v.cacheDisplay(in:v.bounds,to:rep)
        try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
    }
    guard #available(macOS 14,*) else { exit(0) }
    precondition(d.endpoints("socks5://127.0.0.1:1080","https://proxy.example.org:443"))
    d.toggle()
    d.set(.auto,.first)
    let good:[RelayOutcome] = [.network,.page,.network,.page,.page]
    RelayHTTP.answers = good
    d.compare(); await wait()
    precondition(d.selected == .second && d.rule.slot == .first && RelayHTTP.calls == 5)
    d.openSite(); RouteWindow.failure?()
    precondition(d.selected == nil && d.active == .first)
    RelayHTTP.answers = Array(good.prefix(4))
    d.compare(); await wait()
    precondition(d.recommendation == .second && d.selected == nil)
    d.pick(1); d.set(.auto,.first)
    RelayHTTP.answers = Array(good.prefix(4))+[.trust]
    d.compare(); await wait()
    precondition(d.selected == nil)
    RelayHTTP.answers = [.trust]
    d.compare(); await wait()
    precondition(d.samples.count == 1 && d.selected == nil)
    RelayPolicy.vpn = true
    RelayHTTP.answers = [.network]
    d.compare(); await wait()
    precondition(d.samples.count == 1 && d.selected == nil)
    RelayPolicy.vpn = false
    d.set(.manual,.second)
    RelayHTTP.answers = [.page]
    d.compare(); await wait()
    precondition(d.active == .second && d.samples.count == 1)
    d.revert()
    precondition(d.active == .first && d.rule.mode == .auto)
    RelayHTTP.answers = good
    d.compare()
    try? await Task.sleep(nanoseconds:2_000_000)
    d.invalidate()
    try? await Task.sleep(nanoseconds:40_000_000)
    precondition(!d.busy && d.samples.isEmpty && d.selected == nil)
    d.toggle()
    precondition(!d.enabled)
    let stored = RelayLibrary.parse(prefs.data(forKey:"relayLibrary1")!)
    precondition(stored?.rules[1].slot == .first)
    for key in ["relayLibrary1","relayPrimary1","relayBackup1"] { prefs.removeObject(forKey:key) }
    print("Relay coordinator: consent, switching, rollback, cooldown, trust, VPN, manual, persistence and cancellation passed")
    exit(0)
}
Task { @MainActor in await check() }
if CommandLine.arguments.count > 1 { NSApplication.shared.run() } else { dispatchMain() }
"""
with TemporaryDirectory() as folder:
    path = Path(folder)
    (path/"main.swift").write_text(source)
    run(["xcrun","swiftc","-swift-version","5","-module-cache-path",str(root/".build/cache"),"main.swift","-o","test"],cwd=path,check=True)
    run(["sandbox-exec","-p","(version 1)(allow default)(deny network*)",str(path/"test"),*sys.argv[1:]],cwd=path,timeout=15,check=True)
