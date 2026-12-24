import SwiftUI
private typealias ShieldLocal<Value> = SwiftUI.State<Value>

struct ShieldSchedule:View {
    @ObservedObject var shield:FlowShield
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(L("Автопроверка","Scheduled checks")).font(.headline)
            Text(L("Flow проверит Apple, YouTube, Discord и GitHub. Сайты увидят твой IP. Свои ссылки ты проверяешь только вручную.","While Flow runs, it checks Apple, YouTube, Discord and GitHub via macOS and the selected DNS. Sites see your IP. Custom sites are never included."))
            Card {
                VStack(alignment:.leading,spacing:9) {
                    FlowTabs(labels:[L("Выкл.","Off"),L("5 мин","5 min"),L("15 мин","15 min"),L("30 мин","30 min")],
                             selection:Binding(get:{[0,5,15,30].firstIndex(of:shield.cadence) ?? 0},set:{shield.changeCadence([0,5,15,30][$0])}))
                    Label(shield.scheduleTitle,systemImage:shield.cadence == 0 ? "hand.tap":"clock.arrow.circlepath").fontWeight(.medium)
                }.padding(12)
            }
            Text(L("Повтор после смены сети и через 20 секунд при обрыве. Во сне и при экономии трафика — пауза.","Flow checks again after a network change. A connection failure triggers one retry after 20 seconds. Paused while asleep, in Low Data Mode or on metered paths."))
                .foregroundStyle(.secondary)
            Text(L("Ручная проверка","Manual checks")).font(.headline).padding(.top,3)
            Card {
                Toggle(L("Сравнить с активным Happ","Compare with active Happ"),isOn:$shield.compareTunnel)
                    .toggleStyle(FlowSwitch()).padding(12).disabled(shield.checking)
                Divider()
                Toggle(L("При сбое сравнивать с IPv6","Compare IPv6 on failure"),isOn:$shield.compareIPv6)
                    .toggleStyle(FlowSwitch()).padding(12).disabled(shield.checking)
            }
            Text(L("Если IPv4 недоступен, Flow попробует IPv6 для тех же четырёх сайтов. Маршрут IPv6 может идти вне VPN.","Only for the four preset sites. If IPv4 fails, Flow can try IPv6 over the macOS route, which may differ from your VPN route. App settings stay unchanged.")).foregroundStyle(.secondary)
            if !shield.supportsIPv6 { Text(L("В этой сети macOS не видит IPv6.","No IPv6 path reported by macOS.")).foregroundStyle(.secondary) }
        }.font(.callout).fixedSize(horizontal:false,vertical:true).padding(.horizontal,2)
    }
}

extension FlowShield {
    var scheduleTitle:String {
        if cadence == 0 { return L("Вручную","Manual") }
        if online == false { return L("Пауза · нет сети","Paused · offline") }
        if savingData { return L("Пауза · экономия трафика","Paused · saving data") }
        if let nextRun { return L("Следующая в ","Next at ")+nextRun.formatted(date:.omitted,time:.shortened) }
        return L("Раз в \(cadence) мин","Every \(cadence) min")
    }
}

