#if !SWIFT_PACKAGE
import SwiftUI
import Testing
@testable import Chirp

@MainActor
struct ChirpThemeTests {
    private typealias T = ChirpTheme

    @Test func pendingReportAndChangedMembershipHaveDistinctCues() {
        let waiting = RoomSecurity(level: .pending)
        let changed = RoomSecurity(level: .pending, rosterChanged: true)
        #expect(waiting.title == "正在确认核验状态")
        #expect(waiting.symbol == "clock")
        #expect(waiting.tone.background == T.surfaceSubtle)
        #expect(changed.title == "名单已变，正在确认")
        #expect(changed.symbol == "exclamationmark.shield.fill")
        #expect(changed.tone.background == T.warning.background)
        #expect(waiting.explanation != changed.explanation)
    }

    @Test func appearanceSelectionUsesTheCurrentSystemSettingUnlessOverridden() {
        #expect(AppAppearance.system.colorScheme == nil)
        #expect(AppAppearance.light.colorScheme == .light)
        #expect(AppAppearance.dark.colorScheme == .dark)
        #expect(AppAppearance(rawValue: "unknown") == nil)
    }

    private struct RGB {
        let red, green, blue, alpha: Double

        func over(_ other: RGB, fraction: Double? = nil) -> RGB {
            let a = fraction ?? alpha
            return RGB(red: red * a + other.red * (1 - a),
                       green: green * a + other.green * (1 - a),
                       blue: blue * a + other.blue * (1 - a), alpha: 1)
        }

