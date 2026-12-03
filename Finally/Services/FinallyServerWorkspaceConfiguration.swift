import Foundation

struct FinallyServerWorkspaceConfiguration: Codable {
    var baseURL: String?
    var defaultProjectID: Int64?
}

extension UserSession {
    var finallyServerConfiguration: FinallyServerWorkspaceConfiguration {
        get {
            guard providerIdentity == .finallyServer,
                  let providerConfigurationData,
                  let configuration = try? JSONDecoder().decode(
                      FinallyServerWorkspaceConfiguration.self,
                      from: providerConfigurationData
                  ) else { return FinallyServerWorkspaceConfiguration() }
            return configuration
        }
        set {
            providerConfigurationData = try? JSONEncoder().encode(newValue)
        }
    }

    var serverBaseURL: String? {
        get { finallyServerConfiguration.baseURL }
        set {
            var configuration = finallyServerConfiguration
            configuration.baseURL = newValue
            finallyServerConfiguration = configuration
        }
    }

    var serverDefaultProjectID: Int64? {
        get { finallyServerConfiguration.defaultProjectID }
        set {
            var configuration = finallyServerConfiguration
            configuration.defaultProjectID = newValue
            finallyServerConfiguration = configuration
        }
    }
}
