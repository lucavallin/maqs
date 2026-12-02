#if canImport(MapLibre)
import Foundation
import MaqsCore
import UIKit
import os

extension MaqsMap {
    // MARK: Style

    /// What one style build gave: the styles and the bases they came from, or why the bases did not build and the
    /// styles built from the last good bases instead, `nil` when there are none or those failed too.
    private enum StyleBuild: Sendable {
        case built(MapStyles, bases: (light: Data, dark: Data))
        case failed(MapError, fallback: MapStyles?)
    }

    /// Hands the gateway the table and the templates, then has the light and dark styles assembled off the main actor
    /// and publishes them, unless a newer rebuild started meanwhile. The gateway's templates come only from what the
    /// whole `Maqs` says (the online sources and the configured layers), never from one map's hillshade switch, and the
    /// gateway keeps claiming every template set it had before: no tile URL a style of this process names reaches the
    /// network unclaimed, whatever another map or a change of sources did.
    func rebuildStyles() {
        guard packsRead else { return }
        GatewayState.shared.setTable(content.table)
        let templates = MapInputs.templates(sources: sources, layers: maqs.configuration.layers,
                                            showsHillshade: configuration.showsHillshade)
        configureGateway(templates)
        let creditInputs = MapInputs.creditInputs(templates: templates, content: content, overlays: overlays)
        // Once a style is published every build publishes one, the app's or the last good base's, so the credits
        // follow the change at once; the first style's come with it.
        if styles != nil { publishCredits(creditInputs) }
        styleGeneration += 1
        let generation = styleGeneration
        let style = configuration.style
        let lastGoodBases = lastGoodBases
        let light = styleInputs(templates, dark: false)
        let dark = styleInputs(templates, dark: true)
        Task { [weak self] in
            let build = await Self.buildStyles(style, lastGoodBases: lastGoodBases, light: light, dark: dark)
            guard let self, self.styleGeneration == generation else { return }
            self.publish(build, creditInputs)
        }
    }

    /// Publishes, together, what a build that no newer rebuild superseded gave: its styles, ``lastError``, the bases to
    /// fall back on and the credits of the inputs it was built from.
    private func publish(_ build: StyleBuild, _ creditInputs: CreditInputs) {
        let built: MapStyles?
        switch build {
        case .built(let styles, let bases):
            lastGoodBases = bases
            lastError = nil
            built = styles
        case .failed(let error, let fallback):
            lastError = error
            built = fallback
        }
        guard let built else { return }
        if built != styles { styles = built }
        publishCredits(creditInputs)
    }

    private func publishCredits(_ inputs: CreditInputs) {
        creditInputs = inputs
        updateCredits()
    }

    /// Works out ``credits`` for the published style with the catalog's manifest entries. A drawn layer that gets no
    /// credit at all is logged when it first has none, and the credits known are published all the same.
    func updateCredits() {
        guard let inputs = creditInputs else { return }
        let manifest = maqs.state.catalog?.attribution ?? []
        let uncredited = Credits.uncredited(drawn: inputs.drawn, online: inputs.online, manifest: manifest,
                                            installed: inputs.installed)
        for layer in uncredited where !uncreditedLayers.contains(layer) {
            logger.error("no credit for the drawn \(layer.rawValue, privacy: .public) layer")
        }
        uncreditedLayers = Set(uncredited)
        let credits = Credits.credits(drawn: inputs.drawn, online: inputs.online, manifest: manifest,
                                      installed: inputs.installed)
        if credits != self.credits { self.credits = credits }
    }

    /// What the assembler needs for one scheme besides the base, resolved here because the accent is resolved through
    /// UIKit on the main actor.
    private func styleInputs(_ templates: MapTemplates, dark: Bool) -> StyleInputs {
        StyleInputs(
            basemap: templates.basemap, terrain: templates.terrain, landcover: templates.landcover,
            glyphs: BundledAssets.glyphsTemplate,
            sprite: BundledAssets.spriteURL, labelLanguage: configuration.labelLanguage ?? Self.deviceLanguage,
            pointsOfInterest: configuration.pointsOfInterest, overlays: content.overlays,
            visiblePlaceKinds: overlays.places, showsTrails: overlays.trails,
            content: ContentStyle(dark: dark, accentHex: Self.hex(accentColor(dark: dark))))
    }

    /// The light and dark styles of `style`, read and assembled off the main actor: the two ~220 KB bundled styles
    /// take milliseconds to parse and write again. When they do not build, the packs are still followed, from the last
    /// base styles that built: a removed pack's overlay must not stay in the style pointing at a deleted file.
    @concurrent private nonisolated static func buildStyles(
        _ style: MapStyle, lastGoodBases: (light: Data, dark: Data)?, light: StyleInputs, dark: StyleInputs
    ) async -> StyleBuild {
        let interval = signposter.beginInterval("style assembly", id: signposter.makeSignpostID(),
                                                "\(light.overlays.count) overlays")
        defer { signposter.endInterval("style assembly", interval) }
        do {
            let bases = try baseStyles(style)
            return .built(try assemble(bases, light: light, dark: dark), bases: bases)
        } catch {
            logger.error("map style not built: \(String(describing: error), privacy: .public)")
            guard let lastGoodBases else { return .failed(error, fallback: nil) }
            do {
                return .failed(error, fallback: try assemble(lastGoodBases, light: light, dark: dark))
            } catch let fallbackError {
                logger.error("map style not built from the last good base: \(String(describing: fallbackError), privacy: .public)")
                return .failed(error, fallback: nil)
            }
        }
    }

    /// The light and dark base styles `style` names.
    private nonisolated static func baseStyles(_ style: MapStyle) throws(MapError) -> (light: Data, dark: Data) {
        switch style {
        case .default: (try BundledAssets.defaultStyle(dark: false), try BundledAssets.defaultStyle(dark: true))
        case .custom(let light, let dark): (light, dark ?? light)
        }
    }

    private nonisolated static func assemble(
        _ bases: (light: Data, dark: Data), light: StyleInputs, dark: StyleInputs
    ) throws(MapError) -> MapStyles {
        MapStyles(light: try StyleAssembler.assemble(bases.light, light),
                  dark: try StyleAssembler.assemble(bases.dark, dark))
    }

    private func configureGateway(_ templates: MapTemplates) {
        let key = GatewayKey(templates: templates.gateway, onlineAllowed: templates.onlineAllowed)
        guard key != gatewayKey else { return }
        gatewayKey = key
        GatewayState.shared.configure(GatewayConfiguration(
            templates: key.templates, onlineAllowed: key.onlineAllowed, userAgent: maqs.configuration.fullUserAgent,
            sessionConfiguration: seams.gatewaySession))
        logger.info("map tile gateway configured: online \(key.onlineAllowed ? "allowed" : "off", privacy: .public), terrain \(key.templates.terrain == nil ? "off" : "on", privacy: .public), land cover \(key.templates.landcover == nil ? "off" : "on", privacy: .public)")
    }

    // MARK: Helpers

    private static var deviceLanguage: String? {
        Locale.current.language.languageCode?.identifier
    }

    /// A resolved colour as `#RRGGBB`.
    private static func hex(_ color: UIColor) -> String {
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let bytes = [red, green, blue].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }
}
#endif
