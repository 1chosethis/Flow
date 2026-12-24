import SwiftUI

final class SupportChat:ObservableObject {
    struct Turn:Identifiable {
        let id = UUID()
        let question:String
        var answer:SupportAnswer?
    }
    @Published var draft = ""
    @Published var turns = [Turn]()
    private var dialogue = SupportDialogue()
    private var worker:ProbeCancellation?
    var waiting:Bool { turns.last.map { $0.answer == nil } ?? false }
    func invalidatePending() { if worker != nil { clear() } }
    func clear() {
        worker?.cancel()
        worker = nil
        draft = ""
        turns = []
        dialogue = SupportDialogue()
    }
    func ask(_ model:Model, text:String) {
        let input = String(text.prefix(400)).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !input.isEmpty, !waiting, !model.busy else { return }
        model.chatting = true
        draft = ""
        let privateData = input.range(of:"(?i)(://|t[.]me/|(?:secret|token|password|ключ|пароль) *[:=]|[a-f0-9]{32,})",options:.regularExpression) != nil
        let turn = Turn(question:privateData ? L("Ссылка или ключ скрыты","Link or key hidden") : input)
        turns = Array(turns.suffix(7)) + [turn]
        if privateData {
            dialogue = SupportDialogue()
            turns[turns.count-1].answer = SupportAnswer(title:L("Оставь ключ у себя","Keep your key private"),steps:[L("Опиши симптом без ссылки или ключа. Для подключения нажми TG WS Proxy → «Открыть в Telegram».","Describe the symptom without a link or key. To connect, choose TG WS Proxy → Open in Telegram.")])
            return
        }
        if let reply = model.shield.networkAnswer(input) {
            dialogue = SupportDialogue()
            turns[turns.count-1].answer = reply
            return
        }
        let current = dialogue, visible = model.visibleServices, reports = model.reports, generation = model.checkID
        let token = ProbeCancellation()
        worker = token
        // A model instance only lives for one request. Never send user input to a shell or URL.
        DispatchQueue.global(qos:.userInitiated).async {
            token.run {
                guard !token.cancelled else { return }
                var next = current
                let answer:SupportAnswer
                if let url = Bundle.main.url(forResource:"Assistant",withExtension:"plist"),
                   let net = try? IntentNet.load(url) {
                    switch next.route(input,net:net) {
                    case .reply(var reply):
                        if let s = reply.target, !visible.contains(s) { reply.settings = true }
                        answer = reply
                    case .check(let q):
                        if visible.contains(q.service) {
                            answer = SupportAnswer.inspect(q,recent:reports[q.service],includeVPN:visible.contains(.vpn))
                        } else {
                            answer = SupportAnswer(title:L("Сервис скрыт","Service hidden"),steps:[L("В настройках Flow → «Приложения» включи \(q.service.rawValue) и повтори вопрос.", "Enable \(q.service.rawValue) in Flow settings → Apps and ask again.")],target:q.service,settings:true)
                        }
                    }
                } else {
                    answer = SupportAnswer(title:L("Модель недоступна","Model unavailable"),steps:[L("Переустанови Flow из полного архива. Диагностика по нажатию на статус по-прежнему доступна.","Reinstall Flow from the complete archive. You can still click a status for diagnostics.")])
                }
                DispatchQueue.main.async { [next] in
                    guard self.worker === token, !token.cancelled, self.turns.last?.id == turn.id else { return }
                    self.worker = nil
                    guard model.checkID == generation else { self.clear(); return }
                    self.dialogue = next
                    self.turns[self.turns.count-1].answer = answer
                }
            }
        }
    }
}

struct AskBar:View {
    @ObservedObject var chat:SupportChat
    let model:Model
    var inChat = false
    @FocusState private var focused:Bool
    var body:some View {
        let empty = chat.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        HStack(spacing:9) {
            Button { model.chatting = true; focused = true } label:{
                Image(systemName:"sparkles").font(.system(size:15,weight:.semibold)).foregroundStyle(Color.indigo.gradient)
                    .frame(width:20,height:26)
            }.buttonStyle(PressStyle()).help(L("Помощник Flow","Flow assistant"))
            TextField(inChat ? L("Уточнить вопрос…","Ask a follow-up…") : L("Спросить про TG WS или ZapretMac…","Ask about TG WS or ZapretMac…"),text:$chat.draft)
                .focused($focused).textFieldStyle(.plain).font(.system(size:13))
                .onChange(of:chat.draft) { if $0.count > 400 { chat.draft = String($0.prefix(400)) } }
                .onSubmit { chat.ask(model,text:chat.draft) }
                .onAppear { if inChat { focused = true } }
            Button {
                if empty { model.chatting = true }
                else { chat.ask(model,text:chat.draft) }
            } label:{
                Image(systemName:empty && !inChat ? "bubble.left.and.bubble.right.fill":"arrow.up")
                    .font(.system(size:13,weight:.bold)).foregroundStyle(.white)
                    .frame(width:27,height:27).background(accent.gradient,in:Circle())
            }.buttonStyle(PressStyle()).disabled(chat.waiting || (inChat && empty))
                .opacity(chat.waiting || (inChat && empty) ? 0.45:1)
                .help(empty ? L("Открыть чат","Open chat"):L("Отправить","Send"))
        }.padding(.leading,12).padding(.trailing,6).frame(height:39)
        .background(.thinMaterial,in:Capsule())
        .overlay(Capsule().strokeBorder(focused ? accent.opacity(0.8):Color.primary.opacity(0.12),lineWidth:1))
        .disabled(model.busy)
    }
}

