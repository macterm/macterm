import AppKit
import Testing

/// The test host has the look of a CI runner on every Mac, so that a local
/// run finds what a runner finds. The launch arguments of the test scheme
/// (`project.yml`) set it.
@MainActor
struct TestHostTests {
    @Test
    func the_accent_and_highlight_colors_are_the_default_blue() throws {
        let accent = try #require(NSColor.controlAccentColor.usingColorSpace(.sRGB))
        #expect(accent.redComponent < 0.2)
        #expect(accent.blueComponent > 0.8)
        let highlight = try #require(NSColor.selectedTextBackgroundColor.usingColorSpace(.sRGB))
        #expect(highlight.blueComponent - highlight.redComponent > 0.2)
    }

    @Test
    func the_look_is_light_and_the_scroll_bars_take_width() {
        #expect(NSApp.effectiveAppearance.name == .aqua)
        #expect(NSScroller.preferredScrollerStyle == .legacy)
    }

    @Test
    func keyboard_navigation_and_the_accessibility_settings_are_off() {
        #expect(!NSApp.isFullKeyboardAccessEnabled)
        let workspace = NSWorkspace.shared
        #expect(!workspace.accessibilityDisplayShouldReduceMotion)
        #expect(!workspace.accessibilityDisplayShouldReduceTransparency)
        #expect(!workspace.accessibilityDisplayShouldIncreaseContrast)
        #expect(!workspace.accessibilityDisplayShouldDifferentiateWithoutColor)
    }
}
