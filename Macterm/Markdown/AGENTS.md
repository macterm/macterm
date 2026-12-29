# Markdown Pane

This file loads when you work in `Macterm/Markdown/`. The root `AGENTS.md` has the build, the architecture and the conventions. The design is 019 of the pm folder.

`MarkdownView` shows a `.md` or `.markdown` file. It is one `NSView` that any host can hold. Its host is a pane (`MarkdownPane`, design 019 §2). It is not a general file viewer: do not add other file types (`AppState.markdownExtensions`).

## The pane

- **The pane's content owns the view** (`DocumentContent`, the `PaneContent` of a Markdown pane), as `TerminalContent` owns a terminal view, so a tab switch keeps the place. Each window that draws the pane has its own view, with its own scroll, find and Back. `MarkdownHostView` only holds it.
- **One function opens a file** (`AppState.openMarkdown`): the pane of the tab that shows the file gets the focus, else a split beside the focused pane, else a new tab. Open Markdown Pane… (`AppCommand.previewMarkdownFile`, ⌘⇧M) calls it. A file that Finder opens with Macterm, a Files pick, a ⌘-click on a path (beside the clicked pane) and CLI `open` (`AppActions.openFile`) call it while **Open Markdown files in a Markdown pane** is on (`AppState.openPreviewedMarkdown`, `Preferences.previewMarkdownFiles`, on by default). With the setting off, Return in Files opens the editor. Option-Return always opens the default app.
- **A link, Back and Forward write the file to the model** (`ModelWriter.paneSet` with `markdown`), so the CLI and the other windows see it. A change from the model opens the file in the view (`MarkdownView.open`), and the pane writes nothing back.
- The focus goes to the view through `FocusRestoration`, as for a terminal (`PaneContent.focus`). A click in the view focuses the pane (`MarkdownView.onFocus`).
- `macterm:whats-new` is the What's New file of the app (`WhatsNew.fileURL`, `Macterm/App/AGENTS.md`).
- The context menu is `MarkdownPaneMenu`: Back, Forward, Copy, Open in Editor, Open with Default App, Reload, then the splits and Zoom. What's New has no Edit pill, Open in Editor or Open with Default App (`Pane.showsWhatsNew`). ⌘E does nothing there: `AppState.openInEditor` refuses it, because a save would change the signed app.
- **Edit is one function** (`MarkdownView.edit`): the Edit pill of the pane (a `ModePill` as the other pills, the first of the row: Edit, Back, Zoomed, then the badge of a lost connection), ⌘E, Open in Editor of the menu and the button of an empty state. A file that cannot be opened has no Edit: no pill, and Open in Editor and Open with Default App are dimmed (`MarkdownView.canEdit`). The pill comes back when the view shows the file again. Edit opens the file in the terminal editor, where a ⌘-click on another text file opens it (`AppState.openInEditor`).
- **The pills are below the find bar** (`DocumentContent.findBarHeight`, which `MarkdownView.onFindBarHeight` writes), so they cover none of its controls. They move at once, as the bar does: an animation takes them across Done. An empty state has no find bar, so the height is then 0.
- **The text sets its cursor only where it owns the pointer** (`MarkdownTextView.mouseMoved`, `ownsPointer(at:)`), so the arrow of a pill over the text stays. NSTextView does not look for a view over it, and does not set its cursor on each move, so the view sets the cursor itself (`setCursor(for:)`).
- **The I-beam shows only over text** (`MarkdownTextView.cursor(at:)`, issue 1250). Over the margins, the space between blocks, the space after a line, images and videos, the cursor is the arrow. A link keeps the hand. A drag still selects from empty space, and a drag keeps the I-beam until the button is up. The text that a scroll puts under the pointer sets the cursor too (`updatePointer`). The end of a drag does too, from `setSelectedRanges`.
- **A pinch zooms the picture of the document, as it zooms a terminal pane** (issue 1090, `MarkdownView.zoom`): from 1x to `MarkdownView.maxZoom` (`PaneZoom.maxScale`), about the pointer, with no new layout. It is the magnification of the scroll view (`allowsMagnification`), so AppKit draws it, pans the zoomed text with a two-finger scroll and maps each mouse point for the selection, the links and the cursor. The text view keeps its frame and its column, and only the bounds of the clip view change. The outline, the find bar and the pills are outside the clip view and keep their size. A pinch over the outline's lines goes to the scroll view (`MarkdownView.magnify`). The zoom is not persisted.
  - The text size (⌘= and ⌘-, `MarkdownView.scale`) lays the text out again. The zoom scales that text: the two multiply.
  - A link to another page keeps the zoom and opens the page at the left edge of its text column and its top, or at its heading (UI review 1289: a kept pan showed a blank page). A jump to a heading (an anchor link, the outline) goes to the left edge of the column too (`MarkdownTextView.columnEdge`, UI review 1347): the margin of a wide pane would take the screen. Back and Forward give a page its pan again. A reload and a new text size keep the pan.
  - A zoomed document has no outline (UI review of PR 1287): the zoomed words go under its lines. The hidden outline takes no pointer and is not in the picture. At 1x it comes back (`MarkdownView.placeOutline`).
  - Reset Zoom resets it (`PaneContent.resetZoom`), and the context menu has Reset Zoom while the document is zoomed.
  - The preview is the zoomed view, as the pane shows it: a new zoom is a new picture (the bounds of the clip view change).
  - `pane pinch` zooms a Markdown pane by its pane id (`PanePinch.Args.pane`), with no settle: AppKit applies the magnification at once. It refuses while the pane shows a spinner or an empty state (`MarkdownView.canZoom`). Its offset is where the top left of the document draws (`MarkdownView.zoomOffset`), so it has the scroll.
