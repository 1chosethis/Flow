import AppKit
import ServiceManagement
import Darwin

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let support = home.appendingPathComponent("Library/Application Support")
let zapRoot = URL(fileURLWithPath: "/Library/Application Support/ZapretMac")
let zapPrefs = support.appendingPathComponent("ZapretMac")
let tgPrefs = support.appendingPathComponent("TgWsProxy/config.json")
let job = "system/io.github.flowseal.zapretmac"
let tgID = "com.tgwsproxy.app"

enum Service: String, CaseIterable {
    case vpn = "Happ", tg = "TG WS Proxy", zap = "ZapretMac"
    var id: String { switch self { case .vpn: return "su.ffg.happ"; case .tg: return tgID; case .zap: return "io.github.flowseal.zapretmac.app" } }
    var symbol: String { switch self { case .vpn: return "lock.shield.fill"; case .tg: return "paperplane.fill"; case .zap: return "bolt.fill" } }
    var subtitle: String { switch self { case .vpn: return L("VPN по подписке", "Subscription VPN"); case .tg: return "Telegram"; case .zap: return L("Discord и YouTube", "Discord and YouTube") } }
    var url: URL? {
        if let customLocation, matches(customLocation) { return customLocation }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier:id).compactMap({$0.bundleURL}).first(where:matches) { return running }
        let paths = ["/Applications/","\(home.path)/Applications/","\(home.path)/Downloads/"].map { URL(fileURLWithPath: $0 + rawValue + ".app") }
        if let url = paths.first(where:matches) { return url }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:id), matches(app) else { return nil }
        return app
    }
}
enum Health: String { case up, down, paused, error, wait, unknown }
struct Reading: Equatable {
    var state: Health = .unknown
    var label = L("Проверка…", "Checking…")
    var info = ""
    var identifier = ""
    var observation: Observation = .ordinary
}
struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
// Worker cancellation is shared with synchronous readiness probes on their own
// queue; it never reaches unrelated processes or changes system settings.
final class ProbeCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.withLock { stopped = true } }
    var cancelled:Bool { lock.withLock { stopped } }
    private static let key = "local.flow.probeCancellation"
    static var current:ProbeCancellation? { Thread.current.threadDictionary[key] as? ProbeCancellation }
    func run<T>(_ work:() -> T) -> T {
        let dictionary = Thread.current.threadDictionary, previous = dictionary[Self.key]
        dictionary[Self.key] = self
        defer { if let previous { dictionary[Self.key] = previous } else { dictionary.removeObject(forKey:Self.key) } }
        return work()
    }
}
func command(_ path: String, _ args: [String], timeout: TimeInterval = 8,
             outputLimit:Int = 2_000_000, cancelled:() -> Bool = { false }) -> (Int32,String) {
    let token = ProbeCancellation.current
    func stopped() -> Bool { Task.isCancelled || token?.cancelled == true || cancelled() }
    guard timeout > 0, outputLimit > 0, !stopped() else { return (-1,"") }
    let process = Process(), out = Pipe()
    process.executableURL = URL(fileURLWithPath:path)
    process.arguments = args
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    let readEnd = out.fileHandleForReading, writeEnd = out.fileHandleForWriting
    defer { try? readEnd.close(); try? writeEnd.close() }
    let fd = readEnd.fileDescriptor
    let flags = fcntl(fd,F_GETFL)
    guard flags >= 0, fcntl(fd,F_SETFL,flags | O_NONBLOCK) >= 0 else { return (-1,"") }
    do { try process.run() } catch { return (-1,"") }
    try? writeEnd.close()
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    var data = Data(), buffer = [UInt8](repeating:0,count:8192)
    // A pipe may remain open in a child after its parent exits. Read only the
    // available bytes, and never wait indefinitely for EOF or waitUntilExit().
    while true {
        if stopped() || ProcessInfo.processInfo.systemUptime >= deadline {
            break
        }
        let count = buffer.withUnsafeMutableBytes { Darwin.read(fd,$0.baseAddress!,$0.count) }
        if count > 0 {
            if count > outputLimit - data.count { break }
            data.append(contentsOf:buffer.prefix(count))
            continue
        }
        if count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { break }
        if !process.isRunning {
            return (process.terminationStatus,String(decoding:data,as:UTF8.self))
        }
        Thread.sleep(forTimeInterval:0.015)
    }
    // Only the Process instance just launched by this call may be terminated.
    if process.isRunning {
        process.terminate()
        let grace = ProcessInfo.processInfo.systemUptime + 0.2
        while process.isRunning && ProcessInfo.processInfo.systemUptime < grace {
            Thread.sleep(forTimeInterval:0.01)
        }
        if process.isRunning { _ = Darwin.kill(process.processIdentifier,SIGKILL) }
    }
    return (-1,"")
}
func vpnIDs(_ list: String) -> [String] {
    list.components(separatedBy:"\n").filter { $0.contains("VPN (su.ffg.happ)") }.compactMap {
        $0.split(separator:" ").compactMap { UUID(uuidString:String($0))?.uuidString }.first
    }
}
func vpnReading() -> Reading {
    let result = command("/usr/sbin/scutil",["--nc","list"])
    guard result.0 == 0 else { return Reading(.unknown,L("Нет данных", "Unavailable"),L("Не удалось запросить список VPN в macOS.", "Couldn’t read the VPN list from macOS.")) }
    let ids = vpnIDs(result.1)
    guard ids.count == 1, let id = ids.first else {
        var r = Reading(.unknown,ids.isEmpty ? L("Нет профиля", "No profile") : L("Выбери в Happ", "Select in Happ"),L("Открой Happ и проверь профиль VPN.", "Open Happ and check the VPN profile."))
        r.observation = ids.isEmpty ? .noProfile : .multipleProfiles
        return r
    }
    let status = command("/usr/sbin/scutil",["--nc","status",id]).1.split(separator:"\n").first
    switch status {
    case "Connected": return Reading(.up,L("Подключён", "Connected"),L("Активен системный VPN-профиль Happ.", "The Happ system VPN profile is active."),id)
    case "Disconnected": return Reading(.down,L("Отключён", "Disconnected"),L("VPN-профиль Happ отключён.", "The Happ VPN profile is disconnected."),id)
    case "Connecting","Disconnecting": return Reading(.wait,L("Переход", "Changing"),L("Состояние VPN меняется.", "VPN status is changing."),id)
    default: return Reading(.unknown,L("Нет данных", "Unavailable"),L("Проверь состояние в Happ.", "Check status in Happ."))
    }
}
extension Reading {
    init(_ state: Health, _ label: String, _ info: String, _ id: String = "") { self.init(state:state,label:label,info:info,identifier:id) }
}
func tgReading() -> Reading {
    let result = command("/usr/sbin/lsof",["-nP","-a","-c","TgWsProxy","-iTCP","-sTCP:LISTEN","-Fpcn"])
    guard result.0 != -1 else { return Reading(.unknown,L("Нет данных","Unavailable"),L("Проверка порта не завершилась.","Port check did not finish.")) }
    let lines = result.1.components(separatedBy:"\n")
    var matched = false
    for line in lines {
        if line.hasPrefix("p") { matched = false }
        if line.hasPrefix("c") { matched = line == "cTgWsProxy" }
        if matched && line.hasPrefix("n") {
            let endpoint = String(line.dropFirst())
            return Reading(.up,L("Прокси готов", "Proxy ready"),endpoint,endpoint)
        }
    }
    let running = !NSRunningApplication.runningApplications(withBundleIdentifier:tgID).isEmpty
    return running ? Reading(.wait,L("Не готов", "Not ready"),L("Программа открыта, но порт прокси не обнаружен.", "The app is open, but Flow couldn’t find the proxy port.")) : Reading(.down,L("Выключен", "Off"),L("Локальный порт прокси не обнаружен.", "No local proxy port detected."))
}
func vpnRoute(_ route: String) -> Bool {
    for line in route.split(separator:"\n") {
        let pair = line.split(whereSeparator: { $0.isWhitespace })
        if pair.count == 2, pair[0] == "interface:" {
            return pair[1].hasPrefix("utun") && pair[1] != "utun50"
        }
    }
    return false
}
func zapReading(_ report: String, _ hasTunnel: Bool, vpnActive: Bool = false) -> Reading {
    if report.isEmpty { return Reading(.down,L("Нет службы", "No service"),L("macOS не показывает загруженную службу ZapretMac.", "macOS doesn’t show a loaded ZapretMac service.")) }
    let lines = report.components(separatedBy:"\n").map { $0.trimmingCharacters(in:.whitespaces) }
    let state = lines.first { $0.hasPrefix("state = ") } ?? ""
    if state == "state = running" && hasTunnel { return Reading(.up,L("Запущен", "Running"),L("Служба запущена, интерфейс utun50 доступен.", "Service running, utun50 available.")) }
    if let exit = lines.first(where:{ $0.hasPrefix("last exit code = ") }), let code = Int(exit.split(separator:" ").last ?? ""), code != 0 {
        if vpnActive && !hasTunnel && code == 1 {
            return Reading(.paused,L("Пауза при VPN", "Paused for VPN"),L("VPN активен. ZapretMac приостановлен. После отключения VPN Flow снова проверит состояние службы.", "VPN active. ZapretMac is paused. Flow checks the service again when the VPN disconnects."))
        }
        return Reading(.error,L("Сбой запуска", "Startup failed"),L("Служба завершилась с кодом \(code). macOS может повторять запуск.", "The service exited with code \(code). macOS may retry."))
    }
    return Reading(.wait,L("Запускается", "Starting"),L("Ожидается запуск службы и интерфейса utun50.", "Waiting for the service and utun50 to start."))
}
let zapLists = ["list-general","list-general-user","list-google","list-exclude","list-exclude-user","ipset-all","ipset-exclude","ipset-exclude-user"]
func withAvailability(_ service:Service, _ reading:Reading, installed: @autoclosure () -> Bool) -> Reading {
    guard reading.state != .up, reading.state != .paused, !installed() else { return reading }
    var missing = Reading(.down,L("Не найдено", "Not found"),L("Flow не нашёл \(service.rawValue) на этом Mac.", "Flow couldn’t locate \(service.rawValue) on this Mac."))
    missing.observation = .notInstalled
    return missing
}
func readings(_ selected:[Service] = Service.allCases) -> [Service:Reading] {
    var results = [Service:Reading]()
    func record(_ service:Service, _ reading:Reading) {
        results[service] = withAvailability(service,reading,installed:service.url != nil)
    }
    if selected.contains(.vpn) { record(.vpn,vpnReading()) }
    if selected.contains(.tg) { record(.tg,proxyStatus()) }
    if selected.contains(.zap) {
        let queried = command("/bin/launchctl",["print",job])
        if queried.0 == -1 { record(.zap,Reading(.unknown,L("Нет данных","Unavailable"),L("Проверка службы не завершилась.","Service check did not finish."))); return results }
        let zap = queried.1
        let active = results[.vpn]?.state == .up || vpnRoute(command("/sbin/route",["-n","get","default"]).1)
        let reading = zapReading(zap,command("/sbin/ifconfig",["utun50"]).0 == 0,vpnActive:active)
        record(.zap,zapStatusWithContext(reading))
    }
    return results
}
private func proxyStatus() -> Reading {
    var tg = tgReading()
    if tg.state == .wait || tg.state == .down {
        let portString = command("/usr/bin/plutil",["-extract","port","raw","-o","-",tgPrefs.path]).1
        if let port = Int(portString.trimmingCharacters(in:.whitespacesAndNewlines)), (1...65535).contains(port) {
            let listeners = command("/usr/sbin/lsof",["-nP","-iTCP:\(port)","-sTCP:LISTEN","-Fc"]).1
            if listeners.split(separator:"\n").contains(where: { $0.hasPrefix("c") && $0 != "cTgWsProxy" }) {
                tg.observation = .portTaken(port)
            }
        } else { tg.observation = .configMissing }
    }
    return tg
}
private func zapStatusWithContext(_ reading:Reading) -> Reading {
    var zapStatus = reading
    if reading.state == .down && !fm.fileExists(atPath:"/Library/LaunchDaemons/io.github.flowseal.zapretmac.plist") {
        zapStatus.observation = .missingService
    } else if reading.state == .error {

        if let missing = zapLists.first(where: { !fm.fileExists(atPath:zapPrefs.appendingPathComponent("lists/\($0).txt").path) }) {
            zapStatus.observation = .missingList(missing+".txt")
        } else if command("/sbin/route",["-n","get","default"]).0 != 0 && command("/usr/sbin/scutil",["--nwi"]).1.contains("No network information") {
            zapStatus.observation = .noRoute
        }
    }
    return zapStatus
}
func readLineAt(_ url: URL) -> String {
    (try? String(contentsOf:url,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)) ?? ""
}
var strategies:[[String]] { parseStrategies(readLineAt(zapRoot.appendingPathComponent("strategies.tsv"))) }
func parseStrategies(_ text:String) -> [[String]] {
    var seen = Set<String>()
    return text.components(separatedBy:"\n").compactMap { line -> [String]? in
        let fields = line.components(separatedBy:"\t")
        return fields.count == 2 && fields[0].range(of:"^general(-[a-z0-9]+)*$",options:.regularExpression) != nil && seen.insert(fields[0]).inserted ? fields : nil
    }
}
struct ZapSettings: Equatable {
    var strategy = readLineAt(zapPrefs.appendingPathComponent("selected-strategy"))
    var mode = readLineAt(zapPrefs.appendingPathComponent("ipset-mode"))
    func save(directory: URL = zapPrefs,available:[[String]] = strategies) throws {
        guard available.contains(where:{$0[0] == strategy}), ["any","loaded","none"].contains(mode) else { throw Failure(L("Проверь выбор стратегии и IPSet.", "Check the strategy and IPSet mode.")) }
        let one = directory.appendingPathComponent("selected-strategy"), two = directory.appendingPathComponent("ipset-mode")
        let previous = try Data(contentsOf:one)
        try Data((strategy+"\n").utf8).write(to:one,options:.atomic)
        do { try Data((mode+"\n").utf8).write(to:two,options:.atomic) }
        catch { try previous.write(to:one,options:.atomic); throw error }
    }
}
func zapTestRunning() -> Bool { fm.fileExists(atPath:zapPrefs.appendingPathComponent("strategy-test-progress").path) }
enum ZapAction: String { case restart, stop }
func zapAction(_ action: ZapAction) -> Bool {
    guard !zapTestRunning() else { return false }
    let script = zapRoot.appendingPathComponent(action.rawValue+".sh")
    for file in [zapRoot,script] {
        guard let attr = try? fm.attributesOfItem(atPath:file.path), (attr[.ownerAccountID] as? NSNumber)?.intValue == 0,
              let perms = attr[.posixPermissions] as? NSNumber, perms.intValue & 0o022 == 0,
              attr[.type] as? FileAttributeType == (file == zapRoot ? .typeDirectory : .typeRegular) else { return false }
    }
    let source = "do shell script \"/bin/sh '/Library/Application Support/ZapretMac/\(action.rawValue).sh'\" with administrator privileges"
    return command("/usr/bin/osascript",["-e",source],timeout:180).0 == 0
}
