import Foundation

// Fixed seed and stable feature ordering keep training reproducible.
struct Seed:RandomNumberGenerator {
    var state:UInt64 = 20261220
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
var seed = Seed()
let labels = Intent.allCases
let width = 32
let rows = try String(contentsOfFile:CommandLine.arguments[1],encoding:.utf8).split(separator:"\n")
var samples = [([String],Int)]()
for row in rows {
    let parts = row.split(separator:"|").map(String.init)
    let label = labels.firstIndex(of:Intent(rawValue:parts[0])!)!
    for phrase in parts.dropFirst() {
        let features = IntentNet.features(Question(phrase).words)
        guard !features.isEmpty else { throw NSError(domain:"Empty training phrase — " + phrase,code:1) }
        samples.append((features,label))
    }
}
let keys = Set(samples.flatMap{$0.0}).sorted()
let vocab = Dictionary(uniqueKeysWithValues:zip(keys,keys.indices))
var train = samples.map { (x,y) in (x.map{vocab[$0]!},y) }
func random(_ count:Int) -> [Float] { (0..<count).map{_ in Float.random(in:-0.12...0.12,using:&seed)} }
var net = IntentNet(vocabulary:vocab, labels:labels, width:width,embedding:random(width*keys.count),output:random(width*labels.count))
for epoch in 0..<48 {
    train.shuffle(using:&seed)
    let rate:Float = 0.16/(1+0.04*Float(epoch))
    for (ids,y) in train {
        let (h,prob) = net.predict(ids)
        var grad = Array(repeating:Float(0),count:width)
        for i in labels.indices {
            let delta = rate*((i == y ? 1:0)-prob[i])
            for j in h.indices {
                let k = i*width+j
                grad[j] += net.output[k]*delta
                net.output[k] += h[j]*delta
            }
        }
        let scale = 1/sqrt(Float(ids.count))
        for j in h.indices { grad[j] *= (1-h[j]*h[j])*scale }
        for id in ids {
            for j in h.indices { net.embedding[id*width+j] += grad[j] }
        }
    }
}
let encoder = PropertyListEncoder()
encoder.outputFormat = .binary
let url = URL(fileURLWithPath:CommandLine.arguments[2])
try encoder.encode(net).write(to:url,options:.atomic)
print("Trained on \(samples.count) phrases, \(keys.count) features.")
for q in CommandLine.arguments.dropFirst(3) { print(q, net.classify(Question(q).words)) }