- The pane draws the system text background only where the window's background gives the text a contrast under 4.5 (`MarkdownHostView.needsTextBackground`).
- **A document pane gets each feature of a pane through `PaneContent`**, with no rule of its own in the feature's code. The previews (tab switcher, the sidebar's tab preview, Capture Pane, the fade on close) are a bitmap of the view (`DocumentContent.preview`, `MarkdownView.picture`). The incubator gives a document of a tab that no window shows its view (`DocumentContent.incubate`), so its tab has a picture. `AppState.openMarkdown` warms a new pane as every new pane is warmed (`AppState.warmIfUnrendered`, `Macterm/Views/AGENTS.md`, issue 1286). A pane with no view has no picture, and then the whole tab has no card.

## The text

- **The path is Markdown → HTML → tree → attributed string.** swift-cmark makes the HTML, the HTML parser of libxml2 makes the tree (`MarkdownParser`), and one builder makes the text (`MarkdownBuilder`). Markdown and the HTML in it thus have one path. Do not add a second one for a tag.
- **There is no web view, and no script of a file runs.** The HTML of a file is data. `MarkdownBuilder` has a list of the tags that show nothing, and any other unknown tag goes away while its text stays.
- **The look is native, not GitHub's** (Ethan): system text styles, system colors and SF Symbols. Colors, fonts and `style` in a file have no effect.
- **The view is on TextKit 1 on purpose** (`MarkdownTextView.make`). TextKit 2 draws no `NSTextTable` and no `NSTextBlock`. Use nothing that asks for `textLayoutManager`.
- **A table never breaks a word because the pane is narrow** (issue 1239, `MarkdownTable`). The columns share the width by their longest cell (`MarkdownTableGrid.columnShares`), and each column has at least the width of its longest word. A word ends where a line can break, so a path breaks after a slash, and Korean, Chinese and Japanese break between letters (their column keeps about four letters on a line). AppKit ignores `NSTextBlock.Dimension.minimumWidth`, so the table places its columns itself.
- **Only a table scrolls to the side, never the page** (Ethan, UI review of PR 1302), except in a zoomed document. A table whose words do not fit is wider than the text column (`MarkdownTable.overflow`). Its columns then also keep their share of the pane, so a long path makes no tall row.
  - The text of the table stays in the one text view, so the selection, copy, Find and links reach each cell. `MarkdownLayoutManager` moves the lines and the cells of the table in the layout, so AppKit has the place of each character. Do not map points for a table. A point beside a table is at the edge of its room, never on a hidden cell (`MarkdownLayoutManager.glyphIndex`).
  - The typesetter makes no layout of a cell that starts outside the text container, so `MarkdownTextContainer` is wider than the column, and a cell moves only when its place is set. `MarkdownTextContainer` and `MarkdownBlock` keep all other text in the column.
  - `MarkdownTableScroller` is a native scroll view over each wide table near the screen (`MarkdownTextView.placeTables`). It has the scroller and the images of the table, and no text. A press goes through it. A scroll bar that always shows has its own space under the last row (`MarkdownTableScroller.room`). A sideways gesture over the table goes to it (`MarkdownTextView.tableScroller(for:)`), and all else goes to the page.
  - `MarkdownTable.scroll` is the one record of the user's scroll, and `MarkdownTable.offset` is that scroll in the room of the layout. A wide pane does not change the record, so a sidebar toggle and a tab switch keep it. A reload, a new text size and Back keep it for a table with the same first row (`MarkdownTextView.tableScrolls`).
  - The scroll of a table does not change the reading place. A match of Find in a hidden column scrolls the table (`MarkdownTextView.showInTable`). AppKit's own scroll in a layout does not, also when its range is one cell: only a Find command, the open find bar and a scroll of the user move a table (`MarkdownTextView.scrollRangeToVisible`).
  - Call `MarkdownTextView.measureTables` after each change of the text.
