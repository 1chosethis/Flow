import SwiftUI
import AppKit
import Darwin

private typealias LocalState<T> = SwiftUI.State<T>
private func clean(_ s:String) -> String { s.trimmingCharacters(in:.whitespacesAndNewlines) }
private func validIP(_ s:String) -> Bool {
    var v4 = in_addr(), v6 = in6_addr()
    return s.withCString { inet_pton(AF_INET,$0,&v4) == 1 || inet_pton(AF_INET6,$0,&v6) == 1 }
}
private func keyOK(_ s:String) -> Bool { s.range(of:"^[0-9a-fA-F]{32}$",options:.regularExpression) != nil }

struct ProxyDraft: Equatable {
    var host = "", port = "", replacement = "", dc = "", domains = "", workers = ""
    var cf = false, custom = false, worker = false, h2 = false, noTLS = false
    var verbose = false, updates = true
    var buffer = "", pool = "", maxLog = "", language = "en", theme = "auto"
    static func load(_ data:Data) throws -> ProxyDraft {
        guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let ip = obj["host"] as? String, let port = obj["port"] as? Int,
              let list = obj["dc_ip"] as? [String] else { throw Failure(L("Проверь настройки в TG WS Proxy.", "Check your settings in TG WS Proxy.")) }
        var d = ProxyDraft()
        d.host = ip; d.port = String(port); d.dc = list.joined(separator:"\n")
        d.domains = (obj["cfproxy_user_domain"] as? [String] ?? []).joined(separator:", ")
        d.workers = (obj["cfproxy_worker_domain"] as? [String] ?? []).joined(separator:", ")
        d.cf = obj["cfproxy"] as? Bool ?? true
        d.custom = obj["cfproxy_user_domain_enabled"] as? Bool ?? false
        d.worker = obj["cfproxy_worker_enabled"] as? Bool ?? false
        d.h2 = obj["h2"] as? Bool ?? true
        d.noTLS = obj["no_secure"] as? Bool ?? false
        d.verbose = obj["verbose"] as? Bool ?? false
        d.updates = obj["check_updates"] as? Bool ?? true
        d.buffer = String(obj["buf_kb"] as? Int ?? 256)
        d.pool = String(obj["pool_size"] as? Int ?? 4)
        d.maxLog = String(obj["log_max_mb"] as? Int ?? 5)
        d.language = obj["language"] as? String ?? "en"
        d.theme = obj["appearance"] as? String ?? "auto"
        return d
    }
    func encode(_ data:Data,previous:ProxyDraft) throws -> Data {
        guard try Self.load(data) == previous, var obj = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw Failure(L("Конфигурация изменилась. Открой настройки заново.", "The configuration has changed. Reopen settings."))
        }
        guard validIP(clean(host)),let p = Int(port), (1...65535).contains(p) else { throw Failure(L("Проверь IP-адрес и порт от 1 до 65535.", "Enter a valid IP address and a port from 1 to 65535.")) }
        guard let buf = Int(buffer), buf > 0, let count = Int(pool), count >= 0, let limit = Int(maxLog), limit > 0 else { throw Failure(L("Проверь числовые поля. Для отключения пула укажи 0.", "Check the numbers. A pool size of 0 disables the pool.")) }
        let lines = dc.components(separatedBy:.newlines).map(clean).filter{!$0.isEmpty}
        for line in lines {
            let pair = line.split(separator:":",maxSplits:1)
            guard pair.count == 2, let id = Int(pair[0]),id > 0,validIP(String(pair[1])) else { throw Failure(L("Укажи для каждого датацентра номер и IP через двоеточие.", "Separate each data center number and IP address with a colon.")) }
        }
        func domainList(_ text:String) throws -> [String] {
            let items = text.components(separatedBy:CharacterSet(charactersIn:",\n")).map(clean).filter{!$0.isEmpty}
            for item in items where item.contains("://") || item.contains("/") || item.contains(" ") {
                throw Failure(L("Укажи домены через запятую без протокола и пути.", "Enter comma-separated domains without a protocol or path."))
            }
            return items
        }
        if !replacement.isEmpty {
            guard keyOK(replacement) else { throw Failure(L("Для нового ключа нужны 32 шестнадцатеричных символа.", "The new key must contain 32 hexadecimal characters.")) }
            obj["secret"] = replacement
        }
        obj["host"] = clean(host); obj["port"] = p; obj["dc_ip"] = lines
        obj["cfproxy"] = cf; obj["cfproxy_user_domain_enabled"] = custom
        obj["cfproxy_user_domain"] = try domainList(domains)
        obj["cfproxy_worker_enabled"] = worker; obj["cfproxy_worker_domain"] = try domainList(workers)
        obj["h2"] = h2; obj["no_secure"] = noTLS; obj["verbose"] = verbose; obj["check_updates"] = updates
        obj["buf_kb"] = buf; obj["log_max_mb"] = limit; obj["pool_size"] = count
        obj["language"] = language; obj["appearance"] = theme
        return try JSONSerialization.data(withJSONObject:obj,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
    }
    func save(previous:ProxyDraft,at url:URL = tgPrefs) throws {
        let data = try Data(contentsOf:url)
        let changed = try encode(data,previous:previous)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".flow-\(UUID().uuidString)")
        let fd = Darwin.open(tmp.path,O_CREAT | O_EXCL | O_WRONLY,0o600)
        guard fd >= 0 else { throw Failure(L("Не удалось подготовить настройки.", "Couldn’t prepare settings.")) }
        defer { try? fm.removeItem(at:tmp) }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try handle.write(contentsOf:changed)
        try handle.close()
        guard try Data(contentsOf:url) == data, rename(tmp.path,url.path) == 0 else { throw Failure(L("Не удалось сохранить файл. Проверь изменения в TG WS Proxy.", "Couldn’t save the file. Check for changes in TG WS Proxy.")) }
    }
    static func link(_ data:Data) throws -> URL {
        let d = try load(data)
        guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let key = obj["secret"] as? String, keyOK(key), validIP(d.host) else { throw Failure(L("Проверь адрес и ключ в настройках TG WS Proxy.", "Check the address and key in TG WS Proxy settings.")) }
        var parts = URLComponents()
        parts.scheme = "tg"; parts.host = "proxy"
        let host = ["0.0.0.0","::"].contains(d.host) ? "127.0.0.1" : d.host
        parts.queryItems = [.init(name:"server",value:host),.init(name:"port",value:d.port),.init(name:"secret",value:"dd"+key)]
        guard let url = parts.url else { throw Failure(L("Не удалось создать ссылку.", "Couldn’t create the link.")) }
        return url
    }
}

