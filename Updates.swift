import SwiftUI
private typealias UpdateState<Value> = SwiftUI.State<Value>

struct VersionReport {
    let path:URL?
    let current:String?
    let release:Release
    var available:Bool { current.map { Release.newer(release.version,than:$0) } ?? true }
    func flowUpdate(running:String) -> Release? {
        guard path == Product.flow.installed, Release.newer(release.version,than:running) else { return nil }
        return release
    }
    var summary:String {
        let version = release.version + (release.preview ? " β" : "")
        if path == nil { return L("Доступна \(version)", "Available \(version)") }
        guard let current else { return L("Версия неизвестна · доступна \(version)", "Unknown version · available \(version)") }
        if available { return "\(current) → \(version)" }
        return current + L(" · актуально"," · up to date")
    }
}

private enum RelaunchOutcome {
    case opened(NSRunningApplication)
    case rejected
    case indeterminate
}
@MainActor private func relaunch(_ destination:URL,ticket:UpdateHealthTicket) async -> RelaunchOutcome {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    config.arguments = ticket.arguments
    return await withCheckedContinuation { continuation in
        var resolved = false
        func finish(_ value:RelaunchOutcome) {
            guard !resolved else { return }
            resolved = true
            continuation.resume(returning:value)
        }
        NSWorkspace.shared.openApplication(at:destination,configuration:config) { app,error in
            DispatchQueue.main.async {
                if let app, error == nil { finish(.opened(app)) }
                else if app == nil, error != nil { finish(.rejected) }
                else { finish(.indeterminate) }
            }
        }
        // A missing LaunchServices callback does not prove launch failure.
        // Preserve both bundles instead of performing an unsafe rollback.
        DispatchQueue.main.asyncAfter(deadline:.now()+20) { finish(.indeterminate) }
    }
}
@MainActor private func isReplacement(_ app:NSRunningApplication,_ change:Placement) -> Bool {
    app.processIdentifier != getpid() && app.bundleIdentifier == Product.flow.identifier &&
        app.bundleURL?.resolvingSymlinksInPath().path == change.destination.resolvingSymlinksInPath().path
}
@MainActor private func startupHealthy(_ app:NSRunningApplication,_ change:Placement,_ ticket:UpdateHealthTicket) async -> Bool {
    guard isReplacement(app,change) else { return false }
    let deadline = ProcessInfo.processInfo.systemUptime + 15
    while ProcessInfo.processInfo.systemUptime < deadline {
        guard !app.isTerminated, change.installedUnchanged, !Task.isCancelled else { return false }
        if ticket.matches(pid:app.processIdentifier) {
            // Acknowledgement is sent after successful UI initialization; let
            // the process survive one further main-loop interval before cleanup.
            try? await Task.sleep(nanoseconds:1_000_000_000)
            return !app.isTerminated && change.installedUnchanged && !Task.isCancelled &&
                ticket.matches(pid:app.processIdentifier)
        }
        try? await Task.sleep(nanoseconds:150_000_000)
    }
    return false
}
@MainActor private func stopFailedLaunch(_ app:NSRunningApplication,_ change:Placement) async -> Bool {
    guard isReplacement(app,change), change.installedUnchanged else { return false }
    if app.isTerminated { return true }
    guard app.terminate() else { return false }
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while ProcessInfo.processInfo.systemUptime < deadline && !app.isTerminated {
        try? await Task.sleep(nanoseconds:150_000_000)
    }
    return app.isTerminated
}
@MainActor private func noOtherFlowRuns() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier:Product.flow.identifier)
        .contains(where:{ $0.processIdentifier != getpid() && !$0.isTerminated })
}

extension Model {
    var flowUpdate:Release? {
        versions[.flow]?.flowUpdate(running:Preferences.version)
    }

