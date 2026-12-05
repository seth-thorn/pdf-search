# PDF Search

## TL;DR: get it running in 5 minutes

You need a Mac (macOS 13 or newer). No GitHub account needed.

**1. Install Apple's free tools** (one time only)
- Open **Terminal** (press ⌘ Space, type `Terminal`, press Return).
- Paste this and press Return:
  ```
  xcode-select --install
  ```
- Click **Install** in the window that pops up. Wait until it's done (a few minutes).
  *If it says "already installed", that's fine. Go on.*

**2. Download PDF Search**
- On this page, click the green **Code** button → **Download ZIP**.
- Open your **Downloads** folder and double-click the ZIP to unzip it.
  *If you see a folder called `pdf-search-main` already, Safari unzipped it for you. Go on.*

**3. Build it**
- In Terminal, paste this and press Return:
  ```
  cd ~/Downloads/pdf-search-main && bash build.sh
  ```
- Wait for **Built: /Applications/PDF Search.app**.

**4. Use it**
- Open **PDF Search** from your Applications folder.
- Drag a folder of PDFs onto the window. Wait for indexing to finish.
- Type in the search box. Click a result to read it.
- Select text and press **H** to highlight it and write a note.

That's it. 🎉 **See what it does: the [visual quick start](GUIDE.md).** Everything else is below. ⬇️

---

A small, native Mac app for reading and citing research PDFs: full-text search across all of them, notes in the margins, and a plain BibTeX bibliography. A lightweight alternative to DEVONthink and Zotero for people who want one simple tool.

<img src="dist/icon.png" width="96" align="right" alt="">

