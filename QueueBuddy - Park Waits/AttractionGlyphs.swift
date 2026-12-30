import SwiftUI

// MARK: - Custom SwiftUI silhouettes
//
// Hand-drawn shapes for the most iconic attractions and park icons. Each
// shape is normalized into a 100×100 rectangle so it scales cleanly to
// any frame.

// ── Attraction silhouettes ──────────────────────────────────────────

/// A stylized castle silhouette (five spires over a base wall), good for
/// Cinderella Castle, Hogwarts Castle, or any castle-themed landmark.
struct CastleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        // Base wall
        p.move(to: pt(10, 95))
        p.addLine(to: pt(10, 55))
        p.addLine(to: pt(22, 55))
        p.addLine(to: pt(22, 42))
        // Flag spike on small left tower
        p.addLine(to: pt(20, 42))
        p.addLine(to: pt(20, 32))
        p.addLine(to: pt(25, 32))
        p.addLine(to: pt(25, 42))
        p.addLine(to: pt(30, 42))
        p.addLine(to: pt(30, 55))
        p.addLine(to: pt(38, 55))
        // Center tall tower
        p.addLine(to: pt(38, 35))
        p.addLine(to: pt(44, 35))
        p.addLine(to: pt(44, 18))
        p.addLine(to: pt(50, 5))
        p.addLine(to: pt(56, 18))
        p.addLine(to: pt(56, 35))
        p.addLine(to: pt(62, 35))
        p.addLine(to: pt(62, 55))
        // Right small tower
        p.addLine(to: pt(70, 55))
        p.addLine(to: pt(70, 42))
        p.addLine(to: pt(75, 42))
        p.addLine(to: pt(75, 32))
        p.addLine(to: pt(80, 32))
        p.addLine(to: pt(80, 42))
        p.addLine(to: pt(78, 42))
        p.addLine(to: pt(78, 55))
        p.addLine(to: pt(90, 55))
        p.addLine(to: pt(90, 95))
        p.closeSubpath()

        // Small door rectangle inset
        p.move(to: pt(42, 95))
        p.addLine(to: pt(42, 75))
        p.addCurve(to: pt(58, 75), control1: pt(42, 68), control2: pt(58, 68))
        p.addLine(to: pt(58, 95))
        p.closeSubpath()
        return p
    }
}

/// Geodesic-ish sphere — a circle with a few diamond facets to read as
/// Spaceship Earth at small sizes.
struct GeodesicSphereShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        // Outer circle
        p.addEllipse(in: rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08))
        // Facets — crisscross to suggest panels
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = rect.width * 0.42
        for step in stride(from: -r, through: r, by: r * 0.35) {
            p.move(to: CGPoint(x: c.x + step, y: c.y - r))
            p.addLine(to: CGPoint(x: c.x + step, y: c.y + r))
        }
        for step in stride(from: -r, through: r, by: r * 0.35) {
            p.move(to: CGPoint(x: c.x - r, y: c.y + step))
            p.addLine(to: CGPoint(x: c.x + r, y: c.y + step))
        }
        return p
    }
}

/// Tree silhouette with wide, wispy canopy. Stands in for Tree of Life,
/// Animal Kingdom, Swiss Family Treehouse.
struct TreeCanopyShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        // Trunk
        p.move(to: pt(44, 95))
        p.addLine(to: pt(44, 55))
        p.addLine(to: pt(56, 55))
        p.addLine(to: pt(56, 95))
        p.closeSubpath()
        // Canopy — two overlapping blobs
        p.addEllipse(in: CGRect(x: pt(8, 20).x, y: pt(8, 20).y,
                                width: 55 * s.width, height: 45 * s.height))
        p.addEllipse(in: CGRect(x: pt(38, 12).x, y: pt(12, 12).y,
                                width: 55 * s.width, height: 48 * s.height))
        return p
    }
}

