# Markdown view

This file loads when you work in `Macterm/Markdown/`. The root `AGENTS.md` has the build, the architecture and the conventions. The design is 019 of the pm folder.

`MarkdownView` shows a `.md` or `.markdown` file. It is one `NSView` that any host can hold. No part of the app holds it yet: its host is a pane, and the third pass of the design defines that pane. It is not a general file viewer: do not add other file types.

## The text

- **The path is Markdown → HTML → tree → attributed string.** swift-cmark makes the HTML, the HTML parser of libxml2 makes the tree (`MarkdownParser`), and one builder makes the text (`MarkdownBuilder`). Markdown and the HTML in it thus have one path. Do not add a second one for a tag.
- **There is no web view, and no script of a file runs.** The HTML of a file is data. `MarkdownBuilder` has a list of the tags that show nothing, and any other unknown tag goes away while its text stays.
- **The look is native, not GitHub's** (Ethan): system text styles, system colors and SF Symbols. Colors, fonts and `style` in a file have no effect.
- **The view is on TextKit 1 on purpose** (`MarkdownTextView.make`). TextKit 2 draws no `NSTextTable` and no `NSTextBlock`. Use nothing that asks for `textLayoutManager`.
- **Only the text on screen has a layout** (`allowsNonContiguousLayout`). Code that needs the place of a character asks `MarkdownTextView.top(ofCharacterAt:)`, which makes the layout above it first. `scroll(toCharacter:offset:)` makes the layout below it too, because the view is only as high as its laid-out text.
- `MarkdownOutline` finds the headings and the sections before the text exists, because the text of a closed section is not built. Its anchors are those of GitHub.
- A closed or open `<details>` section replaces only its own text (`MarkdownBuilder.setOpen`, found by the attribute `markdownSections`).
- Find does not reach the text of a closed section, for the same reason.
- An image shows its alt text, and a video its file name. `MarkdownBuilder` has one function for each.
- The emoji names are in `emoji.txt` (gemoji). `MarkdownLicenses.txt` has the licenses of gemoji, swift-cmark and Prism, and the app bundle must include it.

## The color of code

- `MarkdownHighlighter` finds the tokens of a code block with Prism (`prism.js`) in JavaScriptCore, not on the main thread. A language that Prism does not know and a block over a limit of the highlighter stay plain. After a slow block, the rest of the document stays plain. Do not raise the limits without a measurement of odd text: nothing can stop Prism in a block.
- **The colors are not in the text.** The builder puts a `MarkdownCodeBlock` on the text of each block, and `MarkdownLayoutManager` gives AppKit the colors of the part that it draws. Do not put them in the text: that holds the main thread in a large file.
- A new text of the same document takes the tokens of the blocks that it keeps (`MarkdownView.colorCode(known:)`).
- `MarkdownCode.Kind` has the colors, and the token names of Prism for each. They are system colors.
- `prism.js` is made by `scripts/bundle-prism.py`, which has the version, the hash and the languages. Do not edit it by hand.

## The view and its host

- **The view knows nothing of its place.** The host makes it with a URL, gives it a size and the keys (`focus()`), and sets three actions: `onNavigate` (a link, Back or Forward put another file in the view), `openInEditor` and `onEscape`. It calls `goBack()` and `goForward()`.
- **The view draws no background.** The host's shows through. The light or dark look is the appearance of the host.
- **The keys of the view are in `MarkdownView.Key`.** AppKit asks every view of a window for a key equivalent, so the view answers only while it has the keys. They are fixed and are not `AppCommand`s. In a terminal window, `KeyRouter` sees each key first. ⌘[ (Previous Project) and ⌘R (Rename Tab) are not keys of the view.
- Escape closes the find bar. With none, it goes to the host.
- **A link never runs a file** (`MarkdownLink`). Web and mail addresses go to their default app, Markdown files open in the same view, and any other local file shows in Finder. All other schemes do nothing.
- The file reloads at each change (`MarkdownFileWatcher`), and the text on screen stays on screen (`MarkdownView.index(_:from:to:)`). A file that is gone keeps its last text, because an editor can replace the file.

## Tests

`MactermTests/Markdown/Fixtures/` has five real READMEs and the samples of the design. The tests read them from the checkout. `LICENSES.txt` there has the licenses of those projects.
