# PDF Search — developer notes

PDF Search is a single-file native macOS app (SwiftUI + PDFKit + the SQLite that ships with macOS).
It has no Xcode project and no package manager. Its one outside piece is Mozilla's Readability.js (`Readability/`, Apache 2.0, used unchanged), copied into the app's Resources by `build.sh` for Add Web Page.

## Files

- `PDFSearch.swift`: the entire app (~6,000 lines).
- `Info.plist`: bundle metadata (bundle id `local.pdfsearch`, min macOS 13; accepts PDFs/folders dropped on the Dock icon; registers the `pdfsearch://` URL scheme).
- `AppIcon.icns`: the icon.
- `build.sh`: compiles into `/Applications/PDF Search.app` (or `~/Applications` if `/Applications` isn't writable). Quits a running copy first, then runs `PDFSearch --selftest` (exercises the BibTeX parser, key rule, writer and link encoding, and parses your real `library.bib`).
- `Build PDF Search.command`: double-clickable wrapper. Checks for the developer tools, logs to `build.log`, opens the app.
- `test-pdfs/`: three tiny PDFs for checking search and highlighting.
- `Readability/`: Mozilla Readability 0.6.0 (`Readability.js`, `LICENSE.md`). `build.sh` copies `Readability.js` into `Contents/Resources`.
- `tools/`: one-time Zotero import (`import_zotero.py`) and the shared key/BibTeX helpers (`bibtools.py`).

## Building

Install Apple's Command Line Tools once (`xcode-select --install`), then double-click
`Build PDF Search.command`, or run it in Terminal. Under the hood:

```
swiftc -O -parse-as-library -swift-version 5 -target $(uname -m)-apple-macos13.0 \
  PDFSearch.swift -o "PDF Search.app/Contents/MacOS/PDFSearch" -lsqlite3
```

then copy `Info.plist` + icon into the bundle and ad-hoc sign (`codesign -s -`).
A universal (Apple Silicon + Intel) build compiles once per `-target` (`arm64-…`, `x86_64-…`) and joins them with `lipo -create`.

- `-swift-version 5` avoids Swift 6 strict-concurrency errors (the code uses GCD, not actors).
- `-parse-as-library` is needed because `@main` is in a file not named `main.swift`.
- Developed on macOS 26 with Swift 6.3; targets macOS 13+.
- An app you build yourself isn't quarantined, so there's no Gatekeeper warning.

## Data

| What | Where |
|---|---|
| Search index | `~/Library/Application Support/PDF Search/index.sqlite` (+ `-wal`, `-shm`) |
| Papers | `~/Papers` (added automatically); `~/Papers/Library` for your own papers |
| Bibliography | `library.bib` in the Papers folder (moved there from an Obsidian vault by `LeavingObsidian` in 2.17) |
| Reference collections | any other `.bib` in an added folder or one level down (e.g. a conference archive's own `.bib`) |
| Paper notes | no longer written (2.17); `Paths.writeNotes` is false |
| Bookmarks | `Bookmarks.md` in the Papers folder, one `- [@key] Author (Year) Title` line each |
| Your writing | plain `.md` files in `Writing` next to the Papers folder |
| Settings | user defaults `local.pdfsearch`: `papersFolder`, `libraryBib`, `notesFolder`, `writeNotes`, `scope`, `highlightColor`, `showMargin` |

All paths are in `enum Paths` and editable in Settings (⌘,). Indexing never modifies PDFs.
`file = {…}` fields in `library.bib`, the `pdf:` line of paper notes and `pdfsearch://` links store paths
**relative to the Papers folder** (`Library/x.pdf`, via `Paths.relative` / `Paths.absolute`), so a library
can move (another Mac, a USB stick). Absolute paths and JabRef's `:path:PDF` are still read.
Highlights and margin notes are written into the PDF being viewed.

## How it works (architecture)

Everything is in `PDFSearch.swift`, in these sections (search for `// MARK:`):

1. **App**: `PDFSearchApp` (single `Window` scene) with menu commands:
   File ▸ Add PDFs or Folders… (⌘O), Rescan Folders (⌘R), Clear Index…; Edit ▸ Find in This
   PDF… (⌘F) and Highlight Selection / Highlighter (⌃⌘H). These replace the standard text-editing
   Find items. `AppDelegate` quits on last window close and handles files dropped on the Dock icon.
   Menu commands reach the window by bumping counters on `Library` (`findRequest`,
   `highlightRequest`) that `ContentView` watches with `.onChange`.
2. **Main window**: `ContentView`: `NavigationSplitView`.
   - Sidebar: `scopeBar` (Search in picker + ••• menu), results `List` of `HitRow`s, `statusBar`.
   - Detail: optional `findBar` + `pdfArea` (the PDF view with overlays for "Select a PDF" /
     "file moved"), plus a toolbar with: ‹ match counter › (only while there are matches), Copy Citation (a plain
     menu: `[@key]`, `[[@key]]` via `CiteStyle.obsidianLink`, `\cite{key}`, key), Open in Obsidian (`openPaperNote`;
     `ensurePaperNote` creates the note if needed), Notes (column toggle), ••• (Zoom to Fit, Open in Preview,
     Show in Finder). A README link in the status bar (and Help ▸ PDF Search README, ⌘?) opens `ReadmeCard`, a plain-English
     one-page workflow, as a sheet. The notes column is resized with `ColumnHandle`
     (width in `@AppStorage("marginWidth")`); the PDF pane has 6 pt leading padding so PDFView doesn't fight the
     sidebar divider's resize cursor.
   - Find state: `showFind`, `findText`, `findFocused`. `activeTerms` = find text when the bar has
     text, else the main search terms. `.task(id: findText)` debounces find typing (150 ms).
   - Drag-and-drop: `.onDrop(of: [.fileURL])` on the whole window.
3. **PDF viewer**: `HighlightLevel` (two kinds of highlight: `.interesting` yellow, `.essential`
   red-pink; `HighlightLevel.of(annotation)` reads the level from the colour: yellow hue → Interesting, any
   other colour → Essential, sticky notes → none) and
   `HighlightingPDFView` (a `PDFView` subclass whose `menu(for:)` adds "Highlight" / "Remove
   Highlight"). `PDFKitView` wraps the single long-lived view owned by `Viewer`.
   - `Viewer.show(path:terms:page:wholeWords:)` first saves pending highlights (`flushSave`),
     then loads a **fresh** `PDFDocument` on a background queue, runs `findString` per term
     (case/diacritic-insensitive), optionally drops mid-word hits (`startsAtWord`, used for the
     main search but not ⌘F), sorts by page/position, colours them orange, and on the main thread
     sets the document, `highlightedSelections`, zoom, and jumps to the first hit. A generation
     counter (`gen`) discards stale loads.
   - **Zoom**: `autoScales` is off. New PDFs fit the window (`scaleFactorForSizeToFit`); a zoom
     the user makes (seen via `PDFViewScaleChanged` while `settingScale` is false) is kept in
     `userScale`. Window resizes re-fit only while `userScale == nil`. `zoomToFit()` clears it.
     (Pinch-zoom used to snap back because `autoScales = true` re-fits on every layout.)
   - **Highlights**: `addHighlight(sel)` makes one `PDFAnnotation(.highlight)` per page with one
     quad per line (`selectionsByLine`), points relative to the annotation's bounds, Interesting
     (yellow), author = macOS full name. `setLevel(_:_:)` recolours one (the card's **Essential**
     checkbox, or right-click → Mark as …). The highlighter mode uses an `NSEvent` local
     monitor for `.leftMouseUp` inside the PDF view. `removeHighlight` removes the annotation.
     Both call `markUnsaved()` → `flushSave()` after 0.8 s, which writes the document to a hidden
     temp file `.<name>.pdfsearch-saving` in the same folder and swaps it in with
     `FileManager.replaceItemAt`. `flushSave` also runs before loading another PDF and on
     `willTerminate`. Failures show an alert (read-only / locked / encrypted).
     Saving changes the file's modification date, so the next rescan re-reads its text (harmless).
4. **Library**: the model (`ObservableObject`, singleton `Library.shared`): query, results,
   terms, scope, folders, counts, indexing progress, menu request counters. Owns two SQLite
   connections: `writer` (only on serial `writeQ`) and `reader` (only on `readQ`).
   - `add(urls)` expands folders (`findPDFs`, skipping hidden files and packages), records added
     folders, then calls `index(...)`.
   - `refresh()` removes entries for deleted files (only if the file's parent folder still exists,
     so an unplugged drive isn't wiped), rescans added folders, then calls `index(...)`.
   - `index(urls)` skips unchanged files (same mtime + size), extracts text in parallel
     (`OperationQueue`, cores − 2 workers, PDFKit `page.string`), writes each file in its own
     transaction under a lock, and publishes progress (and refreshes results every 100 files).
   - `runSearchNow()` calls `parse(query)` then `reader.search(all:scope:)` or
     `reader.allFiles(scope:)`, plus `count(scope:)`. A generation counter (`searchGen`) drops stale results.
   - `parse(q)`: each word is a term `"word"*`, and each `#tag` or `"quoted phrase"` (exact, no prefix) is a term of
     its own. It returns them as `parts`, joined with spaces as `fts` (= AND in one row, used for notes), and the plain
     terms for marking hits in the PDF. `DB.search(all:scope:)` wants every part somewhere in the PDF: it
     intersects each part's files, then shows pages matching any part (`p1 OR p2`). FTS rows are pages, so a plain AND
     would mean "on the same page".
   - `renameFolder`, `removeFolder`, `remove` (exclude files), `confirmClear`, `choose` (open panel).
5. **Bibliography**: `BibEntry`, `BibIndex` (lookup by PDF path or by file name = key), `BibParser`
   (byte-level BibTeX parser with light LaTeX decoding), `CiteKey` (the key rule; mirrored in
   `tools/bibtools.py`), `BibWriter` (formatting, escaping `& % # _`, appending to `library.bib`).
   Organisation authors are written in double braces (`author = {{National Science Foundation}}`);
   `BibEntry.organisations` keeps them whole in `shortCite` ("National Science Foundation (2022)").
   `Library.reloadBib()` re-reads `library.bib` plus reference `.bib` files whenever one changes
   (checked on launch, after indexing and whenever the app comes to the front), then
   `applyBibToIndex` rewrites each file's page-0 row with title/authors/year/key so they're searchable.
   Results get their `entry`; library entries without an indexed PDF are added as `Hit`s with
   negative ids and shown as an `EntryCard`. `cite()` copies `[@key]` / `\cite{key}`;
   `ensureInLibrary()` copies a reference entry into `library.bib` with a new key first.
6. **Marginalia**: `MarginNote`, `Marginalia` (collect markup annotations in reading order, recover the
   quoted text from quad points, build and update `@key.md`), `MarginColumn` / `MarginRow` (the
   notes column, `NoteCard`s with an always-editable note box and a Remove button). H (handled in
   `HighlightingPDFView.keyDown`), the "Highlight selected text" button or ⌃⌘H →
   `Viewer.highlightAndComment()` → `focusNoteID` puts the cursor in the new card's note box;
   `updateComment` writes `annotation.contents` as you type and saves 1.5 s after you stop.
   Clicking a highlight in the PDF (a local `leftMouseUp` monitor) focuses its card. After each save, `Library.afterSave()`
   re-indexes the file (notes are appended to their page's text, so they're searchable) and
   rewrites only the block between `<!-- marginalia:start -->` and `<!-- marginalia:end -->` in the
   note (`## Summary`, then `## Essential` and `## Interesting`, or just `## Marginalia` when nothing is
   Essential; each in page order); everything outside it is the user's. Links in notes are `pdfsearch://open?file=…&page=N`,
   handled by `Library.handle(_:)` (from `.onOpenURL` and the app delegate) → `linkRequest`.
7. **Projects** are left to the notes app (collections were removed in 2.7): a project note holds `[[@key]]`
   links, and *Copy Citation ▸ [[@key]]* copies one (creating the paper note first, so the link resolves).
8. **Adding papers**: `EntryKind`, `Lookup` (DOI / arXiv / ISBN detection; `doi.org` content negotiation
   for CSL-JSON, used for Crossref, DataCite/Zenodo and arXiv `10.48550/arXiv.<id>` DOIs; Crossref
   `query.bibliographic` title search; Open Library `api/books?jscmd=data` then Google Books for ISBNs;
   `scan()` reads the first pages for identifiers and a title), `AddPaperModel` (card state; its async
   methods are `@MainActor`), `AddPaperView` (the sheet). `Library.requestAdd/nextAdd` queue cards,
   `handleDropped` routes drops (folders → index; PDFs with an entry → index; new PDFs → cards, or a
   choice when there are more than three), `addToLibrary` moves/copies to `Library/<key>.pdf`, appends to
   library.bib, refreshes and opens the paper.
9. **Paper summary**: "About this paper" (`SummaryBox`) is stored as a page-1 Text annotation whose
   contents start with `Summary` (`Marginalia.isSummary/summary/summaryAnnotation`); excluded from the
   highlight cards, indexed for search, and written as `## Summary` at the top of the note's managed block.
10. **Settings**: `SettingsView` (⌘,) edits the `Paths` defaults.
11. **My Notes** (Search in ▸ My Notes, ⇧⌘F): searches only the user's own material.
    `Library.extract` returns each PDF's highlights/notes and summary as `IndexedNote`s, stored by
    `DB.store` in the `notes` table. `OwnNotes.parse` takes the user's writing in a paper note
    (everything after the managed block, or the whole body if there is none; one row per paragraph;
    lone headings skipped). `Library.syncOwnNotes()` re-reads changed `.md` files after a rescan, when the
    app comes to the front and when the notes folder changes (and does nothing if the folder is missing).
    The scope is the sentinel `Library.myNotesScope`: an empty query lists annotated papers
    (`notedPapers`), a query gives one `Hit` per note (`noteHits`, `Hit.note: NoteInfo`). Normal searches run
    `attachNotes`, which sets `Hit.noteSnippet` and `noteCount` and appends papers matching only in notes.
    Selecting a note calls `Viewer.show(..., note: NoteTarget)`, which goes to the annotation and sets
    `spotlightNoteID` (outlines and scrolls to the card without taking keyboard focus, unlike
    `focusNoteID`). Right-click: *Copy Quote with Citation* (`“…” [@key, p. N]`), *Open Paper Note*
    (`Marginalia.openNote`: `obsidian://open?path=` when the file is inside a folder containing
    `.obsidian`, else the default app).
12. **Result pictures**: `Thumb` (36×48 pt, at the left of each `HitRow`) asks `Thumbnails.shared`, which
    renders page 1 with `PDFPage.thumbnail` onto white (160 px long side, JPEG) on a 3-wide `OperationQueue`
    and caches it in memory (`NSCache`) and in `~/Library/Caches/PDF Search/Thumbnails` (key = path + mtime +
    size, FNV-1a file names). Entries without a PDF get an Open Library cover by ISBN
    (`covers.openlibrary.org/b/isbn/<isbn>-M.jpg?default=false`; a 404 is remembered, being offline isn't)
    or a symbol.
13. **Recently Edited** (Search in ▸ Recently Edited, ⇧⌘E; sentinel scope `Library.recentScope`): papers whose
    highlights/notes changed, newest first, labelled by `Library.when(_:)`. The time is
    `max(files.edited, edits.time)`: `files.edited` is the newest annotation `modificationDate` found when indexing
    (so edits made on another Mac count after a rescan), and `edits(path, time)` is written by `Library.afterSave`
    on every save (so removing a highlight counts too). Opening a PDF doesn't count.
14. **Highlight outline**: clicking a `NoteCard` calls `Viewer.reveal`, which scrolls only if the highlight is off screen,
    sets `spotlightNoteID` (card outline) and calls `flash(_:)`: a thin dark border view added to `pdfView.documentView`
    that fades in (0.15 s), holds and fades out (0.3 s). Nothing is written to the PDF.
15. **#Tags**: `Marginalia.tags(in:)` / `hasTag` follow Obsidian's tag rules. Note cards show `TagChip`s (`FlowLayout`);
    a chip runs `Library.showTag` (My Notes, query `#tag`). `noteHits(…, tags:)` keeps only notes really carrying the tag
    (FTS drops the `#`). Obsidian indexes the same tags in the mirrored paper notes, with no extra files.
16. **Obsidian vaults**: `ObsidianVaults.list()` reads Obsidian's `~/Library/Application Support/obsidian/obsidian.json`.
    Settings ▸ Obsidian vault and the one-time first-launch offer (`Library.offerVaultIfNeeded`, only when no notes folder
    is set and there's no `~/Obsidian Vault`) call `Library.useVault`: notes → `<vault>/Literature`,
    library.bib → `<vault>/library.bib` (an existing one is copied in).
17. **SQLite**: thin wrappers `DB` and `Stmt` over the system `libsqlite3` C API.

18. **Book pages from photos** (`// MARK: - Book pages from photos`). `BookPages` and `BookMarks` are the rules, free of Apple frameworks so they can be unit-tested anywhere. `BookPhotos` does the Apple part, all on the Mac: `VNDetectDocumentSegmentationRequest` + `CIPerspectiveCorrection` (crop), `VNRecognizeTextRequest` (OCR, trying other rotations if little text is found), EAN-13 barcodes, `CIDocumentEnhancer` (white paper, for the stored page only; marks are read from the photo as taken).
    - **Flow:** `Library.checkPhotoInbox` looks in `Papers/Book Photos` on launch, on activation and every 10 s, taking a file once its size stops changing. `addPhotos` → `importPhotos` → `BookPages.groups` (a new ISBN starts a new book) → `identify` (ISBN against library.bib, then `Lookup.book`, then running heads) → `fileBook`. Then photos move to `Done/<key>` or `Not Filed/<key|ISBN n|Unknown book date>`.
    - **Text layer:** each OCR word is drawn, sized to fit its box, under the opaque picture. Stretching text with the text matrix instead splits words into spaced letters.
    - **Page numbers:** `PageLabels` keeps a hidden 1-point Square annotation per page, contents `PDFSearch page: 177` or, on photo pages, `PDFSearch photo page: 177`. It stays with its page and survives saves, and Square isn't a markup type, so the notes code ignores it. Read order: marker, the PDF's own label, position. Also `cover`, `front`, `back` (rank 1 000 000, so last) and `?` (never a guessed number). File ▸ Set Printed Page Number… sets them.
    - **Marks:** a yellow streak's rows pick the lines; pen strokes (long level runs darker than their surroundings) under words pick where the passage starts and ends. The first line needs two underlined words. Underlines with no yellow are ignored. Passages become Interesting highlights.
    - **Key terms:** `BookMarks.keyTerms` finds big pen parentheses on the whitened page: leaning dark strokes taller than 1.25 word heights that bow outward (left for "(", right for ")"). A pair on one line around up to 6 words makes a tag (`BookMarks.tag`), and `attach` puts it on its passage, or gives it a small highlight. Tuned on 36 Stiegler pages; a parenthesis spanning two lines isn't found, and a page photographed at a steep angle can give a wrong tag.
    - **Claude (optional):** `ClaudeReader` sends each page (the unwhitened JPEG) to the Messages API when the ant tool is signed in (`AntLogin`, 2.21.0) or a key is set in Settings; the key is in a 0600 file in Application Support, because the Keychain would ask again after each ad-hoc-signed build. `ClaudeReading` holds the prompt, reply parsing and `apply`, which replaces software guesses: passage text becomes `MarkedPassage.corrected` (stored as an edited quote), and Claude's terms and page number replace `keyTerms` and `printedNumber`. The hidden text layer stays Apple's. A failed page falls back to Apple's reading.
    - **Turning, straightening, style:** The `straightenPages` default (Settings, on unless turned off) skips `PageFlattener.fit` and `flatten`; cropping and whitening still run. `upright` works out which way up a page is from its ink, before any text recognition, because Vision reads sideways print almost as well as upright print: `BookPages.inkReading` levels eight strips of the page, then compares the ink just above and just below the lines of print, and `turnFromInk` picks the turn (2.10.20). `readingScore`/`bestTurn` remain as the fallback. `PageFlattener` fits a low-order polynomial from word positions (`fit`, with `believable` rejecting anything implausible), remaps the pixels (`flatten`), re-reads the page, divides by the bare paper (`whiten`, replacing `CIDocumentEnhancer`), and trims a neighbouring page only at a dark fold with print beyond it (`pageEdges`). `MarkingStyle` is the reader's habits, stored as `Marking Style.json` in the inbox folder; no file means nothing is looked for. `BookMarks` and `ClaudeReading.prompt` follow it.
    - **Claude decides the passages (2.10.21):** with a key, `ClaudeReading.prompt` asks for every marked passage, its exact words, its margin notes and the terms in parentheses. `ClaudeReading.locate` then finds those words among the Mac's word positions, allowing for misread words, so highlights cover only the quote; the words before a term tell one appearance from another. What software found is kept only when Claude finds no passages. Parentheses of more than 12 words become a highlight, not a tag. `ClaudeReader.read` tries five times, and failed pages get a second turn alone (2.10.22).
    - **Turn, kind and asked-for numbers (2.11):** every photo now goes to Claude, not only pages with 8+ lines. The reply adds `turn` (degrees clockwise to upright, normalised to 0/90/180/270 by `ClaudeReading.parse`) and `kind` (`cover`, `back`, `copyright`, `page`). In `importPhotos`, a page with a turn, or a cover, is remade by `BookPhotos.redo` from its unwhitened JPEG (`made` is the old inner `photo` of `read`); a turned page is read by Claude again, up to three rounds, until it says 0. A cover is cropped (`pageCrop`, then `coverCrop` = `VNDetectRectanglesRequest`), auto-adjusted (`autoAdjustmentFilters`, no red-eye), not straightened or whitened; `add` also stores any `cover` label from `PagePhoto.unwhitened`. `BookPages.labels(kinds:)` makes the first Claude cover `cover` wherever it is (later ones `front`), `back` → `back`, `copyright` → `front`; the old first-photo rule applies only without Claude. `add` returns the indices of new `?` pages; `importPhotos` ends with `askPageNumbers`, which sets `Library.pageQuestions` and shows `PageNumberSheet` (picture via `PDFPage.thumbnail`, Return = Set, Esc = Ask Me Later). Answers go to `numberPages` → `BookPhotos.number`, which finds each page at its old index or by its text (`PDFPage.string`), only while it's still a `?` photo page, then labels and moves it, and saves once per book. File ▸ Number Pages Without Numbers… asks again about the open book's `?` pages.
    - **Corrected quotes:** the Edit button stores text after `Edited quote: ` in the highlight's contents (`BookMarks.splitContents/joinContents`), so it's in the PDF, searchable and used in notes.
19. **Background details** (`Library.lookUpDetails`): a dropped folder, or more than three PDFs, runs `AddPaperModel` with no card. With no one checking, a result is kept only if most of its title's words appear in the PDF's first 8 pages (`BookPages.titleAppears`); ISBN results are trusted. Loose PDFs (not a folder) are indexed where they lie at once, then copied into `Papers/Library`; `addToLibrary` puts the original's path in `excluded` whenever it copies rather than moves, so only the Library copy is searched. `refresh` also runs `forgetFiledOriginals`: an indexed PDF outside every added folder whose byte-identical copy is in `Papers/Library` is excluded (this cleared the duplicates left by batches before 2.12.1).
20. **Highlight colours are solid.** PDFKit keeps a highlight's transparency only in its first save (`/ca` in the appearance; `/C` has no alpha), so a see-through colour looks different after a reload and resave. `HighlightLevel.nsColor` is the old colour mixed with white at alpha 1; `refreshColor` updates old highlights when a PDF is shown. A new highlight touching an old one extends it (`Marginalia.lineRects`, `BookMarks.mergeLines`). Add, remove and level changes go through the window's undo manager; `show()` clears those steps, because a load makes new page objects.
21. **Covers:** `Thumbnails.cover` tries each ISBN at Open Library, then Google Books, then a title and author search. Every @book uses it unless its first page is a cover photo. `Thumb` loads with `.task(id:)`, not `.onChange`: an onChange closure sees the old values, so a book's details arriving after the row was drawn were missed.
22. **Recently Added** (sentinel scope `Library.addedScope`): the `added(path, time)` table. It's separate because `store` replaces a file's row on every re-read. Index version 3 seeds it from file creation dates; new files get the time they arrive.
23. **Obsidian links** use `obsidian://open?vault=<folder name>&file=<path in vault>`; `open?path=` starts Obsidian but doesn't reliably go to the note.
24. **Web pages (Add Web Page…, ⌘L, 2.12):** the Add card with `web: true`. Pasting an address (or Look Up) runs `AddPaperModel.capture` → `WebCapture.capture`: an invisible off-screen `NSWindow` holds a `WKWebView` (non-persistent data store, Safari-like user agent) that loads the page; then `Readability.js` and `WebCapture.script` run in the `.defaultClient` content world (the page's own scripts can't see them). The script returns JSON: `citation_*`, Dublin Core, `og:`, JSON-LD and the Readability article. `WebPage.details` picks title, authors (`Last, First`), date/year, site, address (canonical only if on the same site; `utm_…` and `#…` dropped) and DOI. `WebPage.readerHTML` lays out the article; a second `WKWebView` with page JavaScript off loads it and prints it with `printOperation(with:)` + `runModal(for:)` (a WKWebView printed with `run()` comes out blank) to a PDF in the temp folder. If printing fails it falls back to `createPDF` (one long page). The PDF's Creator and Keywords are `WebCapture.creator`; `WebCapture.isCapture` checks them, and `PageLabels.label` then returns "", so notes, Copy Quote and the paper note cite `[@key]` with no page (the index stores ""; the My Notes badge says "web page"). The entry is `@online` with `organization` (site), `url` and `urldate`; with a `citation_doi`, the DOI's details are used instead. An address ending in `.pdf` is downloaded and read like a dropped PDF. `SELFTEST web page` runs the whole route on a made-up page (no internet).
25. **Bookmarks (2.13):** stored only in `Bookmarks.md`, at the root of the vault holding the notes folder (`Marginalia.vaultRoot`), or in the notes folder without a vault: one `- [[@key]] Author (Year) Title` line each. `Bookmarks.keys(in:)` takes the first `[[@key]]` on each line (alias or `#heading` ignored), so lines typed in Obsidian count. `Library.bookmarks` is reread at launch and on `didBecomeActive`. The key is the library key; a reference entry is added to library.bib first (`ensureInLibrary`); a PDF with no details goes by its file name, like its paper note. Bookmarking makes the paper note, so the link isn't dead. Search in ▸ Bookmarked (`Library.bookmarksScope`) filters `allFiles`/`search` to the bookmarked paths (`bookmarkedPapers`) and adds entries with no PDF. `HitRow` shows a filled bookmark, or the outline on hover; ⌘D toggles the open paper. `SELFTEST bookmarks` checks reading, adding and removing lines.
26. **Highlights keep to one column (2.13.1):** in some PDFs, scans especially, the hidden text runs wider than the print, so a left-column line overlaps the right column and PDFKit joins them into one line; a drag down one column then selected both. `HighlightingPDFView` notes where a drag starts; on mouse-up `ColumnGuard.cut` finds the page's columns from its ink (the page drawn at 1 px/pt in grey, dark pixels counted over a band at least 120 pt tall, gaps of 8 pt or more; `columns`), and if the drag started and ended in the same column it keeps only the text pieces that start in that column (`keep`, by word: a piece starts at a new line or where a word starts back over the one before it). Words are placed with `page.selection(for: range).bounds`, not `characterBounds(at:)`, which in the Ghazala scan was out of step with the page's text (2.13.1 cut mid-word because of it). The quote can't come from the hidden text either (its words sit right of the print, so a drag ending after "lesson." ended at "th", and a drop cap left "ey"): `ColumnGuard.printedText` draws the column between the drag's ends at 3× and reads it with Vision (`BookPhotos.recognise`), and `passage` takes the words from the drag's start to its end, joining a drop cap to its word. This also runs when nothing was cut but the hidden text runs 8 pt or more past the printed column. The selection is replaced, so you see what will be highlighted. `addHighlight` then stops each line at the column's edges and stores the quote in the highlight (`Edited quote:`), since reading text back from under the highlight would pick up the other column again. Drags that cross columns, shift-clicks and pages with one column are left alone. `SELFTEST columns` checks the pure parts; `SELFTEST columns ghazala` was removed in 2.13.4. On pages ScanText takes over (item 27) this route isn't used.
27. **Selecting on scanned pages whose hidden text is wrong (2.13.4–2.13.8):** item 26 only helped where two columns blended; in the Ghazala scan every line's hidden words run about 1.27× wider than the print, so selections, highlights and quotes were wrong everywhere. `ScanText` reads such a page itself. `mayBeScanned` (a picture of 1.5 million pixels or more in the page's resources, or almost no text) decides which pages are worth reading; `read` draws the page in grey at up to 3× (3000 px), reads it with Vision (`BookPhotos.recognise`), fits each word's box to its ink (`snap`), splits lines that jump a column gap, gathers lines into blocks and orders them column by column (`layout`), and finds a drop cap from the ink and reads it alone (`inkCaps`; a cap is one letter at least 1.6× as tall as the line it starts); each line is highlighted no taller than the step to the next line (`pitch`), so lines never overlap. It then checks up to 40 words of 5+ letters against `page.selection(for: wordBox)`: if fewer than 60% match (or the page has no text), `takeOver` is set. Pages are read in the background as they come into view (`prepare`, on a second copy of the PDF opened from its file) and kept per `PDFPage` (`NSMapTable`, weak keys); a drag on a page not read yet reads it then (about a second). On a taken-over page `HighlightingPDFView.mouseDown` runs its own drag loop: `ScanText.select` takes whole words from the one under the drag's start to the one under its end, in reading order, and the blue is drawn as `PassThroughView`s on the PDF's document view (re-placed on zoom). A click without a drag is handed back to PDFKit (links, clicking a highlight). H, the Highlight button, the right-click Highlight and ⌃⌘H go to `Viewer.addScanHighlight`: one box per printed line, the quote in `Edited quote:`; joined to an older highlight, the quote is re-read from the words under all its boxes (`ScanText.spans(under:)`). ⌘C copies the printed words. Pages whose hidden text is right, and ordinary PDFs, go through PDFKit as before. `SELFTEST scan ordinary page` checks a made-up text PDF is left alone. (The checks on a real scan were run on the developer's own file and aren't in the published code.)
28. **Note boxes (2.14.0):** the note and "About this paper" boxes are `NoteTextView`, an `NSTextView` in an `NSViewRepresentable` (SwiftUI's `TextEditor` can't colour text on macOS 13). `#tags` (`Marginalia.tagRanges`) and `[[@key]]` links are drawn in system blue (`recolor`, attributes only, so undo isn't touched). Typing `@` at the start of a word and a letter or more shows a list (an `NSPopover` with a table, under the @, so it stays on screen) of `Library.linkablePapers`: library.bib entries whose words start with what's typed, keys that start with it first, 12 at most, shown as `Author (Year) Title  @key`. Typing on narrows it; ↑ ↓ move (`doCommand(by:)`), Return, Tab or a click puts in `[[@key]]` (`pick`), Escape closes it. The link is plain text, so it goes to the paper note unchanged and Obsidian follows it to `Literature/@key.md`. Focus: the box takes the keyboard only when `focused` turns true (a new highlight's note), so a click elsewhere isn't undone. `SELFTEST note box` checks the @word and the blue ranges.
29. **Links panel (2.14.2):** the notes column has a Notes | Links switch. `LinksPanel` lists the `[[@key]]` links in this paper's notes and "About this paper" (`Marginalia.linkKeys`, read from the annotations as they are now), each opening the linked paper (`Library.openLinked`, the same route as a pdfsearch:// link) with a link back to the note; and the notes in other papers that link here (`Library.notesLinking`: an FTS match on the key in the search index, kept only where the note holds `[[@key]]`), each opening that paper at the note's page. Links in come from the index, so a note shows there once its PDF has been saved and indexed. `SELFTEST links` checks reading the keys.
30. **Search ranking (2.15.0):** `Library.parse` leaves out little words (`stopWords`: the, at, of, and…) unless quoted or nothing else was typed. `widen` adds near misses for rare words (in at most 2 entries' details; 5+ letters; one letter off, two for 9+ letters; same first letter; `nearMisses` over `detailWords`, the words of every entry's details): "Blaser" also searches "Blasser". What was typed is searched first and near-miss papers are added after (`found`). `DB.search` scores a paper by its best page plus a little for more matching pages (it used to add up every page, so long books won). `Library.rank` then orders: details (title, authors, key, year, journal) holding every term as typed; the same with a near miss; the typed words together as a phrase on a page (`togetherPhrase`, `DB.fileIDs`); details holding some terms; the rest. Papers whose details match but whose text doesn't are added with the badge "in details" (`detailHits`). Recently Added, Recently Edited and Bookmarked use the same order when you type (by date only when the box is empty). `SELFTEST search little words` checks the pure parts.
31. **Edit Details… (2.15.0):** right-click a paper in the list. `EditDetailsView` edits kind, authors, editors, title, year, where published (by kind), publisher, DOI and address. `BibWriter.edited` writes changed fields as typed (LaTeX-escaped) and unchanged ones exactly as they were; `BibWriter.replace` swaps just that entry in library.bib (found by key, braces counted, `\{` skipped) and refuses to write unless the file still reads back with the same number of entries. The key never changes. `SELFTEST edit details` checks a round trip.
32. **Writing (2.16.1, `// MARK: - Writing`):** a Reading | Writing switch at the top of the main window (a segmented `Picker` in the toolbar, `.principal`), bound to `Library.page` (`AppPage`, kept in user defaults as `page`). `ContentView.body` shows `reading` (the old split view) or `WritingView`; the `onChange` handlers and sheets stay on the outer `Group`, so they work on both sides, and `linkRequest` switches back to Reading. View ▸ Reading ⌘1, Writing ⌘2; File ▸ New Note ⌘N switches to Writing. (2.16.0 had a separate Writing window instead.) It works on plain `.md` files in `Paths.writing` (setting `writingFolder`; default `Writing` next to the Papers folder, so `/Volumes/Research/Writing` on the stick), subfolders included; nothing is imported and the Obsidian vault isn't read. `Writing` (singleton model): `reload` lists the notes newest first (and shows a file changed outside the app if nothing here is unsaved), `open`, `edited` → `flush` 1 s after typing stops (also on resign-active, quit, window close; `String.write(atomically:)`), `create`/`newNote` (title = file name via `WritingMarkup.fileName`, in the open note's folder), `rename` (case-only renames go through a temporary name; links elsewhere aren't changed), `trash` (`FileManager.trashItem`), search (every typed word at the start of a word, title or text, title matches first; folded text cached by path + date). The last open note is `writingOpen` in user defaults. `WritingMarkup` (pure, tested on Linux) finds headings, Pandoc citations (`[see @key, p. 97; @other]`, bare `@key`), `[[@key]]` and `[[Note]]` / `[[Note|alias]]` / `[[Note#heading]]`, counts words and spots `[[…` being typed. `WritingStyle.apply` restyles only the paragraphs edited (`NSTextStorageDelegate.didProcessEditing`): headings larger, #tags and citations blue, a key not in library.bib orange, and each link carries a `WritingStyle.link` attribute. `WritingTextView` (a `NoteNSTextView` subclass, which is no longer `final`) keeps a 680 pt column, and ⌘-click follows a link: a paper opens in the reading window (at the cited printed page, found with `PageLabels.label`), a note opens in Writing, or is made if there's none. `NoteNSTextView` gained `citeMode` (@ also after `[`, `;`, `-`; a choice goes in as `[@key]`, or `@key` inside brackets, via `WritingMarkup.citation`) and `noteTitles` (`[[` lists notes; `noteWord`); the note boxes in the reading window are unchanged. **Insert in Draft:** `DraftTarget.shared.title` (published apart from `Writing`, so cards don't redraw as you type) shows an Insert button on note cards and *Insert Quote in “…”* in the My Notes right-click menu; `Library.insertQuote` → `Writing.insert`, which types `“quote” [@key, p. N]` after the editor's cursor (undoable), or, with the window closed, into the file where the cursor was. `Library.quoteWithCitation` is the text Copy Quote with Citation already made. Find… (⌘F) opens the editor's find bar on the Writing side (`Writing.editorShown`); Undo/Redo go to the text view there. With Writing hidden the editor is gone, so Insert writes into the file. `SELFTEST writing` checks the pure parts and the @ / [[ triggers.
33. **Bold and italic (2.16.2):** Format ▸ Bold ⌘B / Italic ⌘I (only on the Writing side) → `WritingTextView.toggleMarkup` → `WritingMarkup.toggle`: wraps the selection (spaces at its ends left out) in `**` / `*`, or takes them off when they're just outside or at the ends of the selection (counting stars, so italic inside bold works); with no selection it puts in the pair with the cursor between. One undo step. `WritingMarkup.emphasis` finds `*italic*`, `_italic_`, `**bold**`, `__bold__` (no space just inside; `_` not inside a word, so cite keys and snake_case are left alone); `WritingStyle.apply` gives them the italic or bold version of the font there (`NSFontManager.convert(_:toHaveTrait:)`) and greys the stars. The file keeps the plain Markdown. `SELFTEST writing format`.
34. **Saving without freezing (2.16.3):** `PDFDocument.write` rewrites every page, so saving a highlight in a 294-page scanned book (42 MB, JPEG 2000 pictures) held the main thread ~15 s each time. Now `Viewer.save(wait:)`: `SavedMarks.snapshot` copies the marks (`ours`: the markup kinds plus Square page markers; `PDFAnnotation.copy()`, popup dropped) on the main thread; `SavedMarks.write` runs on the serial `Viewer.saveQ`, opens a fresh `PDFDocument` from the file, replaces those kinds on every page with the copies (links, form fields and other kinds stay as in the file), writes it beside the file, reads it back and checks each page holds the same marks (kind, level, number of line boxes, text), then swaps it in. If anything fails, `writeWhole` writes the window's PDF the old way. The autosave timer and `show` use `wait: false`; `flushSave()` (quit, photo filing, Open Paper Note, close) waits, so the file is current before anything else uses it. `show` of a PDF with a save still running waits for it off the main thread (`Viewer.pending`), so a reload never misses new marks. Adding, removing or moving pages (`askPageNumber` on photo books) sets `needsFullSave`. `SELFTEST quick save` checks a made-up two-page PDF.
35. **No more Obsidian (2.17.0):** citations everywhere are Pandoc's `[@key]` (`[@key, p. 97]`, `[see @a; @b]`, bare `@key`); the old `[[@key]]` is still read and shown, nowhere written. `NoteNSTextView.citeMode` is on for every box, so @ in a highlight's note puts in `[@key]` (`[@key]` or `@key` inside brackets, via `WritingMarkup.citation`). `Marginalia.linkKeys` (Links panel), `Library.notesLinking` (Linked from) and `NoteTextView.blueRanges` all go through `WritingMarkup.markup`. Writing has no note-to-note links: `[[…]]` that isn't `[[@key]]` is plain text, and the `[[` list, `Target.note`, `noteTitles` and `noteTrigger` are gone. Removed: Copy Citation ▸ `[[@key]]` (`CiteStyle.obsidianLink`), Open in Obsidian / Open Paper Note (button, ⌥⌘O, right-click), Write Notes for All Annotated PDFs, Open Bookmarks Note, Show Notes Folder, Settings ▸ Obsidian vault / paper-notes checkbox / Notes folder, the first-launch vault offer, `ObsidianVaults`, `useVault`, `obsidian://` links. Paper notes: `Paths.writeNotes` is false, so `Marginalia.mirror` and `ensurePaperNote` do nothing (their code is kept), and `syncOwnNotes` drops the paragraphs indexed from paper notes (My Notes no longer has kind `o` rows). `LeavingObsidian.run()` (first thing in `Library.init`, only with the Papers folder present): copies `library.bib` from a vault (the `libraryBib` setting, or `~/Obsidian Vault`) to `Papers/library.bib`, checks the bytes match, clears the setting and renames the old file `library.bib.moved-to-Papers`; on a Mac where that already happened it just clears the setting. `Bookmarks.md` at the vault root is rewritten into `Papers/Bookmarks.md` (`Bookmarks.converted`: `[[@key|x]]` → `[@key]`), checked for the same keys, and the old one renamed `Bookmarks.md.moved-to-Papers`. A flash says what moved. Items 7, 16, 23, 25 (location) and the paper-note parts of 6 and 11 describe the app before 2.17.
36. **References instead of bookmarks (2.18.0):** bookmarks are gone (the bookmark under each picture, ⌘D, Search in ▸ Bookmarked, `Bookmarks`, `Bookmarks.md`; item 25 describes the old way). A draft's citations are its reference list. `Writing.countReferences` (0.4 s after typing stops, at once on open, close, rename and outside changes) counts every paper link in the open note (`WritingMarkup.markup`: each key in `[@a; @b]`, bare `@key` and old `[[@key]]` count once per appearance) into `references` (`CitedPaper`: known keys first, then most cited, then first cited; keys not in library.bib last) and hands the counts to `Library.setCited`. `ReferencesColumn` (right of the editor, Toolbar ▸ References, `showReferences`) lists them as Author (Year) / title / n×; a click is `Writing.openPaper`. On the Reading side **Search in ▸ Cited in “title”** (`Library.citedScope`, ⇧⌘B, `citedPapers` = the old bookmark lookup fed from `cited`) lists those papers, most cited first, and typing searches just them. `ContentView.onAppear` reopens the last draft so this works before Writing is opened. **Outside changes:** if the open note's file changed on disk since it was read or saved (another app, the other Mac, a script) and there are unsaved edits, `flush` first keeps the disk version beside it as “<title> (changed outside PDF Search).md”, then saves. `SELFTEST writing references`.
37. **Reading stays where you left it (2.18.1):** going to Writing takes the PDF view out of the window. `Library.page`'s `didSet` (before the redraw) calls `Viewer.park()`, which keeps `pdfView.currentDestination` (page and place), the zoom and `userScale`, and sets `parked`: while parked (or out of a window) zoom and frame changes are not taken as the reader's (before, PDFKit's own scale change on leaving the window could be recorded as a user zoom). Back on Reading, `unpark()` puts zoom and place back (at 0.05 s and 0.3 s, after layout; only if the same document is still shown). `ContentView`'s `lib.terms` handler no longer reloads the PDF when the marked words are the same (`Viewer.shownTerms`), since a reload jumps to the first match.
38. **Paper and parking lot (2.19.0):** a draft is one plain `.md` file: the paper, then a marker line `WritingMarkup.parkingMarker` (`<!-- Parking lot: notes below this line are not part of the paper -->`, an HTML comment, so rendered Markdown doesn't show it), then the parking lot of loose notes. `WritingMarkup.parkingLine` finds the first line starting `<!-- parking lot` (any capitals); `split` gives (paper, lot) with the blank lines round the marker taken off (no marker: all paper); `join` puts them back as paper + blank line + marker + blank line + lot, and writes no marker while the lot is empty or only spaces, so plain notes stay plain. `Writing` keeps `text` (the file as it will be written), `paperText` and `lotText`; `load` splits on open and on outside changes, `edited(_:in:)` rejoins, `countWords` publishes `words` (paper), `lotWords` and `lotEmpty` (only when they change). Two `WritingEditor`s (`pane: WritingPane` `.paper` / `.lot`) register as `paperEditor` / `lotEditor`; `shownPaths[pane]` replaces `editorPath`, `lastSelections[pane]` replaces `lastSelection` (the parking lot opens at its end). `lastPane` is set when an editor becomes first responder (`NoteNSTextView.onFocus`), and `editor` (⌘B, ⌘I, ⌘F) is the last half written in. `insert` (Insert / Insert Quote in “…”) goes into that half (the paper if the parking lot is hidden), at its cursor, or into its text with the Writing side hidden; it returns the half, so the flash can say “the parking lot of …”. `PaperAndParkingLot` (Toolbar ▸ Parking Lot, `showParkingLot`): paper editor, a 26 pt bar with each half's word count (drag it: `DragGesture` in global coordinates, the paper's share of the height clamped 0.12–0.92, kept per note path in `writingSplits`, moved on rename), then the parking lot editor (smaller top inset; a placeholder while empty). With the parking lot hidden, the footer gives the paper's words and the hidden lot's. References: `Writing.citations` counts each half; papers cited only in the parking lot are `CitedPaper.toUse`, listed under **To Use · in the parking lot** in grey, with no n×; `setCited` gets them with count 0, so Search in ▸ Cited in… still lists them, last. The 2.19 install script quits PDF Search and puts the marker line in front of `## To Use` in `NIME 2026 Paper.md` (the 2.18 bookmarks), so that list became its parking lot. `SELFTEST parking lot`.
39. **Writing stays where you left it (2.19.1):** going to Reading takes the Writing side out of the window, so both editors are dismantled and made again on return; before, `show` then only scrolled the cursor into view. Now each `WritingEditor.Coordinator` watches its clip view (`postsBoundsChangedNotifications`, `scrolled`) and keeps the top of the view in `Writing.scrolls[path][pane]` (not while the text is being put in or a place restored, and only while in a window; moved on rename). `show` puts the whole selection back (not only its start) and, if there's a kept place, `restore` scrolls there at once, on the next turn of the run loop, at 0.05 s and at 0.3 s (after SwiftUI sizes the view and the text is laid out: `ensureLayout`), and gives the cursor back to the half last written in (`lastPane`). A note shown for the first time, or a half that got a quote by Insert while Writing was hidden (its kept place is dropped), scrolls to the cursor as before. The same keeps the place when the parking lot is hidden and shown again, and when switching notes.
40. **Block quotes, lists, curly quotes (2.20.0):** all plain Markdown in the file. `WritingMarkup.quotes` finds block quote lines (`^ {0,3}>[ \t]?`; `Quote.marker` = length of "> "), and `Markup.quotes` carries them; `WritingStyle.apply` gives each line `quoteParagraph` (set in `quoteIndent` 30 pt, wrapped lines lined up after the marker; the style goes on the line end too), greys the marker and marks the line with `WritingStyle.quote`, and `WritingTextView.drawBackground` draws a 3 pt grey bar beside those lines (`enumerateLineFragments`). Format ▸ **Block Quote** ⌘' → `WritingTextView.toggleQuote` → `WritingMarkup.toggleQuote`: the lines the selection touches get "> " (a paragraph's leading tabs dropped; lines already quoted left), or, if every line with text is quoted, lose it; one undo step. **Return** (`WritingTextView.insertNewline` → `WritingMarkup.continuation`) carries on "- ", "* ", "+ ", "N. " / "N) " (next number, same indent) and "> "; Return on an item or quote line holding only its marker (nothing after the cursor) takes the marker away; ⇧Return is a plain line break. **Curly quotes:** `isAutomaticQuoteSubstitutionEnabled` on the Writing editors and the note boxes (the Mac's own smart quotes, in the system's quote style). Format ▸ **Make Quotation Marks Curly** ⌥⌘' (`Writing.makeQuotesCurly` → `WritingTextView.makeQuotesCurly` → `WritingMarkup.curly`): straight " and ' in the selection, or the whole half being written in, become “ ” ‘ ’ (opening at a start, after a space, bracket, dash or slash; otherwise closing/apostrophe); same UTF-16 length, one undo step; the count is shown in the status line. **Writing font:** Format ▸ Writing Font (a `Picker` bound to `@AppStorage("writingFont")` in the App) → `Writing.fontChanged` (sets both editors' font, clears `shownPaths` so `show` restyles them, keeping their places). `WritingStyle.font(size:bold:)` (cached per choice, size, weight): `serif` = the system font's `.serif` design (New York; the default since 2.20, because San Francisco draws curly quotation marks as slanted ticks), `system` = San Francisco, otherwise `NSFontManager.font(withFamily:)` (Charter, Georgia, Iowan Old Style, Palatino); headings use the bold of the same face. Note boxes on the Reading side keep the system font. `SELFTEST markdown`, `SELFTEST writing font`.
41. **Covers kept the right way up; more choices when numbering pages (2.20.1):** a photographed cover (EXIF orientation 6, i.e. saved correctly) was turned 90° by `BookPhotos.upright`: the ink test (`BookPages.turnFromInk`) and the reading test take pictures and a short title for sideways print. Now `upright` first reads the small copy as saved; under `BookPhotos.littlePrint` (300) characters it keeps the phone's orientation (`applyOrientationProperty`) and reads it as is. Pages of print on their side still read well over 300 (Vision reads sideways text) and are turned as before. **Page-number window** (`PageNumberSheet`, answers are `PageAnswer`): Turn Left / Turn Right (preview via `BookPhotos.turned`, a CIImage orientation; saved as `PDFPage.rotation`, so the picture, its hidden text and marks turn together), **This Is the Cover** (label `cover`: no number, moved first), **Remove This Page** (taken out of the PDF; “About this paper” moves to the next page if it was on it; the photo stays in Book Photos ▸ Done), **Cancel** (Esc; answers already given are kept, the rest stay `?`), Skip (keeps a turn). `BookPhotos.number` takes `(index, text, label, turn, remove)`; an empty label only turns. A page made the cover this way keeps its whitened picture (covers filed as covers are cut out unwhitened only at import). **Claude refusals in words:** `ClaudeReader.explain` gives 401 (key not accepted: make a new key, paste it in Settings), 403, 400 out of credit, with Anthropic's own message; it goes into the batch message. `SELFTEST photo fixes`.
42. **Claude without an API key (2.21.0):** `AntLogin` gets a token from Anthropic's `ant` CLI (`ant auth login` once, in Terminal; it signs in through the Claude Console in the browser). `AntLogin.token()` runs `ant auth print-credentials --access-token` (ant renews the token when it is near expiry), with `ANTHROPIC_API_KEY`/`ANTHROPIC_AUTH_TOKEN` removed from its environment, and keeps the result five minutes. `ant` is looked for at `/opt/homebrew/bin`, `/usr/local/bin` and `~/go/bin`, because an app opened from the Finder doesn't get Terminal's PATH. `ClaudeReader.credential()` prefers the sign-in (`Authorization: Bearer …`) and falls back to the key (`x-api-key`); `ClaudeReader.available` (key, or ant installed and allowed) replaces `if let key` in `importPhotos`, and `read` no longer takes a key. A 401 on the first try with a sign-in forgets the token and asks ant again once. `explain(_:_:signedIn:)` words 401/403 for each. Settings: checkbox "Use my sign-in from Anthropic's ant tool" (`@AppStorage("claudeViaAnt")`, on by default) and a status line from `AntLogin.statusLine()` that says what to type in Terminal if ant is missing or not signed in.
43. **The publisher's cover in books from photos (2.22.0):** `Thumbnails.cover` takes `large:` (Open Library `-L`, by ISBN or `openLibrarySearch` id; Google `zoom=3` without `edge=curl`, kept only if wider than the `zoom=1` picture, since Google answers a missing size with a stand-in). `BookPhotos.coverFromInternet(isbns:book:in:again:)` makes the picture a page (`jpeg` at 0.92, `pageData` with no words), puts it first labelled `cover`, moves "About this paper" onto it (`keepSummaryOnFirstPage`) and removes a photographed cover that was first (not one with markup). A cover page with no words is taken to be from the internet already and kept unless `again`. It returns how far the old first page moved (1, or 0 when it replaced a cover), and `fileBook`'s nested `publisherCover` shifts `done.first` and `done.unnumbered` by that, so the page-number questions still point at the right pages. Runs after `place` for known and new books, when `@AppStorage("coverFromInternet")` is on (Settings, default on); the ISBNs and "title|author" come from `Library.coverQuery(fields)`. **File ▸ Get Cover from the Internet** (`Library.coverForOpenBook`) does it for the open book from photos, replacing whatever cover is first (`again: true`), queued behind `photoTask` like `numberPages`.

### Index schema

```sql
files(id INTEGER PRIMARY KEY, path TEXT UNIQUE, mtime REAL, size INTEGER,
      npages INTEGER,   -- -1 = couldn't open
      chars INTEGER)    -- total text length; < 50 shown as "no text"
folders(path TEXT PRIMARY KEY, name TEXT)   -- added folders; name = optional display name
excluded(path TEXT PRIMARY KEY)             -- files removed by hand; skipped on rescans
fts USING fts5(body, tokenize='unicode61 remove_diacritics 2')
notes USING fts5(quote, comment, kind UNINDEXED, page UNINDEXED, label UNINDEXED,
                 tokenize='unicode61 remove_diacritics 2')
      -- kind: h = highlight/note, s = "About this paper", o = a paragraph of a paper note (.md)
notefiles(id INTEGER PRIMARY KEY, path TEXT UNIQUE, mtime REAL, pdf TEXT, key TEXT)
edits(path TEXT PRIMARY KEY, time REAL)      -- saves of highlights/notes made in PDF Search
added(path TEXT PRIMARY KEY, time REAL)      -- when each file first arrived (Recently Added)
      -- files also has `edited REAL`: newest annotation date in the PDF
      -- paper notes whose own text is indexed; pdf = the note's `pdf:` line as written
```

Note kinds in `notes`: `e` Essential highlight, `h` other highlight or note, `s` summary, `o` paper-note paragraph
(My Notes lists `e` first). `notes` rowids: `fileID * 10000 + n` for a PDF's annotations (deleted with the file, as a range),
`-(notefileID * 10000 + n)` for paper-note paragraphs. `PRAGMA user_version` is the index version:
on upgrading to 2, `setup()` zeroes every `files.mtime` so the next rescan re-reads all PDFs and fills `notes`.

**Key trick:** FTS rows have `rowid = fileID * 100000 + page` (page 0 = the file name,
pages 1…n = text). The file and page come from the rowid, and deleting a file's text is a fast
rowid *range* delete. (Storing `file_id` as an UNINDEXED FTS column makes every delete a full
table scan, so avoid that.)

**Scopes** filter with a byte-wise path range: `files.path >= '<folder>/' AND files.path < '<folder>0'`
('0' is the character after '/'). This matches exactly "inside this folder" (not `storage2`)
with no LIKE escaping. A default display name of `Zotero/storage` is "Zotero".

**Ranking:** rows come back `ORDER BY bm25(fts)` (max 5000 page-hits). They're grouped per file
in Swift by summing bm25 scores, so PDFs with many matching pages rank higher. Snippets use
FTS5 `snippet()` with `\x02`/`\x03` markers, turned into a bold, tinted `AttributedString`.

There's no stemming (porter) on purpose: index matching (prefix) and PDF marking (substring via
PDFKit) need to agree, and stemming would match words that can't be marked.

## Known limitations

- Scanned PDFs without a text layer aren't searchable (OCR runs only on photos added as book pages). They show "no text".
- Book photos: handwriting is read by the same OCR, so margin notes are often wrong. Mixed books with no copyright page all land in one book. A full-book PDF isn't given highlights from photos yet.
- Search is AND-only. No OR/NOT/NEAR in the UI (FTS5 supports them; see ideas).
- New PDFs in an added folder are picked up on launch or ⌘R, not live.
- Password-protected PDFs are skipped ("can't read") and can't be highlighted.
- Very common words can produce thousands of marks; capped at ~5000 per document.
- Folder scopes are by path. If a folder is moved or renamed, remove it and add it again.
- Lookups need the internet; Crossref title matches can be the wrong paper, so the card always asks.
- Margin notes are listed in page order, not pinned next to their passage on screen.

## Ideas for extending (and where to put them)

- **Batch lookups**: run `Library.lookUpDetails` over PDFs already in the library that have no details.
- **OCR for scans**: in `Library.extract`, if a page's text is empty, render the page
  (`PDFPage.thumbnail(of:for:)`) and run Vision's `VNRecognizeTextRequest`.
- **Live updates**: watch added folders with FSEvents and call `index(...)` for changed paths.
- **OR / NOT / NEAR**: extend `Library.parse` to pass these through, and keep `terms` only for
  positive terms.
- **Sort / filter results**: by name, date, number of hits; by year.
- **Quick Look** (spacebar) on a result, **export results** as a list or a reading list in Markdown.