struct ChatPane:View {
    @ObservedObject var model:Model
    @ObservedObject var chat:SupportChat
    @Environment(\.accessibilityReduceMotion) var reduce
    var body:some View {
        VStack(spacing:10) {
            HStack(spacing:10) {
                Button { model.chatting = false } label:{
                    Image(systemName:"chevron.left").font(.headline).frame(width:24,height:32).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).help(L("Назад","Back"))
                Image(systemName:"sparkles").font(.title3.bold()).foregroundStyle(.white)
                    .frame(width:33,height:33).background(accent.gradient,in:RoundedRectangle(cornerRadius:11))
                VStack(alignment:.leading,spacing:1) {
                    Text(L("Помощник Flow","Flow assistant")).font(.system(size:16,weight:.bold,design:.rounded))
                    Text(L("Локально на этом Mac","On this Mac")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    ForEach([Service.tg,.zap],id:\.self) { service in
                        Menu(service.rawValue) {
                            ForEach(Article.allCases.filter { $0.service == service },id:\.self) { article in
                                Button(article.title) { chat.ask(model,text:article.title) }
                            }
                        }
                    }
                } label:{ Image(systemName:"book").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(chat.waiting || model.busy).help(L("База знаний","Knowledge base"))
                .accessibilityLabel(L("База знаний","Knowledge base"))
                Button { chat.clear() } label:{
                    Image(systemName:"trash").frame(width:30,height:30).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).disabled(chat.turns.isEmpty && chat.draft.isEmpty).help(L("Очистить чат","Clear chat"))
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        if chat.turns.isEmpty {
                            Text(L("Что не работает?","What’s going wrong?")).font(.headline)
                            Text(L("Опиши проблему без паролей и ключей. Проверю состояние сервиса на Mac и подскажу, что делать.","Describe the issue without passwords or keys. I’ll check local service status and suggest a next step.")).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                            ForEach([L("Что с сетью?","How is my network?"),L("Почему Telegram не подключается?","Why won’t Telegram connect?"),L("Почему Запрет на паузе?","Why is ZapretMac paused?"),L("В Discord не работает голос","Discord voice isn’t working")],id:\.self) { question in
                                Button { chat.ask(model,text:question) } label:{
                                    HStack { Text(question); Spacer(); Image(systemName:"arrow.up.right").font(.caption.bold()) }
                                        .padding(10).background(.primary.opacity(0.07),in:RoundedRectangle(cornerRadius:12))
                                }.buttonStyle(PressStyle())
                            }
                        }
                        ForEach(chat.turns) { turn in
                            HStack {
                                Spacer(minLength:25)
                                Text(verbatim:turn.question).padding(.horizontal,12).padding(.vertical,8)
                                    .background(accent.opacity(0.19),in:RoundedRectangle(cornerRadius:15))
                            }
                            if let a = turn.answer {
                                Card {
                                    VStack(alignment:.leading,spacing:7) {
                                        Text(verbatim:a.title).fontWeight(.semibold)
                                        ForEach(a.steps.indices,id:\.self) { i in
                                            HStack(alignment:.firstTextBaseline,spacing:6) {
                                                if a.steps.count > 1 { Text("\(i+1).").foregroundStyle(.secondary).fontWeight(.medium) }
                                                Text(verbatim:a.steps[i])
                                            }
                                        }
                                        if turn.id == chat.turns.last?.id, let page = a.shieldPage {
                                            Button("Flow Shield") {
                                                model.chatting = false
                                                model.shield.focusedSite = nil
                                                model.shield.section = page
                                                model.shield.auditTab = 0
                                                model.showingShield = true
                                            }.buttonStyle(.borderedProminent)
                                        }
                                        if turn.id == chat.turns.last?.id, let s = a.target {
                                            HStack {
                                                Button(a.recovery?.title ?? (a.settings ? L("Приложения","Apps") : s.rawValue)) {
                                                    if let action = a.recovery { action.perform(model); return }
                                                    model.chatting = false
                                                    if a.settings { model.showPreferences(tab:1) }
                                                    else { model.page = s }
                                                }.buttonStyle(.borderedProminent)
                                                if !a.settings {
                                                    Button(L("Проверить","Check")) {
                                                        model.helpService = s
                                                        model.diagnose([s])
                                                    }.help(s.scope).disabled(model.testing.contains(s))
                                                }
                                            }.padding(.top,3).disabled(model.busy)
                                        }
                                    }.fixedSize(horizontal:false,vertical:true).textSelection(.enabled).padding(12)
                                }.transition(.opacity.combined(with:.offset(y:4)))
                            } else { ProgressView(L("Разбираю вопрос…","Reading your question…")).controlSize(.small) }
                        }
                        Color.clear.frame(height:1).id("end")
                    }.padding(.horizontal,2).padding(.top,3).frame(maxWidth:.infinity,alignment:.leading)
                }.flowScroll().onAppear { reader.scrollTo("end",anchor:.bottom) }
                .onChange(of:chat.waiting) { _ in
                    withAnimation(reduce ? nil:.easeOut(duration:0.2)) { reader.scrollTo("end",anchor:.bottom) }
                }
            }
            if let choices = chat.turns.last?.answer?.choices, !choices.isEmpty {
                HStack {
                    ForEach(choices,id:\.self) { choice in
                        Button(choice) { chat.ask(model,text:choice) }
                    }
                }
            }
            AskBar(chat:chat,model:model,inChat:true)
        }.font(.system(size:13)).onExitCommand { model.chatting = false }
    }
}