struct NetworkControls:View {
    @ObservedObject var shield:FlowShield
    var body:some View {
        HStack(spacing:8) {
            Button { shield.section = 4 } label:{
                HStack(spacing:5) {
                    Image(systemName:shield.cadence > 0 ? "clock.badge.checkmark":"clock")
                    Text(shield.cadence == 0 ? L("Автопроверка","Schedule") : shield.scheduleTitle)
                    Image(systemName:"chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                }.padding(.horizontal,9).frame(height:26).background(Color.primary.opacity(0.07),in:Capsule())
            }.buttonStyle(PressStyle())
            Spacer(minLength:0)
            Button { shield.section = 1 } label:{
                HStack(spacing:5) {
                    Image(systemName:"shield.lefthalf.filled")
                    if let badge = shield.relay.badge {
                        Text(badge.label).foregroundStyle(Badge(value:badge).color)
                    } else { Text(L("Защита DNS","DNS protection")) }
                }.frame(height:26)
            }.buttonStyle(PressStyle())
        }.font(.system(size:12,weight:.medium)).lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal,3)
    }
}

struct NetworkIntro:View {
    @ObservedObject var shield:FlowShield
    var body:some View {
        let offline = shield.online == false
        Card {
            VStack(alignment:.leading,spacing:9) {
                HStack(spacing:9) {
                    Image(systemName:offline ? "wifi.slash":"network").font(.system(size:18,weight:.medium))
                        .foregroundStyle(offline ? Color.orange:.teal).frame(width:34,height:34)
                        .background((offline ? Color.orange:Color.teal).opacity(0.14),in:Circle())
                    VStack(alignment:.leading,spacing:2) {
                        Text(offline ? L("Нет подключения","No connection") : shield.online == true ? L("Сеть подключена","Network connected") : L("Проверка сети","Network check")).font(.headline)
                        Text(offline ? L("Проверь Wi-Fi или кабель","Check Wi-Fi or cable") : L("Поиск адреса, подключение, TLS и HTTP","DNS, connection, TLS and HTTP")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(L("Нажми «Проверить». Flow сравнит доступ к четырём сайтам через macOS и \(shield.provider.rawValue) по HTTPS. При активном Happ можно дополнительно проверить Apple и GitHub через VPN.","Click Check to compare four sites using macOS and \(shield.provider.rawValue) over HTTPS. An optional Happ check tests Apple and GitHub via VPN."))
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
                Divider()
                HStack(spacing:0) {
                    ForEach(WebProbe.shieldTargets,id:\.label) { site in
                        VStack(spacing:4) {
                            Image(systemName:site.glyph).font(.system(size:15,weight:.medium)).foregroundStyle(.secondary)
                            Text(site.label).font(.caption.weight(.medium))
                        }.frame(maxWidth:.infinity)
                    }
                }.padding(.vertical,2)
            }.padding(13)
        }
        if let drop = shield.lastDrop {
            Text(L("Последний обрыв · ","Last disconnect · ")+drop.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)
        }
        Text(L("Для одного адреса выбери «Свой сайт». Проверки VPN, Telegram и ZapretMac находятся в «Сервисах».","Use Test a site for a single domain. Open Services for VPN, Telegram and ZapretMac checks."))
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,5)
    }
}

extension WebProbe {
    var glyph:String {
        switch label {
        case "Apple":return "apple.logo"
        case "GitHub":return "chevron.left.forwardslash.chevron.right"
        case "YouTube":return "play.rectangle.fill"
        default:return "headphones"
        }
    }
}

struct NetworkReport:View {
    @ObservedObject var shield:FlowShield
    let report:ShieldResult
    let profile:(DNSPlan)->Void
    var body:some View {
        let ok = report.healthy
        let tint:Color = ok ? .green : report.finding == .certificate ? .red : .orange
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:6) {
                Image(systemName:ok ? "checkmark.circle.fill":"exclamationmark.triangle.fill").foregroundStyle(tint)
                Text(report.headline).font(.headline).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                Text(report.date,style:.time).monospacedDigit().font(.caption).foregroundStyle(.secondary)
            }
            Text(ok ? L("Все четыре сайта ответили через macOS и защищённый DNS.","All four sites responded via macOS and encrypted DNS.") : report.summary)
                .font(.callout).fixedSize(horizontal:false,vertical:true)
        }.padding(.horizontal,5)
        Card {
            HStack(spacing:0) {
                Text(report.automatic ? L("Автопроверка","Scheduled") : L("Сайт","Site"))
                Spacer()
                Text("macOS").frame(width:82)
                Text("DoH").frame(width:82)
                Text(L("Маршрут","Route")).frame(width:84,alignment:.trailing).padding(.trailing,16)
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal,11).frame(height:23)
            ForEach(report.checks.filter{!$0.passed} + report.checks.filter{$0.passed},id:\.target.label) { row in
                Divider().padding(.horizontal,11)
                Button { shield.focusedSite = row.target.label } label:{
                    HStack(spacing:0) {
                        Image(systemName:row.target.glyph).frame(width:18).padding(.trailing,4).foregroundStyle(.secondary)
                        Text(row.target.label).font(.callout.weight(.medium))
                        Spacer(minLength:0)
                        chip(row.system,row.normalOK)
                        chip(row.secure,row.secureOK)
                        Text(row.system.route == .network ? L("Сеть","Network") : row.system.route == .unknown ? "—" : row.system.route.title)
                            .font(.caption).foregroundStyle(.secondary).frame(width:84,alignment:.trailing)
                        Image(systemName:"chevron.right").foregroundStyle(.tertiary).font(.caption.bold()).frame(width:16)
                    }.lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,11).frame(height:29).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).help(L("Этапы и время ответа","Stages and timings"))
            }
        }
        let restored = report.checks.filter(\.confirmed).map{$0.target.label}.joined(separator:", ")
        if !restored.isEmpty {
            Label(L("Доступ подтверждён дважды · ","Two successful replies · ")+restored,systemImage:"checkmark.circle").font(.caption.weight(.medium)).foregroundStyle(.teal)
        }
        if let fix = report.recovery {
            HStack {
                Button(shield.relay.requested ? L("Проверить защиту","Review protection") : L("Настроить DNS","Set up DNS")) { shield.section = 1 }
                    .buttonStyle(.borderedProminent)
                if !shield.relay.requested {
                    Button(L("Открыть профиль","Open profile")) { profile(fix) }.buttonStyle(.bordered)
                }
            }.controlSize(.small)
        }
        HStack {
            Button { shield.auditTab = 0; shield.section = 5 } label:{
                Label(L("Разбор сети","Network detail"),systemImage:"waveform.path.ecg")
            }
            if !report.failures.isEmpty && report.finding != .certificate && !report.failures.contains(where:{$0.system.status == 429}) {
                Button(L("Проверить восстановление","Verify recovery")) {
                    shield.verifyAccess(report.failures.map(\.target))
                }
            }
        }.controlSize(.small)
        Text(L("Нажми на сайт для подробностей. Маршрут — оценка таблицы macOS после запроса; маршрут DNS не подтверждён.","Click a site for details. Route is estimated from macOS routing after the request; the DNS route is unverified."))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,4)
    }
    func chip(_ sample:ShieldProbe,_ ok:Bool) -> some View {
        Text(ok ? "OK" : sample.short).font(.system(size:11,weight:.semibold))
            .foregroundStyle(ok ? Color.green:Color.orange)
            .padding(.horizontal,7).frame(height:19)
            .background((ok ? Color.green:Color.orange).opacity(0.11),in:Capsule()).frame(width:82)
    }
}

