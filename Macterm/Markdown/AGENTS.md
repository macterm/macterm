# Markdown view

This file loads when you work in `Macterm/Markdown/`. The root `AGENTS.md` has the build, the architecture and the conventions. The design is 019 of the pm folder.

`MarkdownView` shows a `.md` or `.markdown` file. It is one `NSView` that any host can hold. Its host is a pane (`MarkdownPane`, design 019 §2). It is not a general file viewer: do not add other file types (`AppState.markdownExtensions`).

## The pane

- **The surface owns the view** (`PaneSurface.ensureMarkdownView`), as it owns a terminal view, so a tab switch keeps the place. Each window that draws the pane has its own view, with its own scroll, find and Back. `MarkdownHostView` only holds it.
- **One function opens a file** (`AppState.openMarkdown`): the pane of the tab that shows the file gets the focus, else a split beside the focused pane, else a new tab. Option-Return and Option-click on a Markdown file in Files and Preview Markdown File… (`AppCommand.previewMarkdownFile`, ⌘⇧M) call it.
- **A link, Back and Forward write the file to the model** (`ModelWriter.paneSet` with `markdown`), so the CLI and the other windows see it. A change from the model opens the file in the view (`MarkdownView.open`), which calls no `onNavigate`.
- The focus goes to the view through `FocusRestoration`, as for a terminal (`surface.contentView`). A click in the view focuses the pane (`MarkdownView.onFocus`).
- A file on a host and `macterm:whats-new` show their path until the view can read them (`Pane.localMarkdownURL` is nil).
- The context menu is `MarkdownPaneMenu`: Back, Forward, Copy, Open in Editor, Open with Default App, Reload, then the splits and Zoom. Open with Default App is not in Files for a Markdown file.
- The pane draws the system text background only where the window's background gives the text a contrast under 4.5 (`MarkdownHostView.needsTextBackground`).
- The previews (tab switcher, Capture Pane, the fade on close) are a bitmap of the view (`PanePreviewCapture`).

## The text

- **The path is Markdown → HTML → tree → attributed string.** swift-cmark makes the HTML, the HTML parser of libxml2 makes the tree (`MarkdownParser`), and one builder makes the text (`MarkdownBuilder`). Markdown and the HTML in it thus have one path. Do not add a second one for a tag.
- **There is no web view, and no script of a file runs.** The HTML of a file is data. `MarkdownBuilder` has a list of the tags that show nothing, and any other unknown tag goes away while its text stays.
- **The look is native, not GitHub's** (Ethan): system text styles, system colors and SF Symbols. Colors, fonts and `style` in a file have no effect.
- **The view is on TextKit 1 on purpose** (`MarkdownTextView.make`). TextKit 2 draws no `NSTextTable` and no `NSTextBlock`. Use nothing that asks for `textLayoutManager`.
- **Only the text on screen has a layout** (`allowsNonContiguousLayout`). Code that needs the place of a character asks `MarkdownTextView.top(ofCharacterAt:)`, which makes the layout above it first. `scroll(toCharacter:offset:)` makes the layout below it too, because the view is only as high as its laid-out text.
- `MarkdownOutline` finds the headings and the sections before the text exists, because the text of a closed section is not built. Its anchors are those of GitHub.
- A closed or open `<details>` section replaces only its own text (`MarkdownBuilder.setOpen`, found by the attribute `markdownSections`).
- Find does not reach the text of a closed section, for the same reason.
- The emoji names are in `emoji.txt` (gemoji). `MarkdownLicenses.txt` has the licenses of gemoji, swift-cmark and Prism, and the app bundle must include it.

## Images and videos

- **An image or a video is a `MarkdownMediaCell` in the text** (TextKit 1 attachment cell). The cell gives the space, and `MarkdownTextView.placeMedia` puts a real view there before each draw: `MarkdownImageView` (`NSImageView`, which plays a GIF) or `MarkdownPlayerView` (`AVPlayerView`). Place the views before a draw, never in it: a view placed in a draw is missing after a change. Only the cells near the screen have views.
- **The sources are in one rule** (`MarkdownMedia.Source`): a local file, or `https`. No `http` and no other scheme, also after a redirect. A source that the rule refuses shows the alt text.
- **The web gets no cookie and no referrer** (`MarkdownMediaLoader`, an ephemeral session with no cookie store). A web video is first a file of its own, so the player sends nothing. An image is at most 20 MB, a video 100 MB.
- A local image has its size before the first draw. A web image and a video take their space when they arrive. Until then, and when it cannot load, the cell draws its label: the alt text, or the file name of a video. A copy has the label in the place of the cell.
- A paragraph that is only a link to a GitHub video attachment is that video (`MarkdownMedia.isGitHubVideo`), because GitHub writes a video so.
- **The video rules are in `MarkdownVideoPlayer`**: muted at the start; `autoplay` with `loop` has no controls, and a click plays or stops it; with Reduce Motion on, nothing plays by itself (a GIF also stops); a video off screen pauses, and plays again on screen if it played when it went away.
- A WebM video, and any video that AVFoundation cannot play, is a `MarkdownVideoBox`: its file name and Open in Browser (Ethan).
- A new text of the same file (a reload, a new text size) takes the cells of the text before (`MarkdownBuilder` `reusing:`), so a video plays on and an image does not load again.

## The color of code

- `MarkdownHighlighter` finds the tokens of a code block with Prism (`prism.js`) in JavaScriptCore, not on the main thread. A language that Prism does not know and a block over a limit of the highlighter stay plain. After a slow block, the rest of the document stays plain. Do not raise the limits without a measurement of odd text: nothing can stop Prism in a block.
- **The colors are not in the text.** The builder puts a `MarkdownCodeBlock` on the text of each block, and `MarkdownLayoutManager` gives AppKit the colors of the part that it draws. Do not put them in the text: that holds the main thread in a large file.
- A new text of the same document takes the tokens of the blocks that it keeps (`MarkdownView.colorCode(known:)`).
- `MarkdownCode.Kind` has the colors, and the token names of Prism for each. They are system colors.
- `prism.js` is made by `scripts/bundle-prism.py`, which has the version, the hash and the languages. Do not edit it by hand.

## The view and its host

- **The view knows nothing of its place.** The host makes it with a URL, gives it a size and the keys (`focus()`), and sets its actions: `onNavigate` (a link, Back or Forward put another file in the view), `openInEditor`, `onEscape`, `onFocus` and `contextMenu`. It calls `goBack()`, `goForward()` and `open(_:)`.
- **The view draws no background.** The host's shows through. The light or dark look is the appearance of the host.
- **The keys of the view are in `MarkdownView.Key`.** ⌘← and ⌘→ are Back and Forward, and go on when there is nothing to go to. AppKit asks every view of a window for a key equivalent, so the view answers only while it has the keys. They are fixed and are not `AppCommand`s. In a terminal window, `KeyRouter` sees each key first. ⌘[ (Previous Project) and ⌘R (Rename Tab) are not keys of the view.
- Escape closes the find bar. With none, it goes to the host.
- **A link never runs a file** (`MarkdownLink`). Web and mail addresses go to their default app, Markdown files open in the same view, and any other local file shows in Finder. All other schemes do nothing.
- The file reloads at each change (`MarkdownFileWatcher`), and the text on screen stays on screen (`MarkdownView.index(_:from:to:)`). A file that is gone keeps its last text, because an editor can replace the file.

## Tests

`MactermTests/Markdown/Fixtures/` has five real READMEs and the samples of the design. The tests read them from the checkout. `LICENSES.txt` there has the licenses of those projects.