/// Tall narrow tower — Tower of Terror. Square top with antenna.
struct TowerShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        // Base
        p.move(to: pt(18, 95))
        p.addLine(to: pt(18, 78))
        p.addLine(to: pt(32, 78))
        p.addLine(to: pt(32, 30))
        p.addLine(to: pt(68, 30))
        p.addLine(to: pt(68, 78))
        p.addLine(to: pt(82, 78))
        p.addLine(to: pt(82, 95))
        p.closeSubpath()
        // Roof cap
        p.move(to: pt(30, 30))
        p.addLine(to: pt(50, 15))
        p.addLine(to: pt(70, 30))
        p.closeSubpath()
        // Antenna
        p.move(to: pt(49, 15))
        p.addLine(to: pt(49, 5))
        p.addLine(to: pt(51, 5))
        p.addLine(to: pt(51, 15))
        p.closeSubpath()
        // Window
        p.addRect(CGRect(x: pt(45, 48).x, y: pt(48, 48).y,
                         width: 10 * s.width, height: 14 * s.height))
        return p
    }
}

/// Mountain peaks — Big Thunder, Expedition Everest, Space Mountain.
struct MountainShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        p.move(to: pt(5, 88))
        p.addLine(to: pt(30, 40))
        p.addLine(to: pt(45, 62))
        p.addLine(to: pt(62, 20))
        p.addLine(to: pt(78, 55))
        p.addLine(to: pt(95, 88))
        p.closeSubpath()
        // Snow caps
        p.move(to: pt(25, 48))
        p.addLine(to: pt(30, 40))
        p.addLine(to: pt(35, 48))
        p.addLine(to: pt(33, 52))
        p.addLine(to: pt(27, 52))
        p.closeSubpath()
        p.move(to: pt(56, 30))
        p.addLine(to: pt(62, 20))
        p.addLine(to: pt(68, 30))
        p.addLine(to: pt(65, 34))
        p.addLine(to: pt(59, 34))
        p.closeSubpath()
        return p
    }
}

/// Coaster loop — a generic inverted loop track for coasters. Works as a
/// thrill-ride badge.
struct CoasterLoopShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        // Track rails — stroke these from the outside
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.05, y: rect.minY + rect.height * 0.82))
        p.addCurve(
            to: CGPoint(x: rect.minX + rect.width * 0.95, y: rect.minY + rect.height * 0.82),
            control1: CGPoint(x: rect.minX + rect.width * 0.15, y: rect.minY + rect.height * 0.0),
            control2: CGPoint(x: rect.minX + rect.width * 0.85, y: rect.minY + rect.height * 0.0)
        )
        // Support posts
        for x in [0.25, 0.5, 0.75] {
            let topY = rect.minY + rect.height * 0.82 - rect.height * 0.05
            p.move(to: CGPoint(x: rect.minX + rect.width * x, y: topY))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * 0.92))
        }
        return p
    }
}

/// Rocket — Space Mountain, Mission: SPACE.
struct RocketShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        // Body
        p.move(to: pt(50, 5))
        p.addLine(to: pt(65, 30))
        p.addLine(to: pt(65, 75))
        p.addLine(to: pt(75, 88))
        p.addLine(to: pt(60, 85))
        p.addLine(to: pt(55, 95))
        p.addLine(to: pt(45, 95))
        p.addLine(to: pt(40, 85))
        p.addLine(to: pt(25, 88))
        p.addLine(to: pt(35, 75))
        p.addLine(to: pt(35, 30))
        p.closeSubpath()
        // Window
        p.addEllipse(in: CGRect(x: pt(42, 42).x, y: pt(42, 42).y,
                                width: 16 * s.width, height: 16 * s.height))
        return p
    }
}

/// Swirled portal — Epic Universe gateway.
struct PortalShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) * 0.42
        // Concentric rings. Stroke the circles into outlines first: filled
        // as plain ellipses, the non-zero winding rule merges them into one
        // solid disc.
        var rings = Path()
        for i in 0..<4 {
            let inset = r * (1.0 - Double(i) * 0.22)
            rings.addEllipse(in: CGRect(x: c.x - inset, y: c.y - inset,
                                        width: inset * 2, height: inset * 2))
        }
        var p = rings.strokedPath(StrokeStyle(lineWidth: r * 0.09))
        // center dot
        p.addEllipse(in: CGRect(x: c.x - r * 0.08, y: c.y - r * 0.08,
                                width: r * 0.16, height: r * 0.16))
        return p
    }
}

