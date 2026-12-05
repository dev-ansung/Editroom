import Foundation

/// A number both the Inspector and the agent tools set. The range the model keeps it in is defined once here, and the
/// tool schema, every clamp and the Inspector's slider all read it from here.
struct ParamSpec {
    /// In the model's units.
    let range: ClosedRange<Double>
    /// The Inspector shows the value times this (100 for a fraction shown as a percent).
    var display = 1.0
    /// A narrower stretch for the Inspector's slider, in the model's units; nil uses `range`.
    var slider: ClosedRange<Double>?

    func clamp(_ v: Double) -> Double { v.clamped(to: range) }

    /// The slider's range, in the units the Inspector shows.
    var sliderRange: ClosedRange<Double> {
        let r = slider ?? range
        return r.lowerBound * display...r.upperBound * display
    }

    /// "lo...hi", for a tool's description.
    var rangeText: String { "\(Self.text(range.lowerBound))...\(Self.text(range.upperBound))" }

    /// The tool schema entry for it: the description (a sentence) with the range after it, and the range as bounds.
    func schema(_ description: String) -> [String: Any] {
        ["type": "number", "description": "\(description) Range \(rangeText).", "minimum": range.lowerBound, "maximum": range.upperBound]
    }

    private static func text(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%g", v)
    }
}

extension ParamSpec {
    static let gainDB = ParamSpec(range: -60...12)
    static let speed = ParamSpec(range: 0.05...100, display: 100, slider: 0.1...50)

    static let scale = ParamSpec(range: 0.05...10, display: 100)
    static let rotation = ParamSpec(range: -360...360, slider: -180...180)
    /// X or Y offset as a fraction of the frame.
    static let offset = ParamSpec(range: -5...5)

    static let exposure = ParamSpec(range: -2...2)
    static let contrast = ParamSpec(range: -50...50)
    static let gradeSaturation = ParamSpec(range: -100...100)
    static let temperature = ParamSpec(range: -50...50)
    static let tint = ParamSpec(range: -50...50)
    static let toneLevel = ParamSpec(range: -100...100)
    static let lookIntensity = ParamSpec(range: 0...1, display: 100)

    static let hue = ParamSpec(range: -180...180)
    static let hueSaturation = ParamSpec(range: -100...100)
    static let lightness = ParamSpec(range: -100...100)
    static let levelsBlack = ParamSpec(range: 0...254)
    static let levelsWhite = ParamSpec(range: 1...255)
    static let maskCorners = ParamSpec(range: 0...100)
    static let maskFeather = ParamSpec(range: 0...200)
    static let maskShadow = ParamSpec(range: 0...100)
    static let keyThreshold = ParamSpec(range: 0...100)
    static let keyFeather = ParamSpec(range: 0...100)
    static let fillBlur = ParamSpec(range: 0...100)
    static let fillDim = ParamSpec(range: 0...100)
    static let blurAmount = ParamSpec(range: 0...100)
    static let voiceIsolation = ParamSpec(range: 0...100)

    static let titleSize = ParamSpec(range: 12...600)
    static let letterSpacing = ParamSpec(range: -20...100)
    static let animationDuration = ParamSpec(range: 0.1...3)
    static let outlineWidth = ParamSpec(range: 1...40)
    static let titleShadowOpacity = ParamSpec(range: 0...1, display: 100)
    static let titleShadowBlur = ParamSpec(range: 0...60)
    static let titleShadowDistance = ParamSpec(range: 0...60)

    static let captionSize = ParamSpec(range: 28...140)
    static let captionPosition = ParamSpec(range: 0.1...0.95, display: 100)
}
