import SwiftUI
private typealias AuditState<Value> = SwiftUI.State<Value>

struct AuditPane:View {
    @ObservedObject var shield:FlowShield
    var body:some View {
        Group {
            switch shield.auditTab {
            case 1:history
            case 2:BulletinPane(shield:shield)
            default:comparison
            }
        }.font(.callout).fixedSize(horizontal:false,vertical:true)
    }
    @ViewBuilder var comparison:some View {
        if let report = shield.result {
            if let audit = report.tunnel {
                Card {
                    VStack(alignment:.leading,spacing:7) {
                        Label(audit.title,systemImage:"lock.shield").font(.headline)
                        HStack {
                            ForEach(audit.evidence) { row in
                                Label(row.name+" · "+row.detail,systemImage:row.pass == true ? "checkmark.circle.fill":"exclamationmark.circle")
                                    .foregroundStyle(row.pass == true ? Color.teal : Color.orange)
                            }
                        }.font(.caption.weight(.medium))
                        Text(report.tunnelContrast ?? audit.help)
                    }.padding(12)
                }
            } else {
                Text(L("Отдельный тест VPN доступен при активном Happ и ручной проверке. Включить сравнение можно в расписании.","VPN comparison requires active Happ and a manual check. Enable it under Schedule.")).foregroundStyle(.secondary)
            }
            if !shield.comparison.isEmpty {
                Text(shield.comparison).padding(.horizontal,4)
            }
            Card {
                ForEach(report.checks,id:\.target.label) { row in
                    Button {
                        shield.section = 0
                        shield.focusedSite = row.target.label
                    } label:{
                        HStack {
                            Image(systemName:row.target.glyph).frame(width:16)
                            Text(row.target.label).fontWeight(.medium)
                            Spacer()
                            if let a = row.system.endpointID, let b = row.secure.endpointID {
                                Text(a == b ? L("Один IP","Same IP") : L("Разные IP","Different IPs"))
                            } else { Text(L("Нет пары IP","No IP pair")) }
                            Image(systemName:"chevron.right").font(.caption)
                        }.padding(.horizontal,12).frame(height:30).contentShape(Rectangle())
                    }.buttonStyle(PressStyle())
                }
            }
            Text(L("Сравниваются адреса подключений через macOS и защищённый DNS. У сайта может быть несколько адресов.","IP comparison uses the macOS and encrypted DNS connections. Sites can have multiple addresses.")).foregroundStyle(.secondary)
        } else {
            Text(L("Сначала запусти проверку сети. Для сравнения с другой сетью переключись на неё и повтори проверку в течение получаса.","Run a network check. To compare a different network, switch to it and repeat within half an hour."))
            Button(L("К проверке сети","Network check")) { shield.section = 0 }.buttonStyle(.borderedProminent)
        }
    }
    @ViewBuilder var history:some View {
        HStack {
            Text(L("До 30 событий в памяти Flow","Up to 30 events in memory")).foregroundStyle(.secondary)
            Spacer()
            Button(L("Очистить","Clear")) { shield.clearHistory() }.disabled(shield.journal.isEmpty)
        }
        ForEach(shield.journal) { event in
            Card {
                VStack(alignment:.leading,spacing:5) {
                    HStack {
                        Circle().fill(event.ok == nil ? Color.secondary : event.ok == true ? .teal : .orange).frame(width:8,height:8)
                        Text(event.title).fontWeight(.semibold)
                        Spacer()
                        Text(event.date,style:.time).monospacedDigit().foregroundStyle(.secondary).font(.caption)
                    }
                    Text(event.detail).foregroundStyle(.secondary)
                }.padding(11)
            }
        }
    }
}

struct BulletinPane:View {
    @ObservedObject var shield:FlowShield
    @AuditState private var bulletins = [StatusBulletin]()
    @AuditState private var fetching = false
    @AuditState private var reportCode = ""
    @AuditState private var copied = false
    @AuditState private var lookup:Task<Void,Never>?
    var body:some View {
        Card {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(L("Сводки сервисов","Official status")).font(.headline)
                    Spacer()
                    if fetching { ProgressView().controlSize(.small) }
                    Button(L("Сверить","Check")) { fetch() }.disabled(fetching).buttonStyle(.borderedProminent)
                }
                Text(L("Запрос на страницы статуса GitHub и Discord. Сервисы увидят твой IP. Сбой отдельной функции может не касаться твоего подключения.","Contacts GitHub and Discord status pages. They see your IP. An incident may affect only one feature.")).foregroundStyle(.secondary)
                ForEach(bulletins) { status in
                    HStack {
                        Text(status.id).fontWeight(.medium)
                        Spacer()
                        Text(status.incident == nil ? L("Нет данных","Unavailable") : status.incident == true ? L("Есть сообщения","Issues reported") : L("Сбоев не заявлено","No reported issues"))
                        Text(status.date,style:.time).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(12)
        }
        Card {
            VStack(alignment:.leading,spacing:8) {
                Text(L("Сравнить с другим Mac","Compare with another Mac")).font(.headline)
                Text(L("Обменяйтесь кодами вручную. В коде только минута проверки и четыре результата macOS. Срок действия 15 минут.","Exchange codes manually. Each contains the minute and four macOS outcomes. Valid for 15 minutes.")).foregroundStyle(.secondary)
                if let report = shield.result, let sample = NetworkSample(report) {
                    TimelineView(.periodic(from:.now,by:30)) { context in
                        if NetworkSample(code:sample.code,now:context.date) != nil {
                            HStack {
                                Text(sample.code).font(.system(.caption,design:.monospaced))
                                Spacer()
                                Button(copied ? L("Скопировано","Copied") : L("Копировать","Copy")) {
                                    NSPasteboard.general.clearContents()
                                    copied = NSPasteboard.general.setString(sample.code,forType:.string)
                                }
                            }
                            TextField(L("Вставь код с другого Mac","Paste code from another Mac"),text:$reportCode)
                                .onChange(of:reportCode) { if $0.count > 32 { reportCode = String($0.prefix(32)) } }
                            if !reportCode.isEmpty {
                                Text(NetworkSample(code:reportCode,now:context.date).map{sample.compare($0)} ?? L("Код неверный или устарел.","Invalid or expired code."))
                            }
                        } else { Text(L("Повтори проверку сети.","Repeat the network check.")) }
                    }.onChange(of:sample.code) { _ in copied = false }
                } else { Text(L("Сначала проверь сеть.","Run a network check first.")) }
            }.padding(12)
        }
        CommunityPanel(shield:shield)
            .onDisappear { lookup?.cancel() }
    }
    func fetch() {
        guard !CommandLine.arguments.contains("--preview") else { return }
        fetching = true
        lookup = Task { @MainActor in
            async let gh = StatusBulletin.fetch(.github)
            async let dc = StatusBulletin.fetch(.discord)
            let list = await [gh,dc]
            fetching = false
            if !Task.isCancelled { bulletins = list }
        }
    }
}