extension Model {
    func proxyLink(copy:Bool) {
        do {
            let url = try ProxyDraft.link(Data(contentsOf:tgPrefs))
            if copy {
                let board = NSPasteboard.general
                board.prepareForNewContents(with:.currentHostOnly)
                let item = NSPasteboardItem()
                item.setString(url.absoluteString,forType:.string)
                item.setString("",forType:NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                note = board.writeObjects([item]) ? L("Ссылка скопирована. Она содержит ключ прокси. Не публикуй её.", "Link copied. It contains the proxy key. Keep it private.") : L("Не удалось скопировать ссылку.", "Couldn’t copy the link.")
            } else {
                let ids = ["ru.keepcoder.Telegram","org.telegram.desktop","org.telegram.Telegram"]
                guard let app = ids.compactMap({NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0)}).first else { throw Failure(L("Telegram на этом Mac не найден.", "Telegram wasn’t found on this Mac.")) }
                NSWorkspace.shared.open([url],withApplicationAt:app,configuration:.init()) { _,error in
                    if error != nil { DispatchQueue.main.async { self.note = L("Telegram не открыл ссылку.", "Telegram didn’t open the link.") } }
                }
            }
        } catch { note = L("Проверь, что Telegram установлен, а TG WS Proxy уже настроен.", "Make sure Telegram is installed and TG WS Proxy is configured.") }
    }
    func restartProxy(beforeStart:(() throws -> Void)? = nil) {
        guard let operation = beginOperation() else { return }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:tgID)
        guard apps.count <= 1 else { endOperation(operation); note = L("Закрой лишнюю копию TG WS Proxy.", "Close the extra copy of TG WS Proxy."); return }
        let app = apps.first
        if let app, !app.terminate() {
            endOperation(operation)
            note = L("TG WS Proxy не завершился. Выбери «Выход» в его меню.", "TG WS Proxy didn’t quit. Choose Quit in its menu.")
            return
        }
        clearChecks()
        func waitForExit(_ tries:Int) {
            guard ownsOperation(operation) else { return }
            if app?.isTerminated == false {
                if tries == 0 { endOperation(operation); note = L("TG WS Proxy не завершился. Закрой его через меню и повтори.", "TG WS Proxy didn’t quit. Close it from its menu and retry."); return }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { waitForExit(tries-1) }
                return
            }
            do { try beforeStart?() } catch { note = error.localizedDescription }
            // Keep the lease (and prevent Cmd-Q) until the restart has actually
            // been handed back by LaunchServices or the wait is bounded.
            open(.tg) {
                self.endOperation(operation)
                DispatchQueue.main.asyncAfter(deadline:.now()+2) { self.refresh() }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+18) {
                guard self.ownsOperation(operation) else { return }
                self.endOperation(operation)
                self.note = L("Запуск TG WS Proxy пока не подтверждён. Проверь приложение.","TG WS Proxy launch is not confirmed. Check the original app.")
                self.refresh()
            }
        }
        waitForExit(40)
    }
}