    // Background requests never block the manual check or an installation.
    @MainActor func scheduleFlowPoll(after delay:TimeInterval = 3600) {
        flowTimer?.invalidate()
        let poll:@MainActor @Sendable () -> Void = { [weak self] in self?.pollFlow() }
        flowTimer = Timer.scheduledTimer(withTimeInterval:delay,repeats:false) { _ in
            Task { @MainActor in poll() }
        }
        flowTimer?.tolerance = 30
    }

    @MainActor func pollFlow() {
        guard flowPoll == nil, !checkingVersions.contains(.flow) else { return }
        guard !busy else { scheduleFlowPoll(after:60); return }
        flowPoll = Task(priority:.utility) {
            defer { if !Task.isCancelled { flowPoll = nil } }
            do {
                let release = try await Release.latest(.flow)
                guard !Task.isCancelled else { return }
                scheduleFlowPoll()
                versions[.flow] = VersionReport(path:Product.flow.installed,current:Preferences.version,release:release)
                versionErrors[.flow] = nil
            } catch {
                // Keep the last verified version when offline. Manual checks still surface errors.
                if !Task.isCancelled { scheduleFlowPoll(after:600) }
            }
        }
    }

    @MainActor func checkVersions() {
        guard !busy, checkingVersions.isEmpty else { return }
        flowTimer?.invalidate()
        flowPoll?.cancel()
        flowPoll = nil
        for product in Product.allCases {
            checkingVersions.insert(product)
            versionErrors[product] = nil
            if product != .flow { versions[product] = nil }
            let path = product.installed
            Task {
                defer { checkingVersions.remove(product) }
                do {
                    let current = await Task.detached(priority:.utility) { path.flatMap(product.version) }.value
                    let release = try await Release.latest(product)
                    guard product.installed == path else { return }
                    if product == .flow { scheduleFlowPoll() }
                    versions[product] = VersionReport(path:path,current:current,release:release)
                } catch {
                    if product == .flow { scheduleFlowPoll(after:600) }
                    versionErrors[product] = error.localizedDescription
                }
            }
        }
    }

