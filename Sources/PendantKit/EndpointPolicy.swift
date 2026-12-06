import Foundation

/// Where audio or text may be sent: HTTPS anywhere except Limitless hosts, plain HTTP only on this Mac.
public enum EndpointPolicy {
    public enum Verdict: Equatable, Sendable { case allowed, invalid, prohibited }

    public static func check(_ url: URL) -> Verdict {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return .invalid }
        guard !host.contains("limitless") else { return .prohibited }
        switch url.scheme?.lowercased() {
        case "https": return .allowed
        case "http": return isLoopback(host) ? .allowed : .invalid
        default: return .invalid
        }
    }

    public static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}
