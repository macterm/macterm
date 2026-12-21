import AppKit
@testable import Macterm
import Testing

@MainActor
struct TerminalFontCatalogTests {
    private typealias Member = TerminalFontCatalog.Member

    /// One row for each family, drawn with its Regular member, in name order.
    @Test
    func each_family_has_one_row_with_its_regular_member() {
        let catalog = TerminalFontCatalog(members: [
            Member(family: "Menlo", postScriptName: "Menlo-Bold", style: "Bold"),
            Member(family: "Menlo", postScriptName: "Menlo-Regular", style: "Regular"),
            Member(family: "Menlo", postScriptName: "Menlo-Italic", style: "Italic"),
            Member(family: "Andale Mono", postScriptName: "AndaleMono", style: "Book"),
        ])
        #expect(catalog.families == [
            .init(name: "Andale Mono", postScriptName: "AndaleMono"),
            .init(name: "Menlo", postScriptName: "Menlo-Regular"),
        ])
    }

    /// The built-in font has its own row, a hidden system family is not for
    /// the user, and a quote cannot be written in the config line.
    @Test
    func the_built_in_font_hidden_families_and_quotes_are_left_out() {
        let catalog = TerminalFontCatalog(members: [
            Member(family: "JetBrains Mono", postScriptName: "JetBrainsMono-Regular", style: "Regular"),
            Member(family: ".SF NS Mono", postScriptName: ".SFNSMono", style: "Regular"),
            Member(family: "A \"B\"", postScriptName: "AB", style: "Regular"),
            Member(family: "Monaco", postScriptName: "Monaco", style: "Regular"),
        ])
        #expect(catalog.families.map(\.name) == ["Monaco"])
    }

    /// The Mac's own monospaced fonts are found, and each row's font exists.
    @Test
    func the_macs_monospaced_fonts_are_found() {
        let catalog = TerminalFontCatalog.load()
        let names = catalog.families.map(\.name)
        #expect(names.contains("Menlo"))
        #expect(names.contains("Monaco"))
        #expect(!names.contains("Helvetica"))
        for family in catalog.families {
            #expect(NSFont(name: family.postScriptName, size: 13) != nil, "\(family.name)")
        }
    }
}
