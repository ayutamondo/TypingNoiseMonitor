import Foundation

struct KeyboardDeviceDescriptor: Identifiable, Codable, Hashable {
    let id: String
    let productName: String
    let manufacturer: String?
    let transport: String?
    let vendorID: Int?
    let productID: Int?
    let locationID: Int?
    let serialNumber: String?

    var displayName: String {
        if let manufacturer, !manufacturer.isEmpty, !productName.lowercased().contains(manufacturer.lowercased()) {
            return "\(manufacturer) \(productName)"
        }
        return productName
    }

    var detailText: String {
        var parts: [String] = []
        if let transport, !transport.isEmpty { parts.append(transport) }
        if let vendorID, let productID {
            parts.append(String(format: "%04X:%04X", vendorID, productID))
        }
        if let locationID { parts.append("loc \(locationID)") }
        return parts.joined(separator: " · ")
    }
}

struct KeystrokeEvent: Sendable {
    let timestamp: TimeInterval
    let deviceID: String
}

struct AudioFeatures: Sendable {
    let rmsDB: Double
    let peakDB: Double
    let transientDB: Double
    let lowBandShare: Double
    let midBandShare: Double
    let highBandShare: Double
    let spectralCentroidHz: Double
}

struct KeyboardProfile: Codable, Hashable {
    let deviceID: String
    let displayName: String
    let quietMedian: Double
    let normalMedian: Double
    let loudMedian: Double
    /// Quiet-room microphone level collected before the Quiet typing stage.
    /// Older profiles decode with nil and do not enable ambient-noise pausing.
    let ambientBaselineDB: Double?
    let updatedAt: Date
}

enum TypingLevel: String, Codable {
    case quiet = "Quiet"
    case normal = "Normal"
    case loud = "Loud"

    static func from(score: Double) -> TypingLevel {
        if score >= 50 { return .loud }
        if score >= 35 { return .normal }
        return .quiet
    }
}

struct TypingSample: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let deviceID: String
    let score: Double
    let rawScore: Double
    let rmsDB: Double
    let peakDB: Double
    let transientDB: Double
    let lowBandShare: Double
    let midBandShare: Double
    let highBandShare: Double
    let spectralCentroidHz: Double
    /// RMS level sampled immediately before the key event. Audio itself is not stored.
    let ambientDB: Double?
    let intervalMilliseconds: Double?

    var signalAboveAmbientDB: Double? {
        ambientDB.map { rmsDB - $0 }
    }
}

struct MinuteTypingStats: Identifiable, Codable, Hashable, Sendable {
    let minuteStart: Date
    var keystrokeCount: Int
    var scoreTotal: Double
    /// `nil` represents statistics saved by versions before minimum tracking.
    var minimumScore: Double?
    var peakScore: Double
    var loudCount: Int

    var id: Date { minuteStart }

    var averageScore: Double {
        guard keystrokeCount > 0 else { return 0 }
        return scoreTotal / Double(keystrokeCount)
    }

}

enum InputPermissionState: Equatable {
    case granted
    case denied
    case unknown
}

enum MicrophonePermissionState: Equatable {
    case granted
    case denied
    case unknown
}
