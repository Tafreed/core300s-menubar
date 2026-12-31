import Foundation

/// One set of readings from the purifier.
struct Reading: Equatable {
    var time: Date
    var isOn: Bool
    var mode: Mode
    var speed: Int? // 1 and up, nil when unknown
    var pm25: Int?
    var rating: Rating?
    var filterLife: Int?
    var childLock: Bool?
    var displayOn: Bool?
    var autoPreference: String?

    enum Mode: String {
        case auto, manual, sleep
        var title: String { rawValue.capitalized }
    }

    /// The purifier's own verdict on the air.
    enum Rating: Int, CaseIterable {
        case excellent = 1, good, moderate, poor
        var title: String { ["Excellent", "Good", "Moderate", "Poor"][rawValue - 1] }
    }

    var aqi: Int? { pm25.map(AQI.init(pm25:))?.value }

    /// Fan speed on one ordered scale: 0 off, 1 sleep, then speed 1 and up. Nil when unknown.
    var fanStep: Int? {
        if !isOn { return 0 }
        if mode == .sleep { return 1 }
        return speed.map { $0 + 1 }
    }

    static func fanTitle(step: Int) -> String {
        switch step {
        case 0: return "Off"
        case 1: return "Sleep"
        default: return "Speed \(step - 1)"
        }
    }
}

/// US AQI (EPA, 2024 breakpoints) for one PM2.5 reading. The official figure uses a 24-hour average.
struct AQI: Equatable {
    let value: Int

    init(pm25: Int) {
        let bands: [(top: Double, low: Double, high: Double)] =
            [(9.0, 0, 50), (35.4, 51, 100), (55.4, 101, 150), (125.4, 151, 200), (225.4, 201, 300), (325.4, 301, 500)]
        let pm = Double(pm25)
        var bottom = 0.0
        for band in bands {
            if pm <= band.top {
                value = Int((band.low + (pm - bottom) * (band.high - band.low) / (band.top - bottom)).rounded())
                return
            }
            bottom = band.top + 0.1
        }
        value = 500
    }

    enum Level: Int { case good, moderate, sensitive, unhealthy, veryUnhealthy, hazardous }

    var level: Level {
        switch value {
        case ...50: return .good
        case ...100: return .moderate
        case ...150: return .sensitive
        case ...200: return .unhealthy
        case ...300: return .veryUnhealthy
        default: return .hazardous
        }
    }

    var title: String {
        ["Good", "Moderate", "Unhealthy for sensitive groups", "Unhealthy", "Very unhealthy", "Hazardous"][level.rawValue]
    }
}