struct TGPane:View {
    @ObservedObject var model:Model
    let r:Reading
    @Environment(\.accessibilityReduceMotion) var reduce
    @LocalState private var editor = false
    @LocalState private var askCopy = false
    var body:some View {
        Group {
        if editor {
            ProxyEditor(model:model) { editor = false }.transition(.offset(x:32).combined(with:.opacity))
        } else {
            VStack(alignment:.leading,spacing:14) {
                Card {
                    ActionRow("paperplane",L("Открыть в Telegram", "Open in Telegram"),r.identifier) { model.proxyLink(copy:false) }
                    ActionRow("link",L("Скопировать ссылку", "Copy link")) { askCopy = true }
                }
                Card {
                    ActionRow("arrow.clockwise",L("Перезапустить прокси", "Restart proxy")) { model.restartProxy() }
                    ActionRow("slider.horizontal.3",L("Настройки", "Settings")) { editor = true }
                    ActionRow("doc.text",L("Открыть логи", "Open logs")) { model.showFile(support.appendingPathComponent("TgWsProxy/proxy.log")) }
                }
                Card {
                    if r.state == .down {
                        ActionRow("play",L("Запустить прокси", "Start proxy")) { model.open(.tg) }
                    } else {
                        ActionRow("power",L("Выйти из TG WS Proxy", "Quit TG WS Proxy"),danger:true) { model.exitTray(.tg) }
                    }
                }
                Text(L("Ссылка содержит ключ MTProto. Используй её только на своих устройствах.", "The link contains your MTProto key. Use it only on your own devices.")).font(.caption).foregroundStyle(.secondary).padding(.horizontal,4)
            }.alert(L("Скопировать ссылку с ключом?", "Copy link with private key?"),isPresented:$askCopy) {
                Button(L("Скопировать", "Copy")) { model.proxyLink(copy:true) }
                Button(L("Отмена", "Cancel"),role:.cancel) {}
            } message: { Text(L("Ссылка попадёт в буфер обмена этого Mac.", "This will put the link on this Mac’s clipboard.")) }
        }
        }.animation(reduce ? nil:.smooth(duration:0.22),value:editor)
    }
}

