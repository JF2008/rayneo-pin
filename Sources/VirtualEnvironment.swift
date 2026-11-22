import Foundation

enum VirtualEnvironment: String, CaseIterable, Identifiable {
    case none
    case lakesideNight
    case moonveilGrove
    case orbitalObservatory

    var id: Self { self }
    static let scenes = allCases.filter { $0 != .none }

    var title: String {
        switch self {
        case .none: return "Off"
        case .lakesideNight: return "Lakeside Night"
        case .moonveilGrove: return "Moonveil Grove"
        case .orbitalObservatory: return "Orbital Observatory"
        }
    }

    private var assetName: String? {
        switch self {
        case .none: return nil
        case .lakesideNight: return "LakesideNight"
        case .moonveilGrove: return "MoonveilGrove"
        case .orbitalObservatory: return "OrbitalObservatory"
        }
    }

    var panoramaURL: URL? { assetName.flatMap(Self.resource) }
    var previewURL: URL? { assetName.flatMap { Self.resource($0 + "-preview") } }

    var startingLongitude: Float {
        switch self {
        case .lakesideNight: return 59 / 360
        default: return 0
        }
    }

    private static func resource(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Environments")
    }
}
