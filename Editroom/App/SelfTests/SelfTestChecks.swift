import Foundation

struct SelfTestCheck {
    let name: String
    let run: @MainActor () async -> Bool
}

/// The standalone self-test checks, run in order before the media-driven part.
extension SelfTest {
    static let checks: [SelfTestCheck] = [
        SelfTestCheck(name: "fill blur", run: { SelfTest.fillBlurCheck() }),
        SelfTestCheck(name: "alpha", run: { await SelfTest.alphaCheck() }),
        SelfTestCheck(name: "title spacing", run: { SelfTest.titleSpacingCheck() }),
        SelfTestCheck(name: "project tools", run: { await SelfTest.projectToolsCheck() }),
        SelfTestCheck(name: "title animation", run: { await SelfTest.titleAnimationCheck() }),
        SelfTestCheck(name: "stacked transition", run: { await SelfTest.stackedTransitionCheck() }),
        SelfTestCheck(name: "transform keyframe", run: { await SelfTest.transformKeyframeCheck() }),
        SelfTestCheck(name: "clip timing", run: { SelfTest.clipTimingCheck() }),
        SelfTestCheck(name: "tool registry", run: { SelfTest.toolRegistryCheck() }),
        SelfTestCheck(name: "param spec", run: { await SelfTest.paramSpecCheck() }),
        SelfTestCheck(name: "layer coverage", run: { SelfTest.layerCoverageCheck() }),
        SelfTestCheck(name: "capabilities", run: { await SelfTest.capabilitiesCheck() }),
    ]
}
