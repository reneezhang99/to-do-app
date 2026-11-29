import Foundation

/// A paid bundle of sticky colors, sold as a one-time purchase via Polar.
public enum ColorPack: String, CaseIterable, Identifiable {
    case candy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .candy: return "Candy Pack"
        }
    }

    public var priceDisplay: String {
        switch self {
        case .candy: return "$3.99"
        }
    }

    /// Colors unlocked by owning this pack, in display order.
    public var colors: [StickyColor] {
        switch self {
        case .candy: return [.candyLavender, .candyCoral, .candyPink, .candyYellow, .candyMint]
        }
    }

    /// Polar checkout link — opens in the browser.
    public var checkoutURL: URL {
        switch self {
        case .candy: return URL(string: "https://buy.polar.sh/polar_cl_sK0AiofXosBUkvEPktaB0wxzgjsrPHHPRghJi3ZyImq")!
        }
    }

    /// The Polar benefit this pack's license keys belong to. When set,
    /// redemption rejects keys from a different product (any valid key from
    /// the org used to unlock any pack). nil skips the check — fill this in
    /// from Polar dashboard → Benefits → the pack's license-key benefit ID.
    public var polarBenefitID: String? {
        switch self {
        case .candy: return nil // TODO: paste the Candy Pack benefit ID from Polar
        }
    }
}
