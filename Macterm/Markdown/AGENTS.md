# Markdown viewer

This file loads when you work in `Macterm/Markdown/`. The root `AGENTS.md` has the build, the architecture and the conventions. The design is 019 of the pm folder.

The viewer shows a `.md` or `.markdown` file in a window of its own. It opens from Files (⌥↩ or ⌥-click), from the command Preview Markdown File (⌘⇧M), and from a link in another Markdown file. It is not a general file viewer: do not add other file types.

## The text

- **The path is Markdown → HTML → tree → attributed string.** swift-cmark makes the HTML, the HTML parser of libxml2 makes the tree (`MarkdownParser`), and one builder makes the text (`MarkdownBuilder`). Markdown and the HTML in it thus have one path. Do not add a second one for a tag.
- **There is no web view and no script.** The HTML of a file is data. `MarkdownBuilder` has a list of the tags that show nothing, and any other unknown tag goes away while its text stays.
- **The look is native, not GitHub's** (Ethan): system text styles, system colors and SF Symbols. Colors, fonts and `style` in a file have no effect.
- **The view is on TextKit 1 on purpose** (`MarkdownTextView.make`). TextKit 2 draws no `NSTextTable` and no `NSTextBlock`. Use nothing that asks for `textLayoutManager`.
- **Only the text on screen has a layout** (`allowsNonContiguousLayout`). Code that needs the place of a character asks `MarkdownTextView.top(ofCharacterAt:)`, which makes the layout above it first. `scroll(toCharacter:offset:)` makes the layout below it too, because the view is only as high as its laid-out text.
- `MarkdownOutline` finds the headings and the sections before the text exists, because the text of a closed section is not built. Its anchors are those of GitHub.
- A closed or open `<details>` section replaces only its own text (`MarkdownBuilder.setOpen`, found by the attribute `markdownSections`).
- An image shows its alt text, and a video its file name. `MarkdownBuilder` has one function for each.
- The emoji names are in `emoji.txt` (gemoji). `MarkdownLicenses.txt` has the licenses of gemoji and swift-cmark, and the app bundle must include it.

## The window

- **`MarkdownViewerWindow` is a class of its own**, so that `AppDelegate.isTerminalWindowCandidate` leaves it out by its type. It is never the cached `mainWindow`.
- `MarkdownViewers` has one viewer for each file. The same file again brings its window to the front.
- The system restores the windows after a quit (`NSWindowRestoration`), when the macOS setting of the user says so. Macterm saves nothing for it.
- **The keys of the viewer are in `MarkdownViewerWindow.Key`.** The window answers them before the menu bar, where ⌘[ and others are commands of the terminal. They are fixed and are not `AppCommand`s.
- The File menu has Open in Editor and Open with Default App only while a viewer is the key window (`MarkdownViewerMenuItems`).
- **A link never runs a file** (`MarkdownLink`). Web and mail addresses go to their default app, Markdown files open in the same window, and any other local file shows in Finder. All other schemes do nothing.
- The file reloads at each change (`MarkdownFileWatcher`), and the text on screen stays on screen (`MarkdownViewer.index(_:from:to:)`). A file that is gone keeps its last text, because an editor can replace the file.

## Tests

`MactermTests/Markdown/Fixtures/` has five real READMEs and the samples of the design. The tests read them from the checkout. The licenses of those projects permit the copies (MIT and Apache 2.0).