struct ProxyEditor: View {
    @ObservedObject var model:Model
    let done:()->Void
    @LocalState private var draft = ProxyDraft()
    @LocalState private var saved:ProxyDraft?
    @Environment(\.accessibilityReduceMotion) var reduce
    @LocalState private var tab = 0
    @LocalState private var confirm = false
    func field(_ title:String,_ value:Binding<String>,_ size:CGFloat = 110) -> some View {
        HStack { Text(title); Spacer(); TextField(title,text:value).labelsHidden().frame(width:size) }
    }
    func option(_ name:String,_ flag:Binding<Bool>) -> some View {
        Toggle(isOn:flag) { Text(name).frame(maxWidth:.infinity,alignment:.leading) }.toggleStyle(FlowSwitch())
    }
    var running:Bool { !NSRunningApplication.runningApplications(withBundleIdentifier:tgID).isEmpty || model.values[.tg]?.state == .up }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Picker(L("Настройки", "Settings"),selection:$tab) {
                Text("MTProto").tag(0)
                Text("Cloudflare").tag(1)
                Text(L("Ресурсы", "Resources")).tag(2)
                Text(L("Приложение", "Application")).tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            Card {
                VStack(alignment:.leading,spacing:9) {
                    switch tab {
                    case 0:
                        field(L("IP-адрес", "IP address"),$draft.host,190)
                        field(L("Порт", "Port"),$draft.port)
                        SecureField(L("Новый ключ · оставь пустым, чтобы сохранить старый", "New key · leave blank to keep the current key"),text:$draft.replacement)
                        Text(L("Датацентры Telegram", "Telegram data centers")).font(.headline)
                        TextEditor(text:$draft.dc).font(.system(.body,design:.monospaced)).frame(height:52)
                            .scrollContentBackground(.hidden).padding(5).background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:8))
                        Text(L("Одна строка на датацентр, например 4:149.154.167.220", "One per line, e.g. 4:149.154.167.220")).font(.caption).foregroundStyle(.secondary)
                    case 1:
                        option(L("Прокси Cloudflare", "Cloudflare proxy"),$draft.cf)
                        option(L("Собственные домены", "Custom domains"),$draft.custom)
                        TextField(L("Домены через запятую", "Comma-separated domains"),text:$draft.domains).disabled(!draft.custom)
                        option("Cloudflare Worker",$draft.worker)
                        TextField(L("Домены Worker через запятую", "Comma-separated Worker domains"),text:$draft.workers).disabled(!draft.worker)
                        option(L("Загрузка медиа по HTTP/2", "Download media over HTTP/2"),$draft.h2).disabled(draft.noTLS || !draft.cf)
                        option(L("Отключить TLS для Cloudflare", "Disable TLS for Cloudflare"),$draft.noTLS)
                    case 2:
                        field(L("Буфер, КБ", "Buffer, KB"),$draft.buffer)
                        field(L("Пул WebSocket-сессий", "WebSocket session pool"),$draft.pool)
                        field(L("Максимальный размер лога, МБ", "Maximum log size, MB"),$draft.maxLog)
                        option(L("Подробное логирование", "Verbose logging"),$draft.verbose)
                        Text(L("При размере пула 0 прямой маршрут WebSocket через датацентры отключён.", "A pool size of 0 disables the direct WebSocket route via data centers.")).font(.caption).foregroundStyle(.secondary)
                    default:
                        Picker(L("Язык TG WS Proxy", "TG WS Proxy language"),selection:$draft.language) { Text(L("Русский", "Russian")).tag("ru"); Text("English").tag("en") }
                        Picker(L("Тема TG WS Proxy", "TG WS Proxy appearance"),selection:$draft.theme) { Text(L("Системная", "System")).tag("auto"); Text(L("Светлая", "Light")).tag("light"); Text(L("Тёмная", "Dark")).tag("dark") }
                        option(L("Проверять обновления при запуске", "Check for updates on launch"),$draft.updates)
                        Text(L("Тема Flow всегда совпадает с темой macOS.", "Flow always follows the macOS appearance.")).font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(12).id(tab).transition(.opacity.combined(with:.offset(y:6)))
            }.animation(reduce ? nil:.smooth(duration:0.19),value:tab).disabled(saved == nil)
            HStack {
                Button(L("Назад", "Back"),action:done)
                Button(L("Оригинальные настройки…", "Original settings…")) { model.menuCommand(.settings) }.help(L("Тесты соединений и обновления в TG WS Proxy. Для вызова меню нужен универсальный доступ.", "Connection tests and updates in TG WS Proxy. Menu commands require Accessibility access."))
                Spacer()
                Button(L("Сохранить…", "Save…")) {
                    guard let saved else { return }
                    do { _ = try draft.encode(Data(contentsOf:tgPrefs),previous:saved); confirm = true }
                    catch { model.note = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(saved == nil || draft == saved)
            }
        }.onAppear {
            model.editing = true
            do { draft = try ProxyDraft.load(Data(contentsOf:tgPrefs)); saved = draft }
            catch { model.note = L("Не удалось загрузить настройки. Открой оригинальные настройки TG WS Proxy.", "Couldn’t load settings. Open the original TG WS Proxy settings.") }
        }.onDisappear { model.editing = false }.alert(L("Применить к TG WS Proxy?", "Apply to TG WS Proxy?"),isPresented:$confirm) {
            Button(running ? L("Сохранить и перезапустить", "Save and restart") : L("Сохранить", "Save")) {
                guard let saved else { return }
                let edit = draft
                if running { model.restartProxy { try edit.save(previous:saved); model.clearChecks(); done() } }
                else {
                    do { try edit.save(previous:saved); model.clearChecks(); done() } catch { model.note = error.localizedDescription }
                }
            }
            Button(L("Отмена", "Cancel"),role:.cancel) {}
        } message: {
            Text((running ? L("Прокси ненадолго отключится. ", "The proxy will disconnect briefly. ") : "") + (draft.noTLS ? L("TLS для Cloudflare будет отключён. ", "TLS for Cloudflare will be disabled. ") : "") + (!["127.0.0.1","::1"].contains(clean(draft.host)) ? L("Адрес может разрешить подключения с других устройств. ", "This address may allow other devices to connect. ") : "") + L("При изменении адреса, порта или ключа обнови подключение в Telegram.", "If you change the address, port or key, update the connection in Telegram."))
        }
    }
}