    @MainActor func install(_ product:Product, source:HappSource? = nil) {
        guard !busy, !editing, testing.isEmpty, checkingVersions.isEmpty else { return }
        if product == .happ {
            guard let source else { return }
            if hidden.contains(Service.vpn.id) { include(.vpn,true) }
            if !NSWorkspace.shared.open(source.url) { note = L("Не удалось открыть страницу Happ.", "Couldn’t open the Happ page.") }
            return
        }
        let existing = product.installed
        if !product.minimumOK { note = L("ZapretMac требует macOS 14 или новее.", "ZapretMac requires macOS 14 or later."); return }
        if product != .flow && !NSRunningApplication.runningApplications(withBundleIdentifier:product.identifier).isEmpty {
            note = L("Сначала выйди из \(product.name) через его меню, затем повтори установку.", "Quit \(product.name) from its menu first, then retry.")
            return
        }
        let expected = versions[product]
        if existing != nil && (expected?.path != existing || expected?.available != true) {
            note = L("Сначала проверь версии ещё раз.", "Check for updates again first.")
            return
        }
        guard let operation = beginOperation() else { return }
        installing = product
        Task {
            defer { endOperation(operation); installing = nil }
            do {
                let release:Release
                if let found = expected { release = found.release } else { release = try await Release.latest(product) }
                let bytes = try await ReleaseHTTP.read(release.url,limit:release.size)
                let folder = home.appendingPathComponent("Applications")
                let change = try await Task.detached(priority:.utility) {
                    try Placement.prepare(product,release,bytes:bytes,existing:existing,folder:folder)
                }.value
                guard existing == product.installed,
                      product == .flow || NSRunningApplication.runningApplications(withBundleIdentifier:product.identifier).isEmpty else {
                    change.discardPrepared()
                    throw Failure(L("Приложение переместили или запустили. Обнови список.", "The app moved or started. Refresh versions."))
                }
                do { try change.exchange() }
                catch { change.discardPrepared(); throw error }
                if product == .flow {
                    let ticket = UpdateHealthTicket(directory:change.directory.resolvingSymlinksInPath(),
                                                    nonce:UUID(),version:release.version)
                    let uncertain = Failure(L("Не удалось подтвердить запуск обновления. Прежняя копия сохранена в резервной папке. Не заменяй её, пока Flow запущен.","Could not confirm the updated app started. The previous copy is preserved in the backup folder. Do not replace it while Flow is running.")+" "+change.directory.path)
                    let outcome = await relaunch(change.destination,ticket:ticket)
                    switch outcome {
                    case .opened(let app):
                        if await startupHealthy(app,change,ticket) {
                            ticket.removeAcknowledgement(pid:app.processIdentifier)
                            guard change.installedUnchanged else { throw uncertain }
                            change.finish()
                            updateMayTerminate = true
                            NSApp.terminate(nil)
                            return
                        }
                        // Never stop a pre-existing instance or roll back files
                        // under a process whose identity/termination is unknown.
                        guard await stopFailedLaunch(app,change), noOtherFlowRuns(), change.installedUnchanged else { throw uncertain }
                        ticket.removeAcknowledgement(pid:app.processIdentifier)
                    case .rejected:
                        guard noOtherFlowRuns(), change.installedUnchanged else { throw uncertain }
                    case .indeterminate: throw uncertain
                    }
                    try change.rollback()
                    change.discardPrepared()
                    throw Failure(L("Запуск обновления не подтверждён. Прежняя версия восстановлена.","The updated app did not confirm startup. The previous version has been restored."))
                }
                change.finish()
                if product == .proxy, let hash = Product.proxyHash(change.destination) {
                    UserDefaults.standard.set(["sha256":hash,"version":release.version],forKey:"proxyBuild")
                }
                if let service = product.service {
                    setApplication(service,url:change.destination)
                    if hidden.contains(service.id) { include(service,true) }
                }
                versions[product] = VersionReport(path:change.destination,current:release.version,release:release)
                versionErrors[product] = nil
                note = product == .proxy
                    ? L("TG WS Proxy добавлен. Открой его один раз и подтверди подключение в Telegram.", "TG WS Proxy added. Open it once and confirm the connection in Telegram.")
                    : L("ZapretMac добавлен. При первом запуске установи службу из меню ZapretMac.", "ZapretMac added. Install its service from the ZapretMac menu on first launch.")
            } catch {
                note = product.name+" · "+error.localizedDescription
                versionErrors[product] = error.localizedDescription
            }
        }
    }
}

