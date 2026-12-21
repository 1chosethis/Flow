import SwiftUI
private typealias ShieldState<Value> = SwiftUI.State<Value>

private struct ShieldMark:View {
    var body:some View {
        Image(systemName:"shield.lefthalf.filled")
            .font(.system(size:18,weight:.semibold)).foregroundStyle(.white)
            .frame(width:33,height:33)
            .background(LinearGradient(colors:[.mint,Color(red:0.02,green:0.48,blue:0.52)],startPoint:.topLeading,endPoint:.bottomTrailing),
                        in:RoundedRectangle(cornerRadius:10,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.white.opacity(0.2),lineWidth:0.7))
            .accessibilityHidden(true)
    }
}

struct ShieldRow:View {
    @ObservedObject var shield:FlowShield
    let open:()->Void
    @ShieldState private var hover = false
    var badge:Reading {
        if shield.checking { return Reading(.wait,L("Проверяю…","Checking…"),"") }
        if shield.verifying { return Reading(.wait,L("Жду ответ…","Verifying…"),"") }
        if !shield.pending.isEmpty { return Reading(.error,L("Нет ответа","No response"),"") }
        if !shield.restored.isEmpty { return Reading(.up,L("Есть доступ","Reachable"),"") }
        if shield.online == false { return Reading(.error,L("Нет сети","Offline"),"") }
        switch shield.relay {
        case .permission,.starting,.bypassed,.outage:
            if let badge = shield.relay.badge { return badge }
        default:break
        }
        if let result = shield.result {
            return result.finding == .passed ? Reading(.up,L("Тест пройден","Tests passed"),"") :
                Reading(.error,L("Есть сбой","Check failed"),"")
        }
        if let badge = shield.relay.badge { return badge }
        return Reading(.unknown,L("Проверить","Check"),"")
    }
    var body:some View {
        Button(action:open) {
            HStack(spacing:0) {
                ShieldMark().padding(.trailing,10)
                VStack(alignment:.leading,spacing:2) {
                    Text("Flow Shield").font(.system(size:14,weight:.semibold))
                    Text(L("DNS и маршруты","DNS and routes")).font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer()
                Badge(value:badge)
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary).frame(width:29)
            }.padding(.leading,13).frame(height:50).contentShape(Rectangle())
                .background(hover ? accent.opacity(0.06) : .clear)
        }.buttonStyle(PressStyle()).onHover { hover = $0 }

    }
}

