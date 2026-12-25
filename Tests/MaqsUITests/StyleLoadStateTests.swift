import Testing

@testable import MaqsUI

@Suite struct StyleLoadStateTests {
    private let light = #"{"version":8,"name":"light"}"#
    private let dark = #"{"version":8,"name":"dark"}"#
    private let broken = "{"

    @Test func aStyleIsHandedOverOnceAndLoadsWithItsScheme() {
        var state = StyleLoadState()
        #expect(state.apply(nil, dark: false) == nil)
        #expect(state.apply(light, dark: false) == light)
        #expect(state.apply(light, dark: false) == nil)
        #expect(state.loaded == nil)

        #expect(state.didLoad() == false)
        #expect(state.loaded == light)
        #expect(state.apply(light, dark: false) == nil)
    }

    /// The view starts with an empty style of its own, before any assembled style is applied; a load then is not one of
    /// the map's.
    @Test func aLoadBeforeAnyStyleIsAppliedIsNotTheMaps() {
        var state = StyleLoadState()
        #expect(state.didLoad() == nil)
        #expect(state.loaded == nil)
    }

    /// With nothing loaded there is nothing to bring back; the rejected JSON stays the applied one, so it is not handed
    /// over again, while another style is.
    @Test func whenTheFirstStyleFailsNothingIsLoadedAgainAndOnlyAnotherStyleIsHandedOver() {
        var state = StyleLoadState()
        #expect(state.apply(broken, dark: false) == broken)

        #expect(state.didFail() == nil)
        #expect(state.apply(broken, dark: false) == nil)
        #expect(state.apply(light, dark: false) == light)
    }

    @Test func aStyleThatFailsAfterAnotherLoadedBringsTheLoadedOneBack() {
        var state = StyleLoadState()
        _ = state.apply(light, dark: false)
        _ = state.didLoad()
        #expect(state.apply(broken, dark: false) == broken)

        #expect(state.didFail() == light)
        #expect(state.applied == light)
        #expect(state.loaded == light)
        #expect(state.didLoad() == false)
        #expect(state.loaded == light)
    }

    /// SwiftUI applies its style again on every update; JSON MapLibre rejected is not handed over each time, only after
    /// another style has been.
    @Test func theRejectedJSONIsNotHandedOverAgainUntilAnotherStyleHasBeen() {
        var state = StyleLoadState()
        _ = state.apply(light, dark: false)
        _ = state.didLoad()
        _ = state.apply(broken, dark: false)
        _ = state.didFail()
        _ = state.didLoad()

        #expect(state.apply(broken, dark: false) == nil)
        #expect(state.apply(light, dark: false) == nil)
        #expect(state.apply(dark, dark: true) == dark)
        _ = state.didLoad()
        #expect(state.apply(broken, dark: false) == broken)
    }

    /// A failure of the style that is loaded has nothing older to fall back to, so it never loads itself in a loop.
    @Test func aFailureOfTheLoadedStyleItselfLoadsNothingAgain() {
        var state = StyleLoadState()
        _ = state.apply(light, dark: false)
        _ = state.didLoad()

        #expect(state.didFail() == nil)
        #expect(state.applied == light)
        #expect(state.loaded == light)
        #expect(state.apply(light, dark: false) == nil)
    }

    /// The content's images follow the scheme of the style that loaded, not of the one handed over: after a failed
    /// swap, the style that comes back keeps its own scheme.
    @Test func aSchemeSwapLoadsWithTheNewSchemeAndAFailedSwapKeepsTheOldOne() {
        var state = StyleLoadState()
        _ = state.apply(light, dark: false)
        #expect(state.didLoad() == false)

        #expect(state.apply(dark, dark: true) == dark)
        #expect(state.loadedDark == false)
        #expect(state.didLoad() == true)
        #expect(state.loadedDark == true)

        #expect(state.apply(broken, dark: false) == broken)
        #expect(state.didFail() == dark)
        #expect(state.didLoad() == true)
        #expect(state.loadedDark == true)
    }

    /// What lies over the map before its first style is there is in the scheme that is asked for, whichever it is by then;
    /// after that it changes with the style, not before.
    @Test func whatLiesOverTheMapHasTheSchemeAskedForUntilAStyleLoads() {
        var state = StyleLoadState()
        #expect(!state.isDark)
        for asked in [true, false, true] {
            #expect(state.apply(nil, dark: asked) == nil)
            #expect(state.isDark == asked)
        }
        _ = state.apply(dark, dark: true)
        #expect(state.isDark)
        _ = state.didLoad()
        #expect(state.isDark)

        _ = state.apply(light, dark: false)
        #expect(state.isDark)
        _ = state.didLoad()
        #expect(!state.isDark)
    }

    /// The reload runs after the failure callback, which can run inside MapLibre's setter; a style applied in between
    /// is the newer one, so the reload checks that it is still the applied style.
    @Test func aStyleAppliedBeforeTheReloadRunsSupersedesIt() {
        var state = StyleLoadState()
        _ = state.apply(light, dark: false)
        _ = state.didLoad()
        _ = state.apply(broken, dark: false)
        let reload = state.didFail()
        #expect(state.applied == reload)

        #expect(state.apply(dark, dark: true) == dark)
        #expect(state.applied == dark)
        #expect(state.applied != reload)
    }
}