struct InstallButton:View {
    @ObservedObject var model:Model
    let product:Product
    var update = false
    var compact = false
    @UpdateState private var confirm = false
    @UpdateState private var showSources = false
    var title:String {
        if model.installing == product { return L("Загрузка…","Loading…") }
        if update { return model.versions[product]?.current == nil ? L("Заменить","Replace") : L("Обновить","Update") }
        return L("Установить","Install")
    }
    var body:some View {
        Button {
            if product == .happ && !update { showSources = true }
            else if product == .happ { model.install(.happ,source:.appStore) }
            else if !product.minimumOK { model.install(product) }
            else { confirm = true }
        } label:{
            HStack(spacing:5) {
                if model.installing == product { ProgressView().controlSize(.mini) }
                else if !compact { Image(systemName:"arrow.down.circle.fill") }
                Text(title).lineLimit(1)
            }.font(.system(size:12,weight:.semibold)).padding(.horizontal,10).frame(height:26)
                .foregroundStyle(Color.blue).background(Color.blue.opacity(0.15),in:Capsule())
                .contentShape(Capsule())
        }.buttonStyle(PressStyle()).disabled(model.busy || !model.testing.isEmpty || !model.checkingVersions.isEmpty || model.editing)
        .help(product == .happ ? (update ? "Mac App Store" : L("Выбрать источник Happ","Choose a source for Happ")) : product.homepage.absoluteString)
        .alert(L("Откуда скачать Happ?", "Where do you want to get Happ?"),isPresented:$showSources) {
            Button(HappSource.appStore.title) { model.install(.happ,source:.appStore) }
            Button(HappSource.github.title) { model.install(.happ,source:.github) }
            Button(L("Отмена","Cancel"),role:.cancel) {}
        } message: {
            Text(L("В App Store нажми «Загрузить». На GitHub выбери Happ.macOS.universal.dmg в разделе Assets.", "In the App Store, click Get. On GitHub, choose Happ.macOS.universal.dmg under Assets."))
        }
        .alert(product.name+" · "+(model.versions[product]?.release.version ?? L("последняя версия","latest release")),isPresented:$confirm) {
            Button(L("Отмена","Cancel"),role:.cancel) {}
            Button(title) { model.install(product) }
        } message: {
            let source = "GitHub · "+product.repository+"\n"
            if product == .flow { Text(source+L("Flow заменит текущую копию и перезапустится. Канал включает предварительные версии.", "Flow will replace this copy and restart. This channel includes prereleases.")) }
            else if update { Text(source+L("Заменить текущую копию? Сначала выйди из приложения. Настройки сохранятся.", "Replace the current copy? Quit the app first. Settings are preserved.")) }
            else { Text(source+L("Скачать в «Программы» твоего пользователя и добавить в Flow? Первый запуск вручную.", "Download to your user Applications folder and add to Flow? Open it manually the first time.")) }
        }
    }
}

struct UpdatesPane:View {
    @ObservedObject var model:Model
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Card {
                ForEach(Product.allCases,id:\.self) { product in
                    if product != .flow { Divider().padding(.leading,50) }
                    row(product)
                }
            }
            HStack {
                Button(model.checkingVersions.isEmpty ? L("Проверить обновления","Check for updates"):L("Проверяю…","Checking…")) {
                    model.checkVersions()
                }.buttonStyle(.borderedProminent).disabled(!model.checkingVersions.isEmpty || model.busy)
                Spacer()
                Text(L("Flow · включая бета-версии","Flow · includes prereleases")).foregroundStyle(.secondary).font(.caption)
            }
            Text(L("Flow проверяет свои обновления на GitHub при запуске и раз в час. Остальные приложения проверяются вручную.", "Flow checks GitHub at launch and hourly for its own updates. Other apps are checked manually.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
    func row(_ p:Product) -> some View {
        let path = p.installed
        let report = model.versions[p].flatMap { $0.path == path ? $0 : nil }
        let error = model.versionErrors[p]
        let checking = model.checkingVersions.contains(p)
        let status = checking ? L("Проверяю…","Checking…") : error != nil ? L("Ошибка · подробнее","Error · details") :
            report?.summary ?? (path == nil ? L("Не установлено","Not installed") : p == .flow ? Preferences.version : L("Установлено","Installed"))
        return HStack(spacing:9) {
            if let service = p.service { ServiceIcon(service:service).frame(width:28,height:28) }
            else { Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:28,height:28) }
            VStack(alignment:.leading,spacing:2) {
                Button { NSWorkspace.shared.open(p.homepage) } label:{
                    HStack(spacing:4) { Text(p.name).font(.system(size:13,weight:.semibold)); Image(systemName:"arrow.up.right").font(.caption2).foregroundStyle(.secondary) }
                }.buttonStyle(PressStyle())
                if let error {
                    Button(status) { model.note = error }.buttonStyle(PressStyle()).font(.caption).foregroundStyle(.orange)
                } else { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85) }
            }
            Spacer(minLength:0)
            if checking { ProgressView().controlSize(.small) }
            else if path == nil || report?.available == true { InstallButton(model:model,product:p,update:path != nil,compact:true) }
            else if report != nil { Image(systemName:"checkmark.circle.fill").foregroundStyle(.green) }
        }.frame(height:46).padding(.horizontal,12)
    }
}