- **Text is selected as in each text view of the system: with the gestures of macOS 27, and with the mouse tracking of NSTextView before that** (Ethan, issue 1275). Never override `mouseDown` in `MarkdownTextView`: AppKit then uses the older tracking on macOS 27 too, and a drag scrolls slower at the edge.
- **`MarkdownTextView.selectionManager(_:frameOfTextContainerAt:)` gives the gestures the place of the text column.** The answer of NSTextView is wrong in a pane wider than two text columns, and a press then selects text to the right of the pointer (issue 1272).
- **The two side margins take a press as the text does** (issue 1288). The hit test of NSTextView ends at the right edge of the text column, so `MarkdownTextView.hitTest` gives the rest of the view to the text.
- **No selection starts on a video that plays in the text** (`MarkdownPlayerView.mouseDown`, issue 1288). The player keeps the press. With no override, AVPlayerView gives it to the text view, which selects. A drag that starts in the text still selects a video on its way.
- **Only the text on screen has a layout** (`allowsNonContiguousLayout`). Code that needs the place of a character asks `MarkdownTextView.top(ofCharacterAt:)`, which makes the layout above it first. `scroll(toCharacter:offset:)` makes the layout below it too, because the view is only as high as its laid-out text.
- **One reading place: the text at the top left of the visible text** (`MarkdownView.readingPlace`, UI reviews 1311 and 1347). It is the first character below the find bar, how far the top edge is below its line, and the pan from the left edge of the text column. Only the user and the view's own jumps change it: a scroll, a key, a drag that scrolls, find, a link, the outline, Back, a pinch, Reset Zoom and a new text. Every change of the geometry puts it back at its end (`MarkdownView.changeGeometry`): a size change of the view, a tile of the scroll view (the find bar, the insets) and each frame change of the text view. A scroll in a change of the geometry is AppKit's, never a scroll of the user. Do not add a second record of the place, and do not put the place back from one size change only.
  - A scroll that the text view asks of itself outside a scroll of the user is AppKit's too (`MarkdownTextView.byUser`): a key, find, a selection drag and the view's jumps are the user's.
  - Back and Forward keep the pan from the text column, as the reading place does, so a page at another width keeps its column on screen.
  - While the user pinches, the view puts back no place (`MarkdownView.zoomByUser`): AppKit can change the zoom in a tile.
  - A section that opens or closes moves the place after it with its text.
