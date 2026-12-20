import Foundation

// Shared by the build-time trainer and the offline inference path.
enum Intent: String, Codable, CaseIterable {
    case status, port, link, logs, media, pool, pause, strategy, lists, ipset, voice, video, access, start, retry, other
}

struct IntentNet: Codable {
    let vocabulary: [String:Int]
    let labels: [Intent]
    let width: Int
    var embedding: [Float]
    var output: [Float]

    static func features(_ words: [String]) -> [String] {
        var features = Set<String>()
        for word in words where word.count >= 2 {
            let chars = Array("^" + word + "$")
            features.insert(word)
            for i in 0..<(chars.count-2) {
                features.insert("#" + String(chars[i...i+2]))
            }
        }
        return features.sorted()
    }

    func predict(_ ids: [Int]) -> (hidden: [Float], probabilities: [Float]) {
        let scale = 1 / sqrt(Float(max(1,ids.count)))
        var h = [Float](repeating:0,count:width)
        for id in ids {
            for j in h.indices { h[j] += embedding[id*width+j] }
        }
        for j in h.indices { h[j] = tanh(h[j]*scale) }
        var scores = [Float](repeating:0,count:labels.count)
        for i in labels.indices {
            for j in h.indices { scores[i] += output[i*width+j]*h[j] }
        }
        let peak = scores.max() ?? 0
        let expScores = scores.map { exp($0-peak) }
        let total = expScores.reduce(0,+)
        return (h,expScores.map { $0/total })
    }

    func classify(_ words: [String]) -> (Intent,Float) {
        let features = Self.features(words)
        let ids = features.compactMap { vocabulary[$0] }
        guard !ids.isEmpty, ids.count*4 >= features.count else { return (.other,0) }
        let scores = predict(ids).probabilities
        let best = scores.indices.max { scores[$0] < scores[$1] }!
        return (labels[best],scores[best])
    }

    static func load(_ url:URL) throws -> Self {
        let n = try PropertyListDecoder().decode(Self.self,from:Data(contentsOf:url))
        guard n.width == 32, n.labels == Intent.allCases,
              n.embedding.count == n.vocabulary.count*n.width,
              n.output.count == n.width*n.labels.count,
              n.vocabulary.values.allSatisfy({ (0..<n.vocabulary.count).contains($0) })
        else { throw CocoaError(.fileReadCorruptFile) }
        return n
    }
}

struct Question {
    let tg:Bool
    let zap:Bool
    let discord:Bool
    let words:[String]
    static let telegram:Set<String> = ["tg","тг","телега","телегой","телеграмом","телеги","телеге","телегу","телеграм","телеграмм","телеграме","телеграмме","telegram","tgws","tgwsproxy","proxy","прокси","тележка","тгвс","тгвсс","телеграмма","телеграма","тележке","тележку"]
    static let zapret:Set<String> = ["zapret","zapretmac","запрет","запрету","запрета","запретом","запрете","запретмак","запретмаке","запретмака","ютуб","ютюб","ютубе","ютуба","ютюбе","youtube","ют","дискорд","дискорде","дискорда","дс","discord","дискордом","дискорду","дискордик","ютубом","yt","ютьюб","ютьюбе"]
    static let filler:Set<String> = ["как","где","что","почему","когда","у","в","на","к","для","по","ли","мне","меня","мой","моя","я","пожалуйста","с","со","и","или","то","а","это","вот","же","ну","при","он","она","так","через","там","можно","бы","чтобы","быть","про","скажи","подскажи","the","a","an","is","are","to","at","of","do","does","did","why","how","what","in","can","my","i","please","it","on","with","for","where","when","about","you","me","and","am","вс","ws","mac","мак","flow"]
    init(_ text:String) {
        let tokens = text.lowercased().replacingOccurrences(of:"ё",with:"е")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        tg = !Self.telegram.isDisjoint(with:tokens)
        zap = !Self.zapret.isDisjoint(with:tokens)
        discord = tokens.contains { $0 == "дс" || $0.hasPrefix("дискорд") || $0 == "discord" }
        words = tokens.filter { !Self.telegram.contains($0) && !Self.zapret.contains($0) && !Self.filler.contains($0) }
    }
}
