import Foundation

/// Optional project metadata. It never changes how the command is launched.
public struct ProjectNetwork: Codable, Equatable, Sendable {
    public let ports: [Int]
    public let webURL: String?

    public static func parse(ports: String, webURL: String) throws -> ProjectNetwork? {
        let raw = ports.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = webURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty || !address.isEmpty else { return nil }

        var numbers = Set<Int>()
        if !raw.isEmpty {
            for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                let text = part.trimmingCharacters(in: .whitespaces)
                guard text.allSatisfy(\.isNumber), let port = Int(text), (1...65535).contains(port) else {
                    throw ValidationError.ports
                }
                numbers.insert(port)
            }
        }
        let network = ProjectNetwork(ports: numbers.sorted(), webURL: address.isEmpty ? nil : address)
        if network.webURL != nil && network.browserURL == nil { throw ValidationError.webURL }
        return network
    }

    /// Validate again when opening, since projects.json can be edited outside the app.
    public var browserURL: URL? {
        guard let webURL, let parts = URLComponents(string: webURL),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.rangeOfPort == nil || (1...65535).contains(parts.port ?? 0) else { return nil }
        return parts.url
    }

    public var localWebPort: Int? {
        guard let url = browserURL, let host = url.host?.lowercased(),
              ["localhost", "127.0.0.1", "::1"].contains(host) else { return nil }
        return url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    public var registeredPorts: [Int] {
        if ports.isEmpty, let port = localWebPort { return [port] }
        return ports
    }

    private enum ValidationError: LocalizedError {
        case ports, webURL

        var errorDescription: String? {
            switch self {
            case .ports: String(localized: "Enter ports from 1 to 65535, separated by commas.")
            case .webURL: String(localized: "Enter a full http:// or https:// address without a username or password.")
            }
        }
    }
}
