import AppKit
import CryptoKit
import CoreServices
import Darwin

enum HappSource:CaseIterable {
    case appStore, github
    var title:String { self == .appStore ? "Mac App Store" : "GitHub" }
    var url:URL {
        self == .appStore ? Product.happ.homepage : URL(string:"https://github.com/Happ-proxy/happ-desktop/releases/latest")!
    }
}
enum Product:String,CaseIterable {
    case flow, happ, proxy, zapret
    init(_ s:Service) { switch s { case .tg:self = .proxy; case .vpn:self = .happ; case .zap:self = .zapret } }
    var service:Service? { switch self { case .flow:return nil; case .happ:return .vpn; case .proxy:return .tg; case .zapret:return .zap } }
    var name:String { service?.rawValue ?? "Flow" }
    var identifier:String { service?.id ?? "local.flow.networkpanel" }
    var installed:URL? { self == .flow ? Bundle.main.bundleURL : service?.url }
    var repository:String {
        switch self {
        case .flow:return "1chosethis/Flow"
        case .proxy:return "Flowseal/tg-ws-proxy"
        case .zapret:return "Flowseal/zapret-mac-discord-youtube"
        case .happ:return ""
        }
    }
    var homepage:URL {
        URL(string:self == .happ ? "https://apps.apple.com/app/id6504287215?platform=mac" : "https://github.com/\(repository)/releases")!
    }
    var endpoint:URL {
        if self == .happ { return URL(string:"https://itunes.apple.com/lookup?bundleId=su.ffg.happ&entity=macSoftware")! }
        let page = self == .flow ? "?per_page=50" : "/latest"
        return URL(string:"https://api.github.com/repos/\(repository)/releases\(page)")!
    }
    func filename(_ version:String) -> String {
        switch self {
        case .flow:return "Flow-\(version)-macOS-universal.zip"
        case .proxy:return "TgWsProxy_macos_universal.dmg"
        case .zapret:return "ZapretMac-macOS-universal.zip"
        case .happ:return ""
        }
    }
    var minimumOK:Bool {
        if self == .zapret { return ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion:14,minorVersion:0,patchVersion:0)) }
        return true
    }
    static func metadata(_ app:URL) -> [String:Any]? {
        guard let data = try? Data(contentsOf:app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any]
    }
    static func proxyHash(_ app:URL) -> String? {
        guard let data = try? Data(contentsOf:app.appendingPathComponent("Contents/MacOS/TgWsProxy"),options:.mappedIfSafe) else { return nil }
        return checksum(data)
    }
    // The PyInstaller bundle reports 1.0.0 even for v1.12.0. Match the actual binary.
    func version(at app:URL) -> String? {
        guard let info = Self.metadata(app),info["CFBundleIdentifier"] as? String == identifier,
              let raw = info["CFBundleShortVersionString"] as? String else { return nil }
        if self == .proxy && raw == "1.0.0" {
            guard let hash = Self.proxyHash(app) else { return nil }
            if hash == "4d743945b88f14a224f67ff21b42ea900d7620f45949ae53679d38c4e8ccd7ad" { return "1.12.0" }
            if let saved = UserDefaults.standard.dictionary(forKey:"proxyBuild") as? [String:String], saved["sha256"] == hash { return saved["version"] }
            return nil
        }
        return raw
    }
}

func checksum(_ bytes:Data) -> String {
    SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
}

