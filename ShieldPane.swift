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
        case .permission,.starting,.rechecking,.paused,.unconfirmed,.unremoved,.scopeMismatch,.bypassed,.outage:
            if let badge = shield.relay.badge { return badge }
        default:break
        }
        if let result = shield.result {
            return result.healthy ? Reading(.up,L("Тест пройден","Tests passed"),"") :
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
                    Text(shield.cadence > 0 ? shield.scheduleTitle : L("Сеть и защита DNS","Network and DNS")).font(.system(size:12)).foregroundStyle(.secondary)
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
                Button {
                    if shield.focusedSite != nil { shield.focusedSite = nil }
                    else if shield.section >= 4 { shield.leaveDetail() }
                    else { model.showingShield = false }
                } label:{
                    Image(systemName:"chevron.left").font(.headline).frame(width:22,height:32).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).accessibilityLabel(L("Назад","Back"))
                ShieldMark()
                Text(shield.focusedSite ?? (shield.section == 6 ? L("Прокси","Proxy") : shield.section == 5 ? L("Разбор сети","Network detail") : "Flow Shield")).font(.system(size:18,weight:.bold))
                Spacer()
                if shield.section == 0 && shield.focusedSite == nil {
                    Button { shield.auditTab = 0; shield.section = 5 } label:{
                        Image(systemName:"waveform.path.ecg").font(.system(size:15,weight:.medium))
                            .frame(width:28,height:28).background(Color.primary.opacity(0.07),in:Circle())
                    }.buttonStyle(PressStyle()).help(L("Сравнение, события и сводки","Comparison, history and status"))
                        .accessibilityLabel(L("Разбор сети","Network detail"))
                }
                if shield.section == 0 && shield.result != nil && shield.focusedSite == nil {
                    Button { shield.section = 4 } label:{
                        Image(systemName:shield.cadence == 0 ? "clock":"clock.badge.checkmark")
                            .font(.system(size:15,weight:.medium))
                            .foregroundStyle(shield.cadence == 0 ? Color.primary:Color.blue)
                            .frame(width:28,height:28).background(Color.primary.opacity(0.07),in:Circle())
                    }.buttonStyle(PressStyle()).help(L("Автопроверка","Schedule")+" · "+shield.scheduleTitle)
                        .accessibilityLabel(L("Автопроверка","Schedule"))
                }
                if shield.section == 3 {
                    if !model.visibleServices.isEmpty { CheckButton(model:model,service:nil) }
                } else if shield.section >= 4 {
                    Button(L("Готово","Done")) { shield.leaveDetail() }.buttonStyle(.borderedProminent)
                } else if shield.section != 2 {
                    if shield.checking {
                        ProgressView().controlSize(.small)
                        Button(L("Стоп","Stop")) { shield.stop() }.buttonStyle(.bordered)
                    } else {
                        Button(shield.result == nil ? L("Проверить","Check") : L("Повторить","Retry")) {
                            shield.section = 0
                            shield.test()
                        }.buttonStyle(.borderedProminent).disabled(model.busy || shield.changingRelay)
                    }
                }
            }.frame(height:36)
            if shield.section == 5 {
                FlowTabs(labels:[L("Сравнение","Compare"),L("События","Events"),L("Сводки","Status")],selection:$shield.auditTab)
            } else if shield.focusedSite == nil && shield.section < 4 {
                FlowTabs(labels:[L("Сеть","Network"),L("Защита","Protection"),L("Свой сайт","Test a site"),L("Сервисы","Services")],selection:$shield.section)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if let row = shield.result?.checks.first(where:{$0.target.label == shield.focusedSite}) {
                        Text(row.nextStep).font(.callout).fixedSize(horizontal:false,vertical:true)
                        if !row.certificateFailure, let host = row.target.homepage?.host {
                            RouteButton(shield:shield,host:host)
                        }
                        hint(row.addressNote)
                        ProbeDetails(primary:row.system,secure:row.secure,provider:row.resolver,ipv6:row.ipv6)
                        if let prior = row.primaryFailure {
                            hint(shield.provider.rawValue+" · "+prior.short+L(". Повтор через ",". Retried via ")+row.resolver.rawValue)
                        }
                        if row.canRecover || row.normalOK && !row.secureOK && !row.certificateFailure { Button(L("К защите DNS","DNS protection")) { shield.focusedSite = nil; shield.section = 1 } }
                    } else if shield.section == 6 {
                        if #available(macOS 14,*) { RoutePane(shield:shield) }
                    } else if shield.section == 5 { AuditPane(shield:shield) }
                    else if shield.section == 4 { ShieldSchedule(shield:shield) }
                    else if shield.section == 3 { ShieldServices(model:model) }
                    else if shield.section == 2 { SiteCheckPane(shield:shield) }
                    else if shield.section == 1 { protection } else { diagnostics }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(1)
            }.flowScroll().id(shield.focusedSite ?? (shield.section == 5 ? "audit"+String(shield.auditTab) : String(shield.section))).transition(.opacity)
        }
        .animation(reduce ? nil:.smooth(duration:0.2),value:shield.focusedSite)
        .animation(reduce ? nil:.smooth(duration:0.2),value:shield.section)
        .animation(reduce ? nil:.smooth(duration:0.18),value:shield.auditTab)
        .animation(reduce ? nil:.smooth(duration:0.2),value:shield.checking)
        .onAppear { shield.refreshRelay() }
        .onReceive(Timer.publish(every:5,on:.main,in:.common).autoconnect()) { _ in
            if shield.relay.requested && NSApp.isActive { shield.refreshRelay() }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in shield.refreshRelay() }
        .onChange(of:shield.checking) { checking in if !checking { shield.refreshRelay() } }
        .alert(item:$plan) { choice in
            let danger = choice.allDomains ? L("\n\nВНИМАНИЕ: профиль для всех имён может отправлять внутренние DNS-имена внешнему провайдеру и нарушать LAN/VPN. Для обычной защиты выбери ограниченный профиль.","\n\nWARNING: the all-domain profile may share internal DNS names with an external provider and interfere with LAN/VPN resolution. The scoped profile is safer.") : ""
            let detail = L("macOS попросит подтвердить неподписанный профиль Flow DNS. Он заменит прежний профиль Flow, если он есть. Запросы имён будут получать указанные сервисы.",
                           "macOS will ask you to approve an unsigned Flow DNS profile. It replaces any previous Flow profile. The listed providers will receive DNS queries.")
            let followUp = choice.retry.isEmpty ? "" : L("\n\nFlow повторит проверку проблемных сайтов до четырёх раз.","\n\nFlow will recheck the affected sites up to four times.")
            return Alert(title:Text(L("Включить DNS через HTTPS?","Enable DNS over HTTPS?")),
                         message:Text(choice.summary+"\n\n"+detail+danger+followUp),
                         primaryButton:.default(Text(L("Открыть профиль","Open profile"))) { openProfile(choice) },
                         secondaryButton:.cancel(Text(L("Отмена","Cancel"))))
        }
    }
    func hint(_ text:String) -> some View {
        Text(text).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,4)
    }
    @ViewBuilder var diagnostics:some View {
        if shield.result == nil { NetworkControls(shield:shield) }
        if shield.verifying || !shield.pending.isEmpty || !shield.restored.isEmpty {
            verification
        } else if shield.checking {
            Card {
                VStack(alignment:.leading,spacing:10) {
                    Text(shield.automaticRun ? L("Автопроверка","Scheduled check") : L("Проверяю соединение","Checking connectivity")).font(.headline)
                    ProgressView(value:Double(shield.finishedCount),total:Double(WebProbe.shieldTargets.count)).tint(.teal)
                    Text(L("Проверено сайтов · ","Sites checked · ")+"\(shield.finishedCount) / \(WebProbe.shieldTargets.count)").font(.caption)
                }.padding(14)
            }
        } else if let result = shield.result {
            NetworkReport(shield:shield,report:result) { plan = $0 }
        } else { NetworkIntro(shield:shield) }
    }
    @ViewBuilder var verification:some View {
        if !shield.pending.isEmpty {
            let names = shield.pending.map{$0.label}.joined(separator:", ")
            Card {
                VStack(alignment:.leading,spacing:8) {
                    Text(names).font(.headline)
                    if shield.verifying {
                        Text(shield.profileVerification ? L("Подтверди профиль в Системных настройках → Основные → Управление устройством. Flow повторно проверит доступ через macOS.",
                               "Approve the profile in System Settings → General → Device Management. Flow will automatically recheck access using macOS.") : L("Жду два успешных ответа подряд через macOS.","Waiting for two consecutive successful replies via macOS."))
                        Button(L("Остановить проверку","Stop checking")) { shield.reset() }
                    } else {
                        Text(shield.verificationWarning ?? L("Доступ подтвердить не удалось. Проверь подключение в Safari и настройки DNS в VPN. Не игнорируй предупреждения о сертификатах.",
                               "Access is unconfirmed. Check Safari and your VPN’s DNS settings. Do not bypass certificate warnings."))
                        if shield.verificationWarning == nil {
                            Button(L("Проверить снова","Check again")) { shield.verifyAccess(shield.pending) }
                        }
                    }
                }.font(.callout).fixedSize(horizontal:false,vertical:true).padding(12).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        if !shield.restored.isEmpty {
            Text(L("Два ответа подряд через macOS","Two replies in a row via macOS")).font(.headline)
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
    @ViewBuilder var protection:some View {
        RouteButton(shield:shield,host:"")
        RelayCard(shield:shield)
        hint(L("Служба работает и после выхода из Flow. Приложения со своим DNS и VPN могут её обходить.","The service stays active after Flow quits. VPNs and apps with custom DNS may bypass it."))
        Text(L("DNS для сравнения","Comparison DNS")).font(.headline).padding(.horizontal,4)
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
                 ? L("ВНИМАНИЕ: этот отдельный профиль действует на все имена и может передавать внутренние имена внешнему DNS, нарушить доступ к локальной сети/VPN. Выбирай только при осознанной необходимости; безопаснее ограниченный режим.","WARNING: this separate profile covers all names, may send private names to an external DNS provider and interfere with LAN/VPN lookup. Choose only deliberately; the scoped option is safer.")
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
            shield.verifyAccess(choice.retry,delays:[8,12,20,40],profile:true)
        } catch {
            model.note = L("macOS не смогла открыть профиль DNS. Настройки сети сохранены.","macOS could not open the DNS profile. Network settings are unchanged.")
        }
    }
}