/// Sailboat hull — Pirates of the Caribbean, Jungle Cruise.
struct SailboatShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        // Hull
        p.move(to: pt(10, 72))
        p.addLine(to: pt(90, 72))
        p.addLine(to: pt(80, 88))
        p.addLine(to: pt(20, 88))
        p.closeSubpath()
        // Mast
        p.move(to: pt(48, 72))
        p.addLine(to: pt(48, 15))
        p.addLine(to: pt(52, 15))
        p.addLine(to: pt(52, 72))
        p.closeSubpath()
        // Sail
        p.move(to: pt(52, 20))
        p.addLine(to: pt(80, 60))
        p.addLine(to: pt(52, 60))
        p.closeSubpath()
        p.move(to: pt(48, 28))
        p.addLine(to: pt(28, 60))
        p.addLine(to: pt(48, 60))
        p.closeSubpath()
        return p
    }
}

/// Pyramid — Revenge of the Mummy.
struct PyramidShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        p.move(to: pt(50, 10))
        p.addLine(to: pt(90, 85))
        p.addLine(to: pt(10, 85))
        p.closeSubpath()
        // Horizontal course lines
        for y in [30.0, 50.0, 70.0] {
            let inset = (y - 10) * 0.53
            p.move(to: pt(50 - inset, y))
            p.addLine(to: pt(50 + inset, y))
        }
        return p
    }
}

/// Carousel horse body — generic carousel attractions.
struct CarouselShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let s = CGSize(width: rect.width / 100, height: rect.height / 100)
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * s.width, y: rect.minY + y * s.height)
        }
        // Canopy
        p.move(to: pt(10, 30))
        p.addLine(to: pt(50, 8))
        p.addLine(to: pt(90, 30))
        p.closeSubpath()
        // Roof peak
        p.addRect(CGRect(x: pt(48, 4).x, y: pt(4, 4).y,
                         width: 4 * s.width, height: 6 * s.height))
        // Base circle
        p.move(to: pt(15, 30))
        p.addLine(to: pt(85, 30))
        p.addLine(to: pt(85, 80))
        p.addLine(to: pt(15, 80))
        p.closeSubpath()
        // Pole
        p.addRect(CGRect(x: pt(48, 30).x, y: pt(0, 30).y,
                         width: 4 * s.width, height: 50 * s.height))
        return p
    }
}

// ── Glyph view ──────────────────────────────────────────────────────

/// Decides which icon to render for an attraction. Order:
/// 1. Per-attraction PNG asset from the catalog (full color, ignores tint).
/// 2. Custom `Shape` silhouette for iconic rides.
/// 3. Per-ID SF Symbol from `StaticData.attractionSymbolOverrides`.
/// 4. Type-based SF Symbol fallback.
struct AttractionGlyph: View {
    let attractionId: Int
    let attractionType: String?
    var tint: Color = DB.amber
    var size: CGFloat = 24