        var luminance: Double {
            func linear(_ c: Double) -> Double {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func contrast(_ other: RGB) -> Double {
            let a = luminance, b = other.luminance
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
    }

    private func resolve(_ color: Color, dark: Bool) throws -> RGB {
        #if os(macOS)
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        var rgb: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            rgb = NSColor(color).usingColorSpace(.sRGB)
        }
        let c = try #require(rgb)
        return RGB(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent)
        #else
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let c = UIColor(color).resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        try #require(c.getRed(&r, green: &g, blue: &b, alpha: &a))
        return RGB(red: r, green: g, blue: b, alpha: a)
        #endif
    }

    @Test(arguments: [false, true])
    func contrast(dark: Bool) throws {
        func check(_ foreground: Color, _ background: Color, minimum: Double = 4.5) throws {
            let bg = try resolve(background, dark: dark)
            let fg = try resolve(foreground, dark: dark).over(bg)
            let ratio = fg.contrast(bg)
            #expect(ratio >= minimum, "\(foreground) on \(background), dark = \(dark)")
        }

        #if os(macOS)
        let roomSurfaces = [T.memberCanvas, T.memberTile, T.chatCanvas, T.roomDetailCanvas]
        let pressed = try resolve(T.pressedBackground, dark: dark)
        let hover = try resolve(T.hover, dark: dark)
        #expect(dark ? pressed.luminance > hover.luminance : pressed.luminance < hover.luminance)
        for text in [T.ink, T.secondary, T.muted, T.link, T.selectedForeground] {
            try check(text, T.pressedBackground)
        }
        try check(T.focusRing, T.pressedBackground, minimum: 3)
        let members = try resolve(T.memberCanvas, dark: dark)
        let chat = try resolve(T.chatCanvas, dark: dark)
        let tile = try resolve(T.memberTile, dark: dark)
        let bubble = try resolve(T.chatReceivedBubble, dark: dark)
        #expect(dark ? members.luminance < chat.luminance : members.luminance > chat.luminance)
        #expect(dark ? members.luminance < tile.luminance : members.luminance > tile.luminance)
        #expect(chat.luminance < bubble.luminance)
        #else
        let roomSurfaces = [T.chatCanvas]
        #endif
        try check(T.onAccent, T.chatOwnBubble)
        try check(T.ink, T.chatReceivedBubble)
        let surfaces = [T.canvas, T.surface, T.raised, T.surfaceSubtle, T.hero,
                        T.accentSubtle, T.hover, T.selectedBackground, T.controlFill] + roomSurfaces
        for bg in surfaces {
            for fg in [T.ink, T.secondary, T.muted, T.link, T.selectedForeground,
                       T.success.foreground, T.warning.foreground, T.danger.foreground, T.info.foreground] {
                try check(fg, bg)
            }
            for cue in [T.icon, T.focusRing, T.border, T.accent] {
                try check(cue, bg, minimum: 3)
            }
        }
        for fill in [T.accent, T.accentHover, T.accentActive, T.danger.foreground,
                     T.destructiveHover, T.destructiveActive] {
            try check(T.onAccent, fill)
            for bg in [T.canvas, T.surface, T.raised, T.hero] { try check(fill, bg, minimum: 3) }
        }
        try check(T.disabledForeground, T.disabledBackground)
        try check(T.border, T.disabledBackground, minimum: 3)
        try check(T.ink, T.warning.background)
        try check(T.accent, T.warning.background, minimum: 3)
        for pair in T.avatars { try check(pair.ink, pair.fill) }
        for status in [T.success, T.warning, T.danger, T.info] {
            try check(status.foreground, status.background)
            for bg in [status.background, T.canvas, T.surface, T.raised] {
                try check(status.border, bg, minimum: 3)
            }
        }
    }

    @Test(arguments: [false, true])
    func compositedSurfaces(dark: Bool) throws {
        let canvas = try resolve(T.canvas, dark: dark)
        #if os(macOS)
        // Login actions sit on the form, an account card, or a sheet footer.
        for swatch in [T.teal, T.violet] {
            let ink = try resolve(swatch.ink, dark: dark)
            let fill = try resolve(swatch.fill, dark: dark)
            for background in [T.canvas, T.surface, T.raised] {
                let base = try resolve(background, dark: dark)
                for opacity in [0.65, 0.94, 1] {
                    #expect(ink.contrast(fill.over(base, fraction: opacity)) >= 4.5)
                }
            }
        }
        #endif
        let hero = try resolve(T.hero, dark: dark)
        for step in 0...100 {
            let gradient = hero.over(canvas, fraction: Double(step) / 100)
            for color in [T.ink, T.secondary, T.accent] {
                let text = try resolve(color, dark: dark)
                #expect(text.contrast(gradient) >= 4.5)
            }
        }
        // A white camera guide sits inside the scrim. White footage is the worst case.
        let white = try resolve(.white, dark: dark)
        let edge = try resolve(T.overlay, dark: dark).over(white)
        #expect(white.contrast(edge) >= 3)
        // Worst case for the title is white water behind the text column.
        let sea = try resolve(T.sea, dark: dark)
        #expect(white.contrast(white.over(sea, fraction: TidePanorama.roomTextOpacity)) >= 4.5)

        // The solid speaking ring overlaps a translucent halo on the member tile.
        let ring = try resolve(T.accent, dark: dark)
        let halo = try resolve(T.speakingHalo, dark: dark)
        for fill in [T.surface, T.hero, T.selectedBackground] {
            let adjacent = try halo.over(resolve(fill, dark: dark))
            #expect(ring.contrast(adjacent) >= 3)
        }
    }

    #if os(macOS)
    @Test func loginPaintingBalancesWaterOnBothSidesOfTheGull() {
        let windows = [
            MacWorkspace.minimum,
            CGSize(width: MacWorkspace.minimum.width, height: 960),
            MacWorkspace.initial,
            CGSize(width: 1440, height: 650),
            CGSize(width: 1920, height: MacWorkspace.minimum.height),
        ]
        for window in windows {
            let width = WelcomePainting.panelWidth(in: window)
            #expect(window.width - width >= MacWorkspace.minimum.width / 2)
            if window == MacWorkspace.initial { #expect(width == window.width / 2) }
            let frame = WelcomePainting.imageFrame(in: CGSize(width: width, height: window.height))
            #expect(frame.width == frame.height)
            #expect(frame.minX <= 0.01 && frame.maxX >= width)
            // Painted tips in Welcome.png, measured independently of the panel layout.
            let left = frame.minX + frame.width * 210 / 1254
            let right = width - (frame.minX + frame.width * 847 / 1254)
            #expect(abs(left - right) < 1)
            #expect(left > width * 0.16)
            #expect(frame.minY + frame.height * 325 / 1254 > 0)
            #expect(frame.minY + frame.height * 727 / 1254 < window.height - 160)
        }
    }
    #endif

    @Test func callArtworkKeepsEachSubjectVisible() {
        #if os(iOS)
        let banners = [CGSize(width: 32, height: 32)]
        #else
        let banners = [CGSize(width: 515, height: 142), CGSize(width: 915, height: 119),
                       CGSize(width: 1920, height: 98)]
        #endif
        // Visible vertical bounds within each 3:1 painting, taken from the source artwork.
        let subjects: [(CoastScene, ClosedRange<CGFloat>)] = [
            (.beacon, 0.13...0.66), (.sail, 0.24...0.74), (.moon, 0.05...0.77), (.tide, 0.29...0.64)
        ]
        for (scene, bounds) in subjects {
            for banner in banners {
                #if os(iOS)
                let size = banner
                let image = scene.frame(in: size, thumbnail: true)
                #else
                let size = RoomCallCover.artworkSize(for: scene, in: banner)
                let image = RoomCallCover.imageFrame(for: scene, in: size)
                #endif
                let row = scene == .tide ? 0 : CGFloat(scene.rawValue)
                let top = image.minY + (row + bounds.lowerBound) * image.width / 3
                let bottom = image.minY + (row + bounds.upperBound) * image.width / 3
                #expect(top > 0 && bottom < banner.height)
                #expect(size.width <= banner.width && image.width >= size.width)
            }
        }
    }

    @Test func panoramaKeepsBothWingtipsVisible() {
        let samples: [(CGSize, CGFloat)] = [
            (CGSize(width: 360, height: 208), 0.61),
            (CGSize(width: 416, height: 134), 0.61),
            (CGSize(width: 820, height: 208), 0.61),
            (CGSize(width: 308, height: 96), 0.61),
            (CGSize(width: 308, height: 109), 0.61),
            (CGSize(width: 350, height: 108), 0.5),
            (CGSize(width: 384, height: 94), 0.5),
        ]
        for (size, textFraction) in samples {
            let frame = TidePanorama.imageFrame(in: size)
            let viewport = CGRect(origin: .zero, size: size)
            #expect(frame.contains(viewport))
            // Bounds of the painted wings in both versions of the 2172 × 724 panorama.
            let wings = CGRect(x: frame.minX + frame.width * 0.595, y: frame.minY + frame.height * 0.295,
                               width: frame.width * 0.168, height: frame.height * 0.333)
            #expect(viewport.contains(wings))
            #expect(wings.minX > size.width * textFraction)
        }
        #expect(TidePanorama.imageFrame(in: CGSize(width: 0, height: 178)) == .zero)
    }

    @Test(arguments: [false, true])
    func catalogMatchesBrand(dark: Bool) throws {
        let system = try resolve(Color("AccentColor"), dark: dark)
        let primary = try resolve(T.accent, dark: dark)
        #expect(abs(system.red - primary.red) < 0.005)
        #expect(abs(system.green - primary.green) < 0.005)
        #expect(abs(system.blue - primary.blue) < 0.005)
        #if os(macOS)
        #expect(NSImage(named: "ChirpBrandMark") != nil)
        let menuIcon = NSImage(resource: .chirpStatusTemplate)
        #expect(menuIcon.isTemplate)
        #expect(menuIcon.size == NSSize(width: 18, height: 18))
        #else
        #expect(UIImage(named: "ChirpBrandMark") != nil)
        #endif
    }
}
#endif