struct Release {
    let version:String
    let url:URL
    let digest:String
    let size:Int
    var preview = false
    static func normalized(_ tag:String) -> String? {
        guard tag.range(of:#"^v?[0-9]{1,6}(\.[0-9]{1,6}){1,3}$"#,options:.regularExpression) != nil else { return nil }
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }
    static func newer(_ a:String,than b:String) -> Bool {
        func parts(_ value:String) -> [Int] { value.split(separator:".").compactMap{Int($0)} + [0,0,0] }
        guard let a = normalized(a), let b = normalized(b) else { return false }
        return parts(b).prefix(4).lexicographicallyPrecedes(parts(a).prefix(4))
    }
    struct GitHub:Decodable {
        let tag_name:String, draft:Bool, prerelease:Bool, assets:[Asset]
        struct Asset:Decodable { let name:String, browser_download_url:String, digest:String?, size:Int }
    }
    struct Store:Decodable {
        let results:[Item]
        struct Item:Decodable { let trackId:Int, bundleId:String, version:String }
    }
    static func parse(_ data:Data,for product:Product) throws -> Release {
        let decoder = JSONDecoder()
        let invalid = Failure(L("Подходящей сборки для Mac пока нет. Открой страницу выпусков.", "No compatible Mac build found. See the releases page."))
        if product == .happ {
            guard let item = try decoder.decode(Store.self,from:data).results.first(where:{$0.trackId == 6504287215 && $0.bundleId == product.identifier}),
                  let version = normalized(item.version) else { throw invalid }
            return Release(version:version,url:product.homepage,digest:"",size:0)
        }
        let releases = try product == .flow ? decoder.decode([GitHub].self,from:data) : [decoder.decode(GitHub.self,from:data)]
        let candidates = releases.filter { !$0.draft && (!$0.prerelease || product == .flow) && normalized($0.tag_name) != nil }
        // A newer release without a compatible asset must not hide a known
        // compatible older release (for example during a staged publication).
        for entry in candidates.sorted(by:{ newer($0.tag_name,than:$1.tag_name) }) {
            guard let version = normalized(entry.tag_name) else { continue }
            let filename = product.filename(version)
            let expected = "https://github.com/\(product.repository)/releases/download/\(entry.tag_name)/\(filename)"
            guard let asset = entry.assets.first(where:{
                $0.name == filename && $0.browser_download_url == expected &&
                (1...200_000_000).contains($0.size) &&
                $0.digest?.range(of:"^sha256:[0-9a-f]{64}$",options:.regularExpression) != nil
            }), let url = URL(string:expected), let hash = asset.digest else { continue }
            return Release(version:version,url:url,digest:String(hash.dropFirst(7)),size:asset.size,preview:entry.prerelease)
        }
        throw invalid
    }
    static func latest(_ product:Product) async throws -> Release {
        try parse(try await ReleaseHTTP.read(product.endpoint,limit:5_000_000),for:product)
    }
    func validate(_ data:Data) throws {
        guard data.count == size, checksum(data) == digest else {
            throw Failure(L("Размер или SHA-256 не совпал с GitHub. Установка отменена.", "Size or SHA-256 differs from GitHub. Installation canceled."))
        }
    }
}

final class ReleaseHTTP:NSObject,URLSessionTaskDelegate {
    static func permits(_ url:URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
        ["api.github.com","github.com","release-assets.githubusercontent.com","objects.githubusercontent.com","itunes.apple.com"].contains(url.host ?? "")
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {
        completionHandler(request.url.map(Self.permits) == true ? request : nil)
    }
    static func read(_ url:URL,limit:Int) async throws -> Data {
        guard permits(url) else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 180
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration:config,delegate:ReleaseHTTP(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url)
        request.setValue("Flow-macOS/\(Preferences.version)",forHTTPHeaderField:"User-Agent")
        let (file,response) = try await session.download(for:request)
        defer { try? fm.removeItem(at:file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw Failure(L("Сервер ответил HTTP \(status). Повтори позже или открой источник.", "Server returned HTTP \(status). Retry later or open the source."))
        }
        guard let bytes = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, bytes <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        return try Data(contentsOf:file,options:.mappedIfSafe)
    }
}

// Store filesystem identities, not a path-only check. A concurrent replacement
// or a stale transaction must never cause us to swap or remove an unrelated app.
struct DirectoryIdentity:Equatable {
    let device:dev_t
    let inode:ino_t
    static func of(_ url:URL) -> Self? {
        var info = stat()
        guard lstat(url.path,&info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
        return Self(device:info.st_dev,inode:info.st_ino)
    }
}
struct Placement {
    let destination:URL
    let candidate:URL
    let replaced:Bool
    let original:DirectoryIdentity?
    let prepared:DirectoryIdentity
    let staging:DirectoryIdentity
    var directory:URL { candidate.deletingLastPathComponent() }
    var stagingUnchanged:Bool { DirectoryIdentity.of(directory) == staging }
    var readyToExchange:Bool {
        stagingUnchanged && DirectoryIdentity.of(candidate) == prepared && DirectoryIdentity.of(destination) == original
    }
    var installedUnchanged:Bool {
        stagingUnchanged && DirectoryIdentity.of(destination) == prepared &&
        (!replaced || DirectoryIdentity.of(candidate) == original)
    }
    func exchange() throws {
        guard readyToExchange else { throw Failure(L("Файлы обновления или приложения изменились. Обновление отменено.","The staged or installed app changed. Update canceled.")) }
        let flag = replaced ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(candidate.path,destination.path,UInt32(flag)) == 0 else {
            throw Failure(L("macOS не разрешила запись. Проверь права на папку или установи вручную со страницы выпусков.", "macOS denied the write. Check folder permissions or install from Releases."))
        }
        guard installedUnchanged else { throw Failure(L("Файлы изменились во время замены. Резервная папка сохранена.","Files changed during replacement. The backup folder has been preserved.")+" "+directory.path) }
    }
    func rollback() throws {
        guard replaced, original != nil, installedUnchanged,
              renamex_np(candidate.path,destination.path,UInt32(RENAME_SWAP)) == 0,
              readyToExchange else {
            throw Failure(L("Не удалось безопасно восстановить прежнюю копию. Резервная папка сохранена.","Could not safely restore the previous copy. The backup folder has been preserved.")+" "+directory.path)
        }
    }
    func removeEmptyStaging() {
        guard stagingUnchanged, (try? fm.contentsOfDirectory(atPath:directory.path).isEmpty) == true else { return }
        try? fm.removeItem(at:directory)
    }
    func discardPrepared() {
        // Never remove an old application left after an exchange, or a directory
        // that no longer has its original identity.
        guard stagingUnchanged, DirectoryIdentity.of(candidate) == prepared else { return }
        try? fm.removeItem(at:candidate)
        removeEmptyStaging()
    }
    func finish() {
        guard installedUnchanged else { return }
        if replaced { try? fm.trashItem(at:candidate,resultingItemURL:nil) }
        removeEmptyStaging()
    }
    static func prepare(_ p:Product,_ release:Release,bytes:Data,existing:URL?,folder:URL) throws -> Self {
        guard p != .happ, p.minimumOK, p != .flow || existing != nil else { throw Failure(L("Установка недоступна для этой системы.", "Installation isn’t available on this system.")) }
        try release.validate(bytes)
        let name = p.name+".app"
        let destination = existing ?? folder.appendingPathComponent(name)
        let original = existing.flatMap(DirectoryIdentity.of)
        if let existing {
            guard original != nil else { throw Failure(L("Проверь путь к приложению.","Check the application path.")) }
            guard existing.pathExtension == "app", Product.metadata(existing)?["CFBundleIdentifier"] as? String == p.identifier,
                  try existing.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure(L("Проверь путь к приложению.", "Check the application path.")) }
            if let current = p.version(at:existing), !Release.newer(release.version,than:current) {
                throw Failure(L("Уже установлена эта или более новая версия.", "This version or a newer one is installed."))
            }
        }
        let parent = destination.deletingLastPathComponent()
        if existing == nil { try fm.createDirectory(at:parent,withIntermediateDirectories:true) }
        let staging = parent.appendingPathComponent(".flow-update-"+UUID().uuidString)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let candidate = staging.appendingPathComponent(name)
        var prepared = false
        defer { if !prepared { try? fm.removeItem(at:staging) } }
        let archive = staging.appendingPathComponent(p.filename(release.version))
        try bytes.write(to:archive,options:.atomic)
        let invalid = Failure(L("Сборка не прошла проверку. Установленное приложение сохранено.", "Build verification failed. The installed app is unchanged."))
        let tmp = fm.temporaryDirectory.appendingPathComponent("flow-mount-"+UUID().uuidString)
        if p == .proxy {
            try fm.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            guard command("/usr/bin/hdiutil",["attach","-readonly","-nobrowse","-noautoopen","-mountpoint",tmp.path,archive.path],timeout:90).0 == 0 else {
                _ = rmdir(tmp.path)
                throw Failure(L("Не удалось открыть образ TG WS Proxy.", "Could not mount the TG WS Proxy disk image."))
            }
            defer {
                if command("/usr/bin/hdiutil",["detach",tmp.path],timeout:45).0 == 0 { _ = rmdir(tmp.path) }
            }
            try fm.copyItem(at:tmp.appendingPathComponent(name),to:candidate)
        } else {
            let listing = command("/usr/bin/unzip",["-Z1",archive.path],timeout:30,outputLimit:16_000_000)
            guard listing.0 == 0, listing.1.split(separator:"\n").allSatisfy({ $0.hasPrefix(name+"/") && !$0.split(separator:"/").contains("..") }),
                  command("/usr/bin/ditto",["-x","-k",archive.path,staging.path],timeout:120).0 == 0 else { throw invalid }
        }
        try fm.removeItem(at:archive)
        let executable = candidate.appendingPathComponent("Contents/MacOS/"+(p == .proxy ? "TgWsProxy":p.name))
        guard candidate.resolvingSymlinksInPath().path == staging.resolvingSymlinksInPath().appendingPathComponent(name).path,
              executable.resolvingSymlinksInPath().path.hasPrefix(candidate.resolvingSymlinksInPath().path+"/"),
              let info = Product.metadata(candidate),info["CFBundleIdentifier"] as? String == p.identifier,
              info["CFBundleExecutable"] as? String == executable.lastPathComponent, fm.isExecutableFile(atPath:executable.path),
              let version = info["CFBundleShortVersionString"] as? String, version == release.version || (p == .proxy && version == "1.0.0"),
              command("/usr/bin/codesign",["--verify","--strict",candidate.path],timeout:60).0 == 0 else { throw invalid }
        if let min = info["LSMinimumSystemVersion"] as? String {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            if Release.newer(min,than:"\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") {
                throw Failure(L("Нужна macOS \(min) или новее.", "Requires macOS \(min) or newer."))
            }
        }
        let quarantine:[String:Any] = [kLSQuarantineTypeKey as String:kLSQuarantineTypeWebDownload,
            kLSQuarantineOriginURLKey as String:p.homepage, kLSQuarantineDataURLKey as String:release.url]
        try (candidate as NSURL).setResourceValue(quarantine,forKey:.quarantinePropertiesKey)
        guard let preparedID = DirectoryIdentity.of(candidate), let stagingID = DirectoryIdentity.of(staging),
              DirectoryIdentity.of(destination) == original else { throw invalid }
        prepared = true
        return Self(destination:destination,candidate:candidate,replaced:existing != nil,
                    original:original,prepared:preparedID,staging:stagingID)
    }
}

// Private per-transaction acknowledgement. Only a launched Flow in the same
// parent directory can acknowledge the exact random ticket, its PID and version.
// No paths supplied on the command line are used outside this validated sibling.
struct UpdateHealthTicket {
    static let option = "--flow-update-health"
    let directory:URL
    let nonce:UUID
    let version:String
    var marker:URL { directory.appendingPathComponent("health-"+nonce.uuidString) }
    var arguments:[String] { [Self.option,directory.lastPathComponent,nonce.uuidString,version] }
    static func privateDirectory(_ url:URL) -> Bool {
        var info = stat()
        return lstat(url.path,&info) == 0 && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) &&
            info.st_uid == getuid() && info.st_mode & 0o077 == 0 &&
            url.standardizedFileURL.path == url.resolvingSymlinksInPath().path
    }
    static func fromLaunch(_ args:[String], bundle:URL, version:String) -> Self? {
        guard let i = args.firstIndex(of:option), i+3 < args.count, args[i+3] == version,
              args[i+1].hasPrefix(".flow-update-"),
              UUID(uuidString:String(args[i+1].dropFirst(".flow-update-".count))) != nil,
              let nonce = UUID(uuidString:args[i+2]) else { return nil }
        let parent = bundle.deletingLastPathComponent().resolvingSymlinksInPath()
        let directory = parent.appendingPathComponent(args[i+1],isDirectory:true)
        guard privateDirectory(directory) else { return nil }
        return Self(directory:directory,nonce:nonce,version:version)
    }
    private func payload(_ pid:pid_t) -> Data {
        Data(("FLOW-HEALTH-1\n"+nonce.uuidString+"\n"+String(pid)+"\n"+version+"\n").utf8)
    }
    func acknowledge(pid:pid_t) -> Bool {
        guard Self.privateDirectory(directory) else { return false }
        let fd = Darwin.open(marker.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        do { try handle.write(contentsOf:payload(pid)); try handle.close(); return true }
        catch { try? handle.close(); return false }
    }
    func matches(pid:pid_t) -> Bool {
        guard Self.privateDirectory(directory) else { return false }
        var info = stat()
        guard lstat(marker.path,&info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size <= 256 else { return false }
        return (try? Data(contentsOf:marker)) == payload(pid)
    }
    func removeAcknowledgement(pid:pid_t) {
        if matches(pid:pid) { try? fm.removeItem(at:marker) }
    }
}

func testDistribution() throws {
    precondition(Release.newer("v1.10.0",than:"1.9.9"))
    precondition(!Release.newer("1.2",than:"1.2.0"))
    precondition(!Release.newer("0.6.1",than:"0.7.0"))
    precondition(Release.normalized("v1.0.0/other") == nil)
    precondition(!ReleaseHTTP.permits(URL(string:"https://github.com.example.com/asset")!))
    let fixture = Data("test".utf8)
    func entry(_ tag:String,preview:Bool = false,draft:Bool = false) -> [String:Any] {
        let filename = Product.flow.filename(tag)
        let asset:[String:Any] = ["name":filename,"browser_download_url":"https://github.com/1chosethis/Flow/releases/download/v\(tag)/\(filename)","size":fixture.count,"digest":"sha256:"+checksum(fixture)]
        return ["tag_name":"v"+tag,"prerelease":preview,"draft":draft,"assets":[asset]]
    }
    let data = try JSONSerialization.data(withJSONObject:[entry("1.0.0"),entry("1.2.0",preview:true),entry("1.3.0",draft:true)])
    let chosen = try Release.parse(data,for:.flow)
    precondition(chosen.preview && chosen.version == "1.2.0")
    var missing = entry("1.4.0")
    missing["assets"] = [[String:Any]]()
    let compatible = try JSONSerialization.data(withJSONObject:[entry("1.0.0"),entry("1.2.0"),missing])
    let fallbackRelease = try Release.parse(compatible,for:.flow)
    precondition(fallbackRelease.version == "1.2.0")
    let report = VersionReport(path:Product.flow.installed,current:"1.0.0",release:chosen)
    precondition(report.flowUpdate(running:"1.1.9")?.version == "1.2.0")
    for current in ["1.2.0","1.2","1.10.0","—"] {
        precondition(report.flowUpdate(running:current) == nil)
    }
    precondition(VersionReport(path:nil,current:nil,release:chosen).flowUpdate(running:"1.0.0") == nil)
    try chosen.validate(fixture)
    precondition((try? chosen.validate(Data("fake".utf8))) == nil)
    let other = String(decoding:data,as:UTF8.self).replacingOccurrences(of:"1chosethis",with:"someone")
    precondition((try? Release.parse(Data(other.utf8),for:.flow)) == nil)
    let store = Data(#"{"results":[{"trackId":6504287215,"bundleId":"su.ffg.happ","version":"6.6.0"}]}"#.utf8)
    precondition(HappSource.allCases.map { $0.url.host } == ["apps.apple.com","github.com"])
    precondition(HappSource.github.url.path == "/Happ-proxy/happ-desktop/releases/latest")
    let app = try Release.parse(store,for:.happ)
    precondition(app.version == "6.6.0" && app.url == Product.happ.homepage)
}