struct ProbeDetails:View {
    let primary:ShieldProbe
    let secure:ShieldProbe
    let provider:SecureResolver
    var ipv6:ShieldProbe?
    var body:some View {
        Card {
            HStack(spacing:0) {
                Text(L("Этап","Stage")).foregroundStyle(.secondary)
                Spacer()
                Text("macOS").frame(width:86)
                Text(provider.rawValue).frame(width:86)
            }.font(.caption.bold()).padding(.horizontal,12).frame(height:26)
            ForEach(ProbeStage.steps,id:\.rawValue) { stage in
                Divider().padding(.horizontal,12)
                HStack(spacing:0) {
                    Text(stage.title).font(.callout)
                    Spacer(minLength:2)
                    cell(primary,stage)
                    cell(secure,stage)
                }.padding(.horizontal,12).frame(height:28)
            }
            Divider().padding(.horizontal,12)
            HStack(spacing:0) {
                Text(L("Всего","Total")).font(.callout.weight(.medium))
                Spacer()
                ForEach([0,1],id:\.self) { index in
                    Text((index == 0 ? primary:secure).times.duration(.done) ?? "—").frame(width:86)
                }
            }.font(.caption.bold()).monospacedDigit().padding(.horizontal,12).frame(height:28)
        }
        if let ipv6 {
            Label("IPv6 · "+ipv6.short+" · "+ipv6.route.title,systemImage:"network").font(.callout)
        }
        DisclosureGroup(L("Технические данные","Technical details")) {
            VStack(alignment:.leading,spacing:6) {
                technical("macOS",primary)
                technical(provider.rawValue+" · DoH",secure)
                if let ipv6 { technical("IPv6",ipv6) }
                Text(L("DNS, TCP и TLS показывают длительность этапа. Время HTTP входит в итог. Прочерк означает, что замера нет. Маршрут — оценка после запроса, а не подтверждение пути DNS; он не определяет страну или тариф.","DNS, TCP and TLS show stage durations. HTTP time is included in the total. A dash means no measurement. Routes cannot establish country or billing."))
                    .fixedSize(horizontal:false,vertical:true)
            }.font(.caption).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,6)
        }.font(.callout).padding(.horizontal,5)
    }
    func technical(_ name:String,_ sample:ShieldProbe) -> some View {
        Text(name+" · curl \(sample.code) · "+sample.route.title+" · "+(sample.times.duration(.http).map{"HTTP +"+$0} ?? "—")).monospacedDigit()
    }
    func cell(_ sample:ShieldProbe,_ stage:ProbeStage) -> some View {
        let issue = sample.stage == stage
        let http = stage == .http && sample.status > 0
        let value = http ? "HTTP \(sample.status)" : issue ? L("Сбой","Failed") : sample.times.duration(stage) ?? "—"
        return Text(value).font(.caption.weight(.medium)).monospacedDigit()
            .foregroundStyle(issue ? Color.orange:value == "—" ? Color.secondary:.primary).frame(width:86)
    }
}

struct ShieldServices:View {
    @ObservedObject var model:Model
    var body:some View {
        Text(L("Состояние приложений","App status")).font(.headline).padding(.horizontal,4)
        Card {
            ForEach(model.visibleServices,id:\.self) { service in
                let reading = model.values[service] ?? Reading()
                let report = model.reports[service]
                if service != model.visibleServices.first { Divider().padding(.leading,54) }
                HStack(spacing:9) {
                    Mark(item:service,active:reading.state == .up)
                    VStack(alignment:.leading,spacing:3) {
                        Text(service.rawValue).font(.headline)
                        Text(report?.title ?? (reading.observation == .notInstalled ? reading.label : service == .tg ? L("Порт, соединения и сбои","Port, connections and errors") : service == .vpn ? L("Профиль и доступ через VPN","Profile and VPN connectivity") : reading.state == .paused ? L("Ожидает отключения VPN","Waiting for VPN to disconnect") : L("Служба, списки и доступ","Service, lists and access")))
                            .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal:false,vertical:true)
                    }
                    Spacer(minLength:0)
                    if reading.observation == .notInstalled {
                        Button(L("К настройкам","Settings")) { model.showPreferences(tab:1) }
                    } else { StatusButton(model:model,service:service) }
                }.padding(.horizontal,11).padding(.vertical,9)
            }
        }
        if model.visibleServices.isEmpty {
            Button(L("Выбрать приложения","Select apps")) { model.showPreferences(tab:1) }
        } else {
            Text(L("Нажми на статус для подробностей. Flow не перезапускает приложения и не меняет их настройки без твоей команды.","Click a status for details. Apps and their settings stay under your control."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).padding(.horizontal,4)
        }
    }
}