- **Add papers and books in one step.** Drop a PDF on the window: PDF Search finds its DOI (or arXiv ID, ISBN, or title), fetches the citation details from doi.org / Crossref / Open Library, shows them on a card to check, then files the PDF as `~/Papers/Library/<key>.pdf` and adds it to `library.bib`. Drop a folder or more than three PDFs and the details are found in the background, with no cards; a result is kept only if its title appears in the PDF. Books without a PDF: type the ISBN.
- **Add a web page.** **+ → Add Web Page** (⌘L) and paste its address. PDF Search opens the page out of sight, keeps just the article (with Mozilla's Readability, the code behind Firefox's Reader View), and saves it as a clean PDF with the citation details it finds on the page: title, author, site, date and the address. It's then filed, searched, highlighted and cited like any paper. A web page has no page numbers, so its quotes are cited `[@key]`, with no page. Pages behind a sign-in can't be reached this way: export them from your browser as a PDF and drag that in.
- **Book pages from photos.** Put photos of pages in `Papers/Book Photos`. PDF Search crops them, reads them with Apple's text recognition on your Mac, finds the book by the ISBN on its copyright page (or the title at the top of its pages), and builds one searchable PDF per book, in page order, cited by the printed page numbers. A yellow streak in the margin beside underlined lines becomes a highlight, and words you've put in big pen parentheses become #tags. Add one book at a time, or start each book's photos with its copyright page.
- **Search everything.** Every word of every PDF in your `~/Papers` folder, as you type, with snippets and page counts. Separate words must all be in the PDF, anywhere in it (`accessible design`); put an exact phrase in quotes (`"accessible design"`). Capitals and accents are ignored. The best match comes first: papers whose title, authors or year hold your words, then papers with your words side by side, then the rest. Little words (the, at, of…) are left out unless quoted, and a name one letter off still finds the paper (`Blaser` finds Blasser). Search one folder or all of them. To fix a paper's author, title or year, right-click it ▸ **Edit Details…**.
- **See them.** Each result shows a thumbnail of the PDF's first page; books show their real cover, from Open Library or Google Books.
- **Read.** Click a result and the PDF opens at the first match, with every match marked. ⌘G steps through them, and ⌘F finds within the open PDF.
- **Write in the margins.** Select a passage and press **H**. It's highlighted, and a note box opens in the notes column beside the PDF. Every highlight has a note box, which saves as you type. Tick **Essential** on the few passages that matter most (they turn red-pink; the rest stay yellow). Add **#tags** to notes to group ideas across papers: click a tag to see every note with it (Obsidian sees the same tags). Tags show in blue as you type. Type **@** and a few letters of an author, title or key to link another paper: pick it from the list and a `[[@key]]` link goes in. The **Links** tab beside Notes shows the papers this paper's notes link to, and the notes in other papers that link here. Clicking a note card briefly outlines its passage in the PDF. Each highlight has a clear Remove button. An **About this paper** box holds notes on the whole paper. Notes are saved *inside the PDF* as standard comments, so Preview, Acrobat and other apps see them too, and they're searchable.
- **Cite.** PDFs are matched to entries in a plain `library.bib`, so results show real titles and authors. **Copy Citation ▾** copies `[@cascone2000aesthetics]` (Markdown/Pandoc, ⇧⌘C), `[[@cascone2000aesthetics]]` (a link to the paper's note in Obsidian) or `\cite{cascone2000aesthetics}` (LaTeX/Overleaf, ⌥⇧⌘C). Books you don't have as PDFs live in the same bibliography.
- **Projects live in your notes app.** For each thing you're writing, keep a note with `[[@key]]` links to its papers; in Obsidian, backlinks show which projects a paper belongs to.
- **Search your own notes.** **Search in ▸ My Notes** (⇧⌘F) searches only what you've written: highlighted passages, your notes on them, paper summaries, and your own writing in the paper notes. Each note is a result; click one to jump to it in the PDF, or right-click → *Copy Quote with Citation* for `“…” [@key, p. 12]`. Ordinary searches also show any of your notes that match.
- **Pick up where you left off.** **Search in ▸ Recently Edited** (⇧⌘E) lists the papers you've highlighted or written notes in, newest first. **Recently Added** (⇧⌘D) lists what's new in your library.
- **Bookmark the papers you're writing with.** Click the bookmark under a paper's picture (or press ⌘D while reading it). **Search in ▸ Bookmarked** (⇧⌘B) lists them, and typing searches just those. Bookmarks are kept as `[[@key]]` links in `Bookmarks.md` at the top of your Obsidian vault (or in the notes folder); click again, or delete the line there, to remove one.
- **Simple toolbar.** Just **Copy Citation**, **Open in Obsidian**, **Notes** and **•••**, plus ‹ › while searching. A **README** link under the results (or Help ▸ PDF Search README, ⌘?) explains the workflow on one page. Drag the dividers to resize the results and notes columns.
- **Notes that turn into writing.** For every PDF you annotate, PDF Search keeps a Markdown note (`@key.md`) with each quote (Essential passages first), a page-cited reference (`[@key, p. 12]`), a link back to that page, and your note. Write your own thoughts below; they're never overwritten.

**Portable.** File paths in `library.bib` and the notes are relative to the Papers folder, so the whole library can move to another Mac or an external drive.

### Using it with Obsidian (optional)

- **First launch:** if you use Obsidian, PDF Search offers to use your vault. Say yes, and it keeps a note for every paper you annotate in `<your vault>/Literature/@key.md` and puts `library.bib` in the vault. Later: **Settings (⌘,) ▸ Obsidian vault**.
- **In each paper note:** your highlights (Essential first), your notes, `[@key, p. 12]` citations, and **p. 12** links that open the PDF at that page in PDF Search. Write your own thoughts under `## Notes`; PDF Search never touches them.
- **Linking and tags:** **Open in Obsidian** (⌥⌘O) jumps to a paper's note. **Copy Citation ▸ [[@key]]** links a paper from any note (e.g. a project note). **#tags** in your highlight notes show up in Obsidian's Tags panel.
- **No Obsidian?** Everything still works: notes go to `~/Papers/Notes` and `library.bib` to `~/Papers`, as plain Markdown and BibTeX for any app.

It's one Swift file (SwiftUI + PDFKit + SQLite full-text search). The only other code is Mozilla's Readability.js (in `Readability/`, Apache 2.0), used unchanged for web pages. Requires macOS 13 or later.

## Build it

1. Install Apple's command line tools (once). In Terminal:
   ```
   xcode-select --install
   ```
2. Get the code: either `git clone https://github.com/seth-thorn/pdf-search.git`, or click **Code → Download ZIP** above and unzip it.
3. Build it. In Terminal, go into the folder and run the build script:
   ```
   cd pdf-search          # or: cd ~/Downloads/pdf-search-main
   bash build.sh
   ```
   The app is built into `/Applications/PDF Search.app` (or `~/Applications` if you can't write to `/Applications`). The build also prints a short self-test.

Because you build it yourself, macOS doesn't show the "unverified developer" warning.

## Set up your papers

```
~/Papers/
├── Library/        ← your own papers, ideally named by citation key (cascone2000aesthetics.pdf)
└── …               ← any other folders of PDFs (conference proceedings, course readings…)
```

PDF Search indexes `~/Papers` automatically. Each folder inside it can be searched on its own with the "Search in" menu. You can also drag any other folder into the window.

**Citation keys** are last name + year + the first meaningful word of the title, all lowercase: `cascone2000aesthetics`, `collins2006handmade`. If two items would get the same key, the second gets a letter (`…b`).

**Adding papers:** drag a PDF onto the window (or **+ → Add Paper**, ⌘O), check the card, press **Add to Library**. Drag a whole folder and its PDFs stay where they are while their details are found in the background. **+ → Add Book or Chapter** (⇧⌘O) looks up an ISBN. Right-click a PDF without details → **Look Up Citation Details…**. To make a folder searchable without adding it to your bibliography: **+ → Add Folder to Search…**.

**More accurate reading (optional):** add an Anthropic API key in Settings, and Claude reads each photographed page for exact quotes, handwriting, parentheses and page numbers. Your photos are sent to Anthropic, and use is billed to that key. With no key, everything stays on your Mac.

**Covers and page numbers (2.11):** with an API key, Claude looks at every photo, covers included: it says which way up each one is (a page it says is turned is turned and read again), and which is the front cover, the back cover and the copyright page. The front cover goes first wherever it came in the batch, cut out of the photo and kept in its own colours; the back cover goes last. When an import ends, any page whose number couldn't be read is shown to you with a box for its number; skip it and it waits for **File ▸ Number Pages Without Numbers…**

**Pages are cleaned up for you:** turned the right way up, straightened from their own lines of print, and whitened, all on your Mac. Straightening can be turned off in Settings. Which marks get read is your choice in Settings (kept in `Book Photos/Marking Style.json`); with nothing chosen, photos become plain searchable pages.

**Adding book pages:** copy photos into `Papers/Book Photos` (**File ▸ Open Book Photos Folder**). PDF Search takes them within about 10 seconds while it's open, or when it next opens. Filed photos move to `Book Photos/Done/<key>`; any it couldn't file move to `Book Photos/Not Filed`. Originals are never deleted. A new book needs a photo of its copyright page.

**Coming from Zotero?** [`tools/import_zotero.py`](tools/) copies your Zotero library into `~/Papers/Library` and writes `library.bib` with fresh keys. It also writes the highlights you made in Zotero's reader into the PDFs. Zotero itself is only read, never changed. See [tools/README.md](tools/README.md).

## Everyday use

| Keys | Action |
|---|---|
| type in the search box | search everything (or the folder chosen in "Search in") |
| ⌘F | find inside the open PDF |
| ⇧⌘F | search only your notes (My Notes) |
| ⇧⌘E | papers you've recently highlighted or annotated |
| ⇧⌘D | papers you've recently added |
| ⌘Z / ⇧⌘Z | undo / redo a highlight added, removed or marked Essential |
| ⌘G / ⇧⌘G | next / previous match |
| H | highlight the selected text (a note box opens beside it), also ⌃⌘H |
| ⇧⌘C / ⌥⇧⌘C | copy `[@key]` / `\cite{key}` for the open paper |
| ⌘O / ⇧⌘O | add a paper (PDF) / add a book or chapter (ISBN) |
| ⌘L | add a web page (paste its address) |
| ⌘R | rescan folders |
| ⌘0 | zoom to fit |
| ⌥⌘O | open the paper's Markdown note (in Obsidian if you use it; created if needed) |
| ⌘, | settings: papers folder, `library.bib` location, notes folder |

More detail is in **[PDF Search Guide.pdf](dist/PDF%20Search%20Guide.pdf)**. To try it quickly, drag the `test-pdfs` folder in and search for `glitch`.

## Writing with it

- **Markdown (Obsidian, iA Writer, any editor) + Pandoc:** cite with `[@key]`, then export with `pandoc paper.md --citeproc --bibliography ~/Papers/library.bib -o paper.pdf` (or `.docx`). Add `--csl apa.csl` for a specific style.
- **LaTeX / Overleaf:** upload `library.bib` and cite with `\cite{key}`.
- The `@key.md` paper notes already contain your quotes with page-cited references, ready to paste into a draft.

## Repository layout

| Path | What |
|---|---|
| `PDFSearch.swift` | the whole app |
| `Info.plist`, `AppIcon.icns` | app bundle metadata and icon |
| `build.sh`, `Build PDF Search.command` | build and install the app |
| `make-package.sh` | makes a shareable `.dmg` (universal app + guide + source) on your Desktop |
| `Readability/` | Mozilla Readability.js and its licence, copied into the app for Add Web Page |
| `tools/` | one-time Zotero import |
| `dist/` | the guide PDF, developer notes and read-me used by the `.dmg` |
| `test-pdfs/` | three tiny PDFs for testing |

How it works inside, and ideas for extending it: **[Developer Notes](dist/Developer%20Notes.md)**.

## Credits

Made by Seth Thorn, built with Claude. MIT licensed (see [LICENSE](LICENSE)).