struct ShieldPane:View {
    @ObservedObject var model:Model
    @ObservedObject var shield:FlowShield
    @ShieldState private var plan:DNSPlan?
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:9) {
                Button { model.showingShield = false } label:{
                    Image(systemName:"chevron.left").font(.headline).frame(width:22,height:32).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).accessibilityLabel(L("Назад","Back"))
                ShieldMark()
                Text("Flow Shield").font(.system(size:18,weight:.bold))
                Spacer()
                if shield.checking { ProgressView().controlSize(.small) }
                if shield.section != 2 {
                Button(shield.checking ? L("Проверяю…","Checking…") : shield.result == nil ? L("Проверить","Check") : L("Повторить","Retry")) {
                    shield.section = 0
                    shield.test()
                }.buttonStyle(.borderedProminent).disabled(shield.checking || model.busy)
                }
            }.frame(height:36)
            FlowTabs(labels:[L("Сеть","Network"),L("Защита DNS","DNS protection"),L("Свой сайт","Test a site")],selection:$shield.section)
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if shield.section == 2 { SiteCheckPane(shield:shield) }
                    else if shield.section == 1 { protection } else { diagnostics }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(1)
            }.flowScroll().id(shield.section).transition(.opacity)
        }
        .animation(reduce ? nil:.smooth(duration:0.2),value:shield.section)
        .animation(reduce ? nil:.smooth(duration:0.2),value:shield.checking)
        .onAppear { shield.refreshRelay() }
        .onReceive(Timer.publish(every:5,on:.main,in:.common).autoconnect()) { _ in
            if shield.relay.requested && NSApp.isActive { shield.refreshRelay() }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in shield.refreshRelay() }
        .onChange(of:shield.checking) { checking in if !checking { shield.refreshRelay() } }
        .alert(item:$plan) { choice in
            let detail = L("macOS попросит подтвердить неподписанный профиль Flow DNS. Он заменит прежний профиль Flow, если он есть. Запросы имён будут получать указанные сервисы.",
                           "macOS will ask you to approve an unsigned Flow DNS profile. It replaces any previous Flow profile. The listed providers will receive DNS queries.")
            let followUp = choice.retry.isEmpty ? "" : L("\n\nFlow повторит проверку проблемных сайтов до четырёх раз.","\n\nFlow will recheck the affected sites up to four times.")
            return Alert(title:Text(L("Включить DNS через HTTPS?","Enable DNS over HTTPS?")),
                         message:Text(choice.summary+"\n\n"+detail+followUp),
                         primaryButton:.default(Text(L("Открыть профиль","Open profile"))) { openProfile(choice) },
                         secondaryButton:.cancel(Text(L("Отмена","Cancel"))))
        }
    }
    func hint(_ text:String) -> some View {
        Text(text).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,4)
    }
    var network:String {
        switch shield.online {
        case true: return L("Сеть подключена","Network connected")
        case false: return L("Нет подключения","No network connection")
        default: return L("Состояние сети неизвестно","Network status unknown")
        }
    }
    @ViewBuilder var diagnostics:some View {
        if let badge = shield.relay.badge {
            Button { shield.section = 1 } label:{
                HStack {
                    Text(L("Автозащита DNS","Automatic DNS protection")).font(.callout)
                    Spacer()
                    Badge(value:badge)
                    Image(systemName:"chevron.right").foregroundStyle(.secondary)
                }.padding(.horizontal,5).contentShape(Rectangle())
            }.buttonStyle(PressStyle())
        }
        if shield.verifying || !shield.pending.isEmpty || !shield.restored.isEmpty {
            verification
        } else if shield.result == nil {
        HStack {
            Circle().fill(shield.online == nil ? Color.secondary : shield.online == true ? .green : .orange).frame(width:7,height:7)
            Text(network).font(.callout.weight(.medium))
            Spacer()
            if let drop = shield.lastDrop {
                Text(L("Обрыв ","Lost ")+drop.formatted(date:.omitted,time:.shortened)).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal,5)
        }
        if let result = shield.result {
            Card {
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(result.title).font(.headline)
                        Spacer()
                        Text(result.date,style:.time).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(shield.relay.requested && result.recovery != nil
                         ? L("Открой «Защита DNS» и проверь работу службы. Если запросы идут мимо Flow, проверь VPN и профиль DNS.","Check the service under DNS protection. If Flow is bypassed, review your VPN and DNS profile.")
                         : result.advice).font(.callout).fixedSize(horizontal:false,vertical:true)
                    if !shield.relay.requested, let solution = result.recovery {
                        HStack {
                            Button(L("Настроить автозащиту","Set up automatic DNS")) { shield.section = 1 }
                                .buttonStyle(.borderedProminent)
                            Button(L("Вместо неё — профиль","Use a profile instead")) { plan = solution }
                                .buttonStyle(.bordered)
                        }.controlSize(.small)
                    }
                }.padding(.horizontal,10).padding(.vertical,8).frame(maxWidth:.infinity,alignment:.leading)
            }
            Card {
                HStack {
                    Text(L("Сайт","Site"))
                    Spacer()
                    Text(L("Обычный","Normal")).frame(width:76)
                    Text("DoH").frame(width:68)
                    Text(L("Маршрут","Route")).frame(width:100,alignment:.trailing).padding(.trailing,15)
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,12).frame(height:23)
                ForEach(result.checks,id:\.target.label) { row in
                    Divider().padding(.horizontal,12)
                    Button { model.note = row.explanation } label:{
                        HStack {
                            Text(row.target.label).font(.callout.weight(.medium))
                            Spacer(minLength:0)
                            outcome(row.system,ok:row.normalOK).frame(width:76)
                            outcome(row.secure,ok:row.secureOK).frame(width:68)
                            Text(row.system.route.title).frame(width:100,alignment:.trailing)
                            Image(systemName:"chevron.right").foregroundStyle(.secondary).frame(width:7)
                        }.font(.caption).padding(.horizontal,12).frame(height:27).contentShape(Rectangle())
                    }.buttonStyle(PressStyle()).help(L("Подробности проверки","Test details"))
                }
            }
            let providers = Set(result.checks.map{$0.resolver.rawValue}).sorted().joined(separator:", ")
            hint(L("DoH · \(providers). Учёт трафика оператором неизвестен.",
                   "DoH · \(providers). Carrier billing is unknown."))
            if !shield.relay.requested && result.recovery == nil && result.checks.contains(where:{$0.resolver != shield.provider}) {
                hint(L("Использован резервный DNS. Перед установкой выбери его в «Защите DNS» и повтори тест.","A backup DNS was used. Select it under DNS protection and retry before installing."))
            }
        } else if !shield.verifying && shield.pending.isEmpty && shield.restored.isEmpty {
            Card {
                VStack(alignment:.leading,spacing:8) {
                    Label(L("Как проходит проверка","How the test works"),systemImage:"network").font(.headline)
                    Text(L("Flow откроет тестовые адреса Apple, YouTube, Discord и GitHub с текущим DNS и через \(shield.provider.rawValue) по HTTPS. Настройки Mac не изменятся.",
                           "Flow checks Apple, YouTube, Discord and GitHub with your current DNS and via \(shield.provider.rawValue) over HTTPS. Your Mac settings stay unchanged."))
                        .fixedSize(horizontal:false,vertical:true)
                    if shield.fallback { Text(L("При сбое возможен запрос к резервному DNS.","If needed, the test can query the backup DNS.")).font(.caption) }
                }.font(.callout).padding(13).frame(maxWidth:.infinity,alignment:.leading)
            }
            hint(L("Проверка покажет, куда macOS направляет запросы. Узнать причину блокировки или списание трафика у оператора по этим данным нельзя.",
                   "The test shows where macOS routes requests. It cannot determine the cause of a block or how your carrier counts data."))
        }
        if let result = shield.result, result.recovery == nil, result.finding != .passed, model.visibleServices.contains(.vpn),model.values[.vpn]?.state == .up {
            Button(L("Выбрать сервер в Happ","Choose server in Happ")) { model.open(.vpn) }.buttonStyle(PressStyle()).foregroundStyle(.blue).font(.caption)
        }
    }
    @ViewBuilder var verification:some View {
        if !shield.pending.isEmpty {
            let names = shield.pending.map{$0.label}.joined(separator:", ")
            Card {
                VStack(alignment:.leading,spacing:8) {
                    Text(names).font(.headline)
                    if shield.verifying {
                        Text(L("Подтверди профиль в Системных настройках → Основные → Управление устройством. Flow повторно проверит доступ через macOS.",
                               "Approve the profile in System Settings → General → Device Management. Flow will automatically recheck access using macOS."))
                        Button(L("Остановить проверку","Stop checking")) { shield.reset() }
                    } else {
                        Text(L("Доступ подтвердить не удалось. Проверь установку профиля, настройки DNS в VPN и браузере. Не игнорируй предупреждения о сертификатах.",
                               "Access is unconfirmed. Check profile installation and DNS settings in your VPN or browser. Do not bypass certificate warnings."))
                        Button(L("Проверить снова","Check again")) { shield.verifyAccess(shield.pending,delays:[0]) }
                    }
                }.font(.callout).fixedSize(horizontal:false,vertical:true).padding(12).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        if !shield.restored.isEmpty {
            Text(L("Сайт ответил через macOS","Reachable through macOS")).font(.headline)
            Card {
                ForEach(shield.restored,id:\.url) { site in
                    ActionRow("safari",site.label,L("Открыть в браузере","Open in browser")) {
                        if let url = site.homepage { NSWorkspace.shared.open(url) }
                    }
                }
            }
            hint(L("Проверка подтверждает доступ сейчас. Браузер или VPN может использовать другой DNS.",
                   "These sites responded now. Your browser or VPN may use different DNS settings."))
        }
    }
    func outcome(_ sample:ShieldProbe,ok:Bool) -> some View {
        let detail:String
        switch sample.code {
        case 6:detail = "DNS"
        case 28:detail = L("Тайм-аут","Timeout")
        case 35,51,60:detail = "TLS"
        case 52,56:detail = L("Обрыв","Reset")
        default:detail = sample.status > 0 ? "HTTP \(sample.status)" : L("Сбой","Failed")
        }
        return Text(ok ? "OK" : detail).foregroundStyle(ok ? Color.green : Color.orange).fontWeight(.medium)
    }
    @ViewBuilder var protection:some View {
        RelayCard(shield:shield)
        hint(L("Служба работает и после выхода из Flow. Приложения со своим DNS и VPN могут её обходить.","The service stays active after Flow quits. VPNs and apps with custom DNS may bypass it."))
        Text(L("Ручная проверка","Manual test")).font(.headline).padding(.horizontal,4)
        Card {
            HStack {
                Text(L("Сервис DNS","DNS provider"))
                Spacer()
                Picker("DNS",selection:$shield.provider) {
                    ForEach(SecureResolver.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width:148)
            }.padding(.horizontal,12).frame(height:34)
            Divider().padding(.horizontal,12)
            Toggle(L("Резервный DNS при проверке","Backup DNS during checks"),isOn:$shield.fallback)
                .toggleStyle(FlowSwitch()).padding(.horizontal,12).frame(height:34)
        }.disabled(shield.checking)
        if shield.fallback {
            let backup = shield.provider == .quad9 ? "Cloudflare" : "Quad9"
            hint(L("Если адрес не найден или истекло время ожидания, Flow повторит тест через \(backup).","On a lookup failure or timeout, Flow retries via \(backup)."))
        }
        if !shield.relay.requested {
            Text(L("Альтернатива · профиль macOS","Alternative · macOS profile")).font(.headline).padding(.horizontal,4)
            Card {
                HStack {
                    Text(L("Область защиты","Protection scope"))
                    Spacer()
                    Picker("DNS scope",selection:$shield.allDomains) {
                        Text(L("Только эти сайты","These sites only")).tag(false)
                        Text(L("Все сайты","All sites")).tag(true)
                    }.labelsHidden().frame(width:175)
                }.padding(.horizontal,12).frame(height:34)
            }
            hint(shield.allDomains
                 ? L("После установки профиля macOS будет запрашивать адреса всех сайтов по HTTPS.","Once installed, the profile uses DNS over HTTPS for all sites.")
                 : L("Профиль включит DNS через HTTPS для GitHub, YouTube, Discord и www.apple.com.",
                     "Enable encrypted DNS for GitHub, YouTube, Discord and www.apple.com."))
            Card {
                ActionRow("doc.badge.gearshape",L("Открыть профиль DNS","Open DNS profile"),shield.provider.rawValue) { plan = DNSPlan(provider:shield.provider,allDomains:shield.allDomains) }
            }
        }
        Card {
            ActionRow("gearshape",L("Управление профилями macOS","Manage macOS profiles")) {
                if !NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Profiles-Settings.extension")!) {
                    model.note = L("Найди «Профили» в поиске Системных настроек.","Search for Profiles in System Settings.")
                }
            }
        }
        if !shield.relay.requested { hint(L("Для отмены удали профиль Flow DNS. VPN или браузер могут использовать свой DNS.",
               "Remove Flow DNS to undo. VPNs or browsers may use their own DNS.")) }
    }
    private func openProfile(_ choice:DNSPlan) {
        guard !shield.relay.requested, !shield.changingRelay else { return }
        do {
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let file = folder.appendingPathComponent("Flow DNS.mobileconfig")
            try choice.profile().write(to:file,options:.atomic)
            guard NSWorkspace.shared.open(file) else { throw CocoaError(.fileReadUnknown) }
            shield.verifyAccess(choice.retry)
        } catch {
            model.note = L("macOS не смогла открыть профиль DNS. Настройки сети сохранены.","macOS could not open the DNS profile. Network settings are unchanged.")
        }
    }
}
