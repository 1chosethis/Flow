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

// A finite supplemental resolver is safer than a whole-system catch-all.
// Only these public service zones and the synthetic local health-check zone
// are registered. Other lookups remain with the existing macOS resolvers.
extension RelayConfig {
    static let publicScopesByService:[String:[String]] = [
        "Apple":["www.apple.com"],
        "YouTube":["youtube.com","youtu.be","ytimg.com","googlevideo.com"],
        "Discord":["discord.com","discord.gg","discordapp.com","discordapp.net"],
        "GitHub":["github.com","githubusercontent.com","githubassets.com"]
    ]
    static let publicScopes = publicScopesByService.values.flatMap{$0}.sorted()
    static let matchDomains = publicScopes + [suffix]
    // Let a pre-existing resolver for the same, or a more-specific, zone
    // win rather than overriding a scoped VPN or corporate configuration.
    static let matchOrder = 300_000
    static let queryBudget:TimeInterval = 4.4
    static func covers(_ name:String) -> Bool {
        publicScopes.contains { name == $0 || name.hasSuffix("."+$0) }
    }
    static func registration(port:Int) -> [String:Any] {
        [
            "ServerAddresses":["127.0.0.1"],"ServerPort":port,
            "SupplementalMatchDomains":matchDomains,
            "SupplementalMatchOrders":Array(repeating:matchOrder,count:matchDomains.count),
            "SupplementalMatchDomainsNoSearch":true,
            "SearchOrder":matchOrder,"ServerTimeout":6
        ]
    }
    static func matchesRegistration(_ dns:[String:Any]) -> Bool {
        guard let domains = dns["SupplementalMatchDomains"] as? [String],
              domains.count == matchDomains.count, Set(domains) == Set(matchDomains),
              let orders = dns["SupplementalMatchOrders"] as? [Int],
              orders.count == domains.count, orders.allSatisfy({ $0 == matchOrder }) else { return false }
        return dns["ServerAddresses"] as? [String] == ["127.0.0.1"] &&
            (dns["ServerPort"] as? Int).map{ (1...65535).contains($0) } == true &&
            dns["SupplementalMatchDomainsNoSearch"] as? Bool == true &&
            dns["SearchOrder"] as? Int == matchOrder && dns["ServerTimeout"] as? Int == 6
    }
}