    var body: some View {
        // A single-rider lane uses the parent ride's icon, not a generic one.
        let id = StaticData.singleRiderParentId[attractionId] ?? attractionId
        if Self.pngAttractionIds.contains(id) {
            Image("Attraction_\(id)")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else if let shape = Self.customShape(for: id) {
            shape
                .fill(tint)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: StaticData.symbol(for: id, type: attractionType))
                .font(.system(size: size * 0.75, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    /// Attraction IDs that ship with a generated PNG icon under
    /// `Attraction_<id>` in `Assets.xcassets`. Generated by the
    /// `_manifest.csv` mapping in `all_park_icons_individual/spliting/`.
    static let pngAttractionIds: Set<Int> = [
        110, 112, 113, 116, 117, 120, 123, 125, 126, 127,
        128, 130, 131, 132, 133, 134, 135, 136, 137, 138,
        140, 141, 142, 143, 146, 147, 152, 153, 155, 156,
        158, 159, 160, 161, 171, 248, 334, 355, 356, 457,
        466, 651, 655, 657, 829, 1174, 1176, 1181, 1184, 1188,
        1189, 1190, 1214, 2495, 2679, 4438, 4439, 5145, 5476, 5477,
        5984, 5985, 5986, 5987, 5988, 5989, 5990, 5991, 5992, 5994,
        5995, 5996, 5997, 5998, 5999, 6000, 6001, 6003, 6004, 6005,
        6006, 6008, 6012, 6013, 6014, 6015, 6016, 6017, 6018, 6361,
        6368, 6369, 6682, 6699, 6700, 6701, 6702, 6703, 6704, 7323,
        7333, 8721, 10914, 10915, 10916, 10920, 10921, 11527, 12387, 12425,
        12430, 12451, 13098, 13100, 13627, 13630, 13751, 13764, 13767, 13770,
        13772, 13773, 13774, 13775, 13776, 13777, 13778, 13779, 13780, 13781,
        13782, 13806, 13808, 13811, 13812, 14533, 14682, 14683, 14685, 14686,
        14687, 14688, 14689, 14690, 14691, 14692, 14693, 14694, 14695, 14859,
        14943, 16342, 16343, 16467,
    ]

    static func customShape(for id: Int) -> AnyShape? {
        switch id {
        // Castles
        // Spaceship Earth
        case 13763, 5992, 6682, 5991:      return AnyShape(CastleShape())
        case 159:                          return AnyShape(GeodesicSphereShape())
        // Trees
        case 13751, 355:                   return AnyShape(TreeCanopyShape())
        // Towers
        case 123:                          return AnyShape(TowerShape())
        // Mountains
        case 110, 14533, 130, 138, 129:    return AnyShape(MountainShape())
        // Rockets
        case 158, 248:                     return AnyShape(RocketShape())
        // Portals
        case 14690, 14740:                 return AnyShape(PortalShape())
        // Sailboats
        case 137, 134, 1187, 466:          return AnyShape(SailboatShape())
        // Pyramid
        case 6022:                         return AnyShape(PyramidShape())
        // Carousels — Constellation Carousel included here so it gets the
        // carousel shape instead of the portal shape.
        case 161, 5986, 14688:             return AnyShape(CarouselShape())
        // Signature coasters
        case 8721, 13109, 11527, 13605, 6004: return AnyShape(CoasterLoopShape())
        default: return nil
        }
    }
}

// ── Park glyph view ─────────────────────────────────────────────────

/// Park-level silhouette. Renders the per-park icon asset from the catalog,
/// falling back to a SwiftUI shape if no asset exists for that park id.
struct ParkGlyph: View {
    let parkId: Int
    var tint: Color
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let assetName = Self.assetName(for: parkId) {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
            } else {
                shape.fill(tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func assetName(for parkId: Int) -> String? {
        switch parkId {
        case 6:   return "ParkIcon-MagicKingdom"
        case 5:   return "ParkIcon-Epcot"
        case 7:   return "ParkIcon-HollywoodStudios"
        case 8:   return "ParkIcon-AnimalKingdom"
        case 64:  return "ParkIcon-IOA"
        case 65:  return "ParkIcon-USF"
        case 334: return "ParkIcon-EpicUniverse"
        default:  return nil
        }
    }

    private var shape: AnyShape {
        switch parkId {
        case 6:   return AnyShape(CastleShape())
        case 5:   return AnyShape(GeodesicSphereShape())
        case 7:   return AnyShape(TowerShape())
        case 8:   return AnyShape(TreeCanopyShape())
        case 64:  return AnyShape(CastleShape())
        case 65:  return AnyShape(GeodesicSphereShape())
        case 334: return AnyShape(PortalShape())
        default:  return AnyShape(GeodesicSphereShape())
        }
    }
}
