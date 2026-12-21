import Foundation

enum SecureResolver:String, CaseIterable {
    case quad9 = "Quad9", cloudflare = "Cloudflare", google = "Google"
    var host:String {
        switch self {
        case .quad9: return "dns.quad9.net"
        case .cloudflare: return "cloudflare-dns.com"
        case .google: return "dns.google"
        }
    }
    var addresses:[String] {
        switch self {
        case .quad9: return ["9.9.9.9","149.112.112.112"]
        case .cloudflare: return ["1.1.1.1","1.0.0.1"]
        case .google: return ["8.8.8.8","8.8.4.4"]
        }
    }
    var endpoint:String { "https://\(host)/dns-query" }

}

enum RelayConfig {
    static let key = "State:/Network/Service/36442E97-B5C3-492A-AD08-8677D109A822/DNS"
    static let suffix = "flow-shield.test"
    static let plist = "local.flow.networkpanel.dnsrelay.plist"
}