- **A size change keeps the reading place, at 1x and zoomed** (`MarkdownView.keepPlace`). A tab switch, a project switch and a preview give the view another size for a moment (no size, or the incubator's), and the text wraps again at each width. A view with no room waits for its next size.
- **A new text puts the insertion point at the first character on screen** (`MarkdownView.build`). `setAttributedString` leaves it at the end, and AppKit scrolls to it on its own (an arrow key).
- `MarkdownOutline` finds the headings and the sections before the text exists, because the text of a closed section is not built. Its anchors are those of GitHub.
- A closed or open `<details>` section replaces only its own text (`MarkdownBuilder.setOpen`, found by the attribute `markdownSections`).
- Find does not reach the text of a closed section, for the same reason.
- The emoji names are in `emoji.txt` (gemoji). `MarkdownLicenses.txt` has the licenses of gemoji, swift-cmark and Prism, and the app bundle must include it.

## Images and videos

- **An image or a video is a `MarkdownMediaCell` in the text.** It is a TextKit 1 attachment cell. The cell gives the space.
- **`MarkdownTextView.placeMedia` puts a real view in that space before each draw**: `MarkdownImageView` (`NSImageView`, which plays a GIF) or `MarkdownPlayerView` (`AVPlayerView`). Never place a view during a draw: it is then missing after a change. Only the cells near the screen have views.
- **One rule gives the sources** (`MarkdownMedia.Source`): a local file, a file on the document's host, or `https`. A source that the rule refuses shows the alt text.
- **The web gets no cookie and no referrer** (`MarkdownMediaLoader`). Its session has no cookie store. A redirect goes only to `https`. The bytes go to a file as they come, and a file over the limit stops: 20 MB for an image, 100 MB for a video.
- **A video plays only from a local MP4 or QuickTime file** (`MarkdownMediaLoader.videoExtensions`). A web video is first a file of its own. Another type, such as a playlist, would let the player get more from the web by itself.
- A local image has its size before the first draw. A web image and a video take their space when they arrive. Until then, and when it cannot load, the cell draws its label: the alt text, or the file name of a video. A copy has the label in the place of the cell.
- **Find and VoiceOver read the label** (issue 1043). The builder puts the label in the text right after the cell, with the attribute `markdownMediaLabel`. `MarkdownLayoutManager` gives it no glyph, so it draws nothing and takes no width. Its font is very small (`MarkdownBuilder.labelFontSize`), so it adds no height to its line. The cell is the one thing on screen.
  - A selection that touches the label takes the cell and the whole label (`MarkdownTextView.withMedia`). So a match selects the cell. The bubble of the match draws the view of the cell.
  - The view of an image is not an accessibility element, so VoiceOver reads the label one time.
- A paragraph that is only a link to a GitHub video attachment is that video (`MarkdownMedia.isGitHubVideo`). Its label is the link.
- **`MarkdownVideoPlayer` has the video rules.** A video is muted at the start. `autoplay` with `loop` has no controls, and a click plays or stops it. With Reduce Motion on, nothing plays by itself. A video off screen pauses, and plays again on screen if it played before. A GIF moves only on screen, and not with Reduce Motion.
- **A video has a still for the previews** (`MarkdownVideoPlayer.still`, issue 1273). The frames of an `AVPlayerView` are not in a bitmap of the view (`cacheDisplay`): the bitmap has a black box there. `MarkdownView.picture` draws the still in the place of the video, at its aspect, on a black box in its round corners, as the player draws it in the pane (UI review of PR 1291). AVPlayerView has no public setting for a clear background, so a video with an alpha channel and the bars of a video of another shape are black in the pane and in the card.
  - The still is the first frame until the video stops at another time: a pause, or a jump of a video that does not play (the scrubber). `AVAssetImageGenerator` makes it off the main thread, and a video of a host reads its bytes through its own queue.
  - A video that plays keeps its still while a card stays up: a new still at each sample would be a new picture of the whole document for each frame. A preview that starts takes one new still of each video (`DocumentContent.rendersForPreview`), so the card shows where the video is.
  - A new still asks the text to draw the place of the video again, so the stamp of the picture changes (`MarkdownView.pictureStamp`).
  - A card plays a video that the pane plays, over its still (`MarkdownView.previewVideos`, issue 1309). A paused player shows the frame where it stopped, the same frame as the pane, so a pause, an end and Reduce Motion need no rule there.
- A video that does not play in the text (WebM, or one that does not load) is a `MarkdownVideoBox`: its label and Open in Browser. The label is cut in the middle and stays in the box. A box under `MarkdownVideoBox.rowWidth` puts the button under the label, so the label always shows.
- **A video with no controls takes every click itself** (`MarkdownPlayerView.hitTest`). After the first click, AVPlayerView puts views of its own over the video, and they take the next clicks. `MarkdownPaneTests` clicks it through the real pane.
- A new text of the same file (a reload, a new text size) takes the cells of the text before (`MarkdownBuilder` `reusing:`). A video then plays on, and a web image does not load again. A local image is read again, because the reload can come from a new image.

## A file on a host

A pane with a `host` shows a file of that host (design 019 §5). A ⌘-click on a Markdown path in a remote pane opens it (`AppState.openClickedLink`).

- **Its URL is a `RemoteFile`**, with a scheme of its own. A link, an image and a video of the document are on the same host. No code gives such a URL to `FileManager`, Finder or an app of this Mac.
- **`RemoteFileReader` reads it with `file.read`**, one request at a time. A request is 1 MiB at most, and it starts smaller: a large answer on a slow link holds back the panes and the ping of the link. The blocks of videos take 64 MiB of memory at most for each view.
- **The view never connects by itself** (`RemoteHost.fileAccess`). Only an action of the user can ask for a login or install the server: Connect, Reload, a link, Back and Forward (`MarkdownView.askHost`), as a key in a lost terminal pane does. The view reads by itself when the host connects.
- **A lost host never takes a text off the screen** (Ethan, UI review 1173). Reload keeps the text, and the pill shows the try. On every host, a link, Back and Forward keep the file on screen and its history until the host gives the other file (`MarkdownView.Navigation`). Reload ends that wait. The model gets the new file only then. Not Connected shows only in a pane with no text, for example after a quit and an open with the host down.
- **The pane shows a lost connection as a terminal pane does** (Ethan, UI review 1135): the same pill (`RemoteLinkPill`) from the same state (`Pane.remoteLinkBadge`, `Macterm/Remote/AGENTS.md`). A connection that ended comes back with the reconnect sweep, which asks nothing.
- An image that waits for the connection loads after it, and so does a video (`MarkdownRemoteVideo`).
- The file does not reload by itself. Reload reads it again, with its images and videos.
- The spinner shows after 0.3 s, and only with no text on screen.
- The empty states and the tooltip of the tab show `host:path` (`RemoteFile.displayPath`).
- Edit opens the editor of the host, in a remote pane (`TextFileEditor.typedCommand(hostPath:)`). The menu has no Open with Default App.

## The color of code

- `MarkdownHighlighter` finds the tokens of a code block with Prism (`prism.js`) in JavaScriptCore, not on the main thread. A language that Prism does not know and a block over a limit of the highlighter stay plain. After a slow block, the rest of the document stays plain. Do not raise the limits without a measurement of odd text: nothing can stop Prism in a block.
- **The colors are not in the text.** The builder puts a `MarkdownCodeBlock` on the text of each block, and `MarkdownLayoutManager` gives AppKit the colors of the part that it draws. Do not put them in the text: that holds the main thread in a large file.
- A new text of the same document takes the tokens of the blocks that it keeps (`MarkdownView.colorCode(known:)`).
- `MarkdownCode.Kind` has the colors, and the token names of Prism for each. They are system colors.
- `prism.js` is made by `scripts/bundle-prism.py`, which has the version, the hash and the languages. Do not edit it by hand.

## The outline

- **The outline is part of `MarkdownView`, so every host has it** (`MarkdownOutlineView`, issue 1101, as in Notion). It is one short line for each heading of `MarkdownOutline.headings`, at the top left of the text. A higher level has a longer line, and a lower level is indented a little. The line of the section on screen is in the label color.
- **A file with fewer than two headings has no outline** (`MarkdownOutlineView.minimumHeadings`). A heading with no text (only an image) is not in it. There is no setting and no keybind.
- **A pane narrower than `MarkdownView.outlineMinimumWidth` has no outline** (Ethan). The text beside the open panel must keep `MarkdownView.readableTextWidth`.
- When the pane is too short for a line for each heading (`MarkdownOutlineView.lineStep`), the lines around the current heading show. The panel scrolls.
- **A pointer that rests on the lines opens a panel with the names** (`MarkdownOutlineView.restTime`), and the panel closes when the pointer leaves it. The hover is an `NSTrackingArea`, and the real place of the pointer decides the close. The row under the pointer shows its bezel (`showsBorderOnlyWhileMouseInside`). A click on a name scrolls to the heading (`MarkdownView.goToHeading`). A closed section around it opens first. A pointer that only crosses the lines opens nothing, because the open panel covers the start of the headings and takes the press. A panel that still closes opens again at once.
- **The panel slides and fades in and out** (`MarkdownOutlineView.setOpen`) with the timing of `PaletteMotion`. With Reduce Motion on, it changes in one frame. The outline gets its new size at once, so the hover target does not follow the animation, and a panel that closes takes no click. A change in the middle of the animation turns it around from where it is.
- Every name is in the label color. The current name is semibold.
- The list of names never scrolls to the side.
- **The current section is the last heading at or above a point `MarkdownView.currentSectionDepth` under the top of the visible text** (`MarkdownOutline.current`). A heading in a closed section is not in the text, so it is never current.
- **A click on a name marks that heading until the text scrolls.** Near the end of a file the text cannot scroll the heading to the top, so the rule above would mark the heading before it.
- The outline is only as large as its column of lines or its panel, so it takes no click and no selection outside them. The column is the hover target, also between the lines. A scroll over it scrolls the text. It is at the top of the scroll view's clip view, so it is under the find bar. The pills of the pane are at the top right, over the view.
- VoiceOver reads the outline as one group, with a button for each heading, also while it is closed.

## The view and its host

- **The view knows nothing of its place.** The host makes it with a URL, gives it a size and the keys (`focus()`), and sets its actions: `onNavigate` (a link, Back or Forward put another file in the view), `openInEditor`, `onEscape`, `onFocus` and `contextMenu`. It calls `goBack()`, `goForward()` and `open(_:)`.
- **The view draws no background.** The host's shows through. The light or dark look is the appearance of the host.
- **The keys of the view are in `MarkdownView.Key`.** ⌘← and ⌘→ are Back and Forward, and go on when there is nothing to go to. AppKit asks every view of a window for a key equivalent, so the view answers only while it has the keys. They are fixed and are not `AppCommand`s. In a terminal window, `KeyRouter` sees each key first. ⌘[ (Previous Project) and ⌘R (Rename Tab) are not keys of the view.
- Escape closes the find bar. With none, it goes to the host.
- **The find bar gives the keys back to its own text** (`MarkdownTextView.firstResponderWhenDeactivated`). Without it, AppKit gives them to the next key view, which can be another pane, and a focus on another pane ends the zoom.
- **A link never runs a file** (`MarkdownLink`). Web and mail addresses go to their default app, Markdown files open in the same view, and any other local file shows in Finder. Another file on a host does nothing. All other schemes do nothing.
- A local file reloads at each change (`MarkdownFileWatcher`), and the text on screen stays on screen (`MarkdownView.index(_:from:to:)`). A file that is gone keeps its last text, because an editor can replace the file.

## Tests

`MactermTests/Markdown/Fixtures/` has five real READMEs and the samples of the design. The tests read them from the checkout. `LICENSES.txt` there has the licenses of those projects.
