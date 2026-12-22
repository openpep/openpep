// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Homologation unless the professional explicitly activated production on this Mac.
/// Each environment has its own gateway and its own registry file: numbers are never shared.
public enum SNCREnvironment: String, Codable, CaseIterable, Sendable {
    case homologation, production
    public static let defaultsKey = "openpep.sncr.environment"
    public static var current: SNCREnvironment {
        SNCREnvironment(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .homologation
    }
    public var gateway: URL {
        URL(string: self == .production ? "https://api-gateway.prd.apps.anvisa.gov.br/api-sncr/api/v1/"
            : "https://api-gateway.hmg.apps.anvisa.gov.br/api-sncr/api/v1/")!
    }
    public var registryFilename: String { self == .production ? "prescribing-production.json" : "prescribing-homologation.json" }
    public var label: String { self == .production ? "produção" : "homologação" }
}
