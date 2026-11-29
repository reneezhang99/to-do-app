import Foundation

/// Polar's customer-portal license-key endpoints. These are the
/// customer-facing (not organization-admin) endpoints — no secret API key
/// needed, safe to call directly from a distributed app. `organizationID`
/// is a public identifier, not a secret.
/// https://polar.sh/docs/features/benefits/license-keys
enum PolarLicenseService {
    private static let organizationID = "d0ce61a2-1dec-49dc-a11a-27b10e877b16"
    private static let base = URL(string: "https://api.polar.sh/v1/customer-portal/license-keys")!

    enum LicenseError: LocalizedError {
        case invalidKey
        case wrongProduct
        case serverProblem
        case network

        var errorDescription: String? {
            switch self {
            case .invalidKey: return "That license key doesn't look right. Double-check and try again."
            case .wrongProduct: return "That key is for a different purchase — it doesn't unlock this pack."
            case .serverProblem: return "The store had a hiccup on its end. Please try again in a minute."
            case .network: return "Couldn't reach the store. Check your connection and try again."
            }
        }
    }

    struct Activation {
        /// Polar's activation ID — safe to persist (it is not the key).
        let id: String?
        /// Which benefit the key belongs to, for pack binding.
        let benefitID: String?
    }

    private struct ActivateResponse: Decodable {
        let id: String
        let licenseKey: NestedKey?

        struct NestedKey: Decodable {
            let benefitId: String?

            enum CodingKeys: String, CodingKey {
                case benefitId = "benefit_id"
            }
        }

        enum CodingKeys: String, CodingKey {
            case id
            case licenseKey = "license_key"
        }
    }

    /// Activates this Mac against a license key. Throws `.invalidKey` for a
    /// bad/exhausted key, `.serverProblem` when Polar itself errored (a
    /// paying customer with a valid key must never be told the key is
    /// wrong because the store 500'd), `.network` for connectivity.
    static func activate(key: String) async throws -> Activation {
        var request = URLRequest(url: base.appendingPathComponent("activate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "key": key.trimmingCharacters(in: .whitespacesAndNewlines),
            "organization_id": organizationID,
            "label": Host.current().localizedName ?? "Mac",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw LicenseError.network
        }

        guard let http = response as? HTTPURLResponse else { throw LicenseError.network }
        switch http.statusCode {
        case 200:
            break
        case 429, 500...599:
            throw LicenseError.serverProblem
        default:
            throw LicenseError.invalidKey
        }

        // The activation ID/benefit are nice-to-haves; a 200 with an
        // unparseable body still counts as a valid redemption rather than
        // failing the purchase over it. The raw key is never returned or
        // stored anywhere.
        let decoded = try? JSONDecoder().decode(ActivateResponse.self, from: data)
        return Activation(id: decoded?.id, benefitID: decoded?.licenseKey?.benefitId)
    }
}
