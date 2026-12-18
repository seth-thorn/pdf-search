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

A small, native Mac app for reading, citing and writing about research PDFs: full-text search across all of them, notes in the margins, a plain BibTeX bibliography, and a place to write your drafts. A lightweight alternative to DEVONthink and Zotero for people who want one simple tool.

<img src="dist/icon.png" width="96" align="right" alt="">

- **Add papers and books in one step.** Drop a PDF on the window: PDF Search finds its DOI (or arXiv ID, ISBN, or title), fetches the citation details from doi.org / Crossref / Open Library, shows them on a card to check, then files the PDF as `~/Papers/Library/<key>.pdf` and adds it to `library.bib`. Drop a folder or more than three PDFs and the details are found in the background, with no cards; a result is kept only if its title appears in the PDF. Books without a PDF: type the ISBN.
- **Add a web page.** **+ → Add Web Page** (⌘L) and paste its address. PDF Search opens the page out of sight, keeps just the article (with Mozilla's Readability, the code behind Firefox's Reader View), and saves it as a clean PDF with the citation details it finds on the page: title, author, site, date and the address. It's then filed, searched, highlighted and cited like any paper. A web page has no page numbers, so its quotes are cited `[@key]`, with no page. Pages behind a sign-in can't be reached this way: export them from your browser as a PDF and drag that in.
- **Book pages from photos.** Put photos of pages in `Papers/Book Photos`. PDF Search crops them, reads them with Apple's text recognition on your Mac, finds the book by the ISBN on its copyright page (or the title at the top of its pages), and builds one searchable PDF per book, in page order, cited by the printed page numbers. A yellow streak in the margin beside underlined lines becomes a highlight, and words you've put in big pen parentheses become #tags. Add one book at a time, or start each book's photos with its copyright page. The publisher's cover becomes the book's first page.
- **Search everything.** Every word of every PDF in your `~/Papers` folder, as you type, with snippets and page counts. Separate words must all be in the PDF, anywhere in it (`accessible design`); put an exact phrase in quotes (`"accessible design"`). Capitals and accents are ignored. The best match comes first: papers whose title, authors or year hold your words, then papers with your words side by side, then the rest. Little words (the, at, of…) are left out unless quoted, and a name one letter off still finds the paper (`Blaser` finds Blasser). Search one folder or all of them. To fix a paper's author, title or year, right-click it ▸ **Edit Details…**.
- **See them.** Each result shows a thumbnail of the PDF's first page; books show their real cover, from Open Library or Google Books.
- **Read.** Click a result and the PDF opens at the first match, with every match marked. ⌘G steps through them, and ⌘F finds within the open PDF.
- **Write in the margins.** Select a passage and press **H**. It's highlighted, and a note box opens in the notes column beside the PDF. Every highlight has a note box, which saves as you type. Tick **Essential** on the few passages that matter most (they turn red-pink; the rest stay yellow). Add **#tags** to notes to group ideas across papers: click a tag to see every note with it. Tags show in blue as you type. Type **@** and a few letters of an author, title or key to cite another paper: pick it from the list and a `[@key]` citation goes in. The **Links** tab beside Notes shows the papers this paper's notes cite, and the notes in other papers that cite this one. Clicking a note card briefly outlines its passage in the PDF. Each highlight has a clear Remove button. An **About this paper** box holds notes on the whole paper. Notes are saved *inside the PDF* as standard comments, so Preview, Acrobat and other apps see them too, and they're searchable.
- **Cite.** PDFs are matched to entries in a plain `library.bib`, so results show real titles and authors. **Copy Citation ▾** copies `[@cascone2000aesthetics]` (Markdown/Pandoc, ⇧⌘C) or `\cite{cascone2000aesthetics}` (LaTeX/Overleaf, ⌥⇧⌘C). Books you don't have as PDFs live in the same bibliography.
- **Printed page numbers.** Quotes, highlights and citations use the page numbers printed on the pages, not the PDF's own page count. PDF Search reads them from each page and uses them only when the pages agree; it checks every PDF once (with a list in `Papers/Page Numbers Report.md` and the originals kept in `Papers/.page-numbers-backup-…`) and each new one as it arrives. **File ▸ Set Printed Page Number…** fixes a page by hand, for example in a scan with no text.
- **Write here.** Click **Writing** at the top of the window (⌘2; **Reading** is ⌘1) for your notes and drafts: plain Markdown files in a `Writing` folder next to your Papers folder. Type **@** to cite a paper as `[@key]`; ⌘-click a citation to open the paper at the page cited. The **Insert** button on a highlight's card puts `“the passage” [@key, p. 12]` into your draft at the cursor. ⌘B and ⌘I for bold and italic (saved as Markdown `**…**` and `*…*`). Saves as you type, with a search box over your notes.
- **A parking lot under your paper.** Writing is split in two: the paper on top, and a parking lot of loose notes and ideas below, so you write while looking at them. Each half has its own word count; drag the bar between them, or hide the parking lot with **Parking Lot** in the toolbar. Both halves are one Markdown file, divided by an invisible comment line. Going to Reading and back leaves both where they were.
- **Block quotes, lists and curly quotes.** **Format ▸ Block Quote** (⌘') sets lines off as a quote; Return carries on a list or a quote and ends it on an empty line. Quotation marks you type come out curly; **Format ▸ Make Quotation Marks Curly** (⌥⌘') fixes straight ones already there. **Format ▸ Writing Font** picks the font (New York by default).
- **Search your own notes.** **Search in ▸ My Notes** (⇧⌘F) searches only what you've written: highlighted passages, your notes on them, and paper summaries. Each note is a result; click one to jump to it in the PDF, or right-click → *Copy Quote with Citation* for `“…” [@key, p. 12]`. Ordinary searches also show any of your notes that match.
- **Pick up where you left off.** **Search in ▸ Recently Edited** (⇧⌘E) lists the papers you've highlighted or written notes in, newest first. **Recently Added** (⇧⌘D) lists what's new in your library.
- **Back to what you were reading.** **Search in ▸ Recently Viewed** (⇧⌘R) lists the papers you've had open, newest first, and opens each at the page you left. **View ▸ Back** (⌘[) and **Forward** (⌘]) move between papers like a browser.
- **Your draft's references.** In Writing, the **References** column beside the draft lists every paper it cites with `[@key]`, most cited first, with how often; click one to open it. A key that isn't in `library.bib` shows in orange. Back in Reading, **Search in ▸ Cited in “your draft”** (⇧⌘B) lists those papers, and typing searches just them. Papers you mean to use can go under a `## To Use` heading at the end of the draft.
- **See the paper as it will print.** **Preview** in the Writing toolbar (⌘3) shows your paper beside you, typeset in a conference template (for example NIME or another ACM-style `acmart` template), and updates it each time the paper saves, keeping your place. Put a template's folder (or its .zip) in `Writing/Templates`. The first heading is the title, headings called Abstract and Keywords fill those parts, the other headings are sections, and `[@key]` citations become its references. It needs a typesetter: MacTeX if you have it, otherwise `brew install tectonic`. Pictures and tables aren't shown yet.
- **Papers with figures.** **File ▸ New Paper** (⌘N) makes a folder for each paper with a Figures folder in it. Drag a picture straight into the paper (from the Finder, a web page or a screenshot) and it's copied into Figures and placed with a caption; Preview typesets it as a figure.
- **Figures where you want them.** Right-click a picture (or type settings after it, Pandoc style) to put it across both columns, at the top or bottom of a page, in the text, or as a banner under the title on page 1 (`{.wide}`, `{.bottom}`, `{.banner}`, `{width=70%}`). **Pin to Page** (`{page=4}`, with `.bottom` or `.right` if wanted) prints it on that page whatever else moves; **Previous Page / Next Page** move it a page from where LaTeX put it. Its line stays where you wrote it. Figures are numbered in the order they print. Type `@fig:` in a sentence to refer to a figure: it prints as "Figure 6" and stays right when figures move.
- **Notes for your paper while reading.** ⌘4 opens the paper's parking lot under the PDF; ⌥⌘C (Cite This Page) adds `[@key, p. 66]` for the printed page you're on.
- **Keep a long version.** Right-click a paper ▸ Duplicate… (⇧⌘S) copies it, figures and all, before you cut.
- **Simple toolbar.** **Reading | Writing** in the middle; **Copy Citation**, **Notes** and **•••** while reading, plus ‹ › while searching. A **README** link under the results (or Help ▸ PDF Search README, ⌘?) explains the workflow on one page. Drag the dividers to resize the results and notes columns.
- **Big PDFs stay quick.** Highlights are saved in the background, so a 300-page book doesn't stop the window while it's written.

**Portable.** File paths in `library.bib` are relative to the Papers folder, so the whole library can move to another Mac or an external drive.

**Plain files, no other app needed.** Your papers, `library.bib` and your writing are ordinary PDF, BibTeX and Markdown files. (Before 2.17, PDF Search wrote a note per paper into an Obsidian vault; it no longer does, and on first start it moves `library.bib` out of a vault into the Papers folder.)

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
├── library.bib     ← your bibliography
└── …               ← any other folders of PDFs (conference proceedings, course readings…)
~/Writing/          ← your notes and drafts (Markdown), next to the Papers folder
└── Templates/      ← conference templates for Preview, one folder each (optional)
```

PDF Search indexes `~/Papers` automatically. Each folder inside it can be searched on its own with the "Search in" menu. You can also drag any other folder into the window.

**Citation keys** are last name + year + the first meaningful word of the title, all lowercase: `cascone2000aesthetics`, `collins2006handmade`. If two items would get the same key, the second gets a letter (`…b`).

**Adding papers:** drag a PDF onto the window (or **+ → Add Paper**, ⌘O), check the card, press **Add to Library**. Drag a whole folder and its PDFs stay where they are while their details are found in the background. **+ → Add Book or Chapter** (⇧⌘O) looks up an ISBN. Right-click a PDF without details → **Look Up Citation Details…**. To make a folder searchable without adding it to your bibliography: **+ → Add Folder to Search…**.

**More accurate reading (optional):** Claude can read each photographed page for exact quotes, handwriting, parentheses and page numbers. The easy way needs no API key: install Anthropic's `ant` tool and sign in once in Terminal (`brew install anthropics/tap/ant`, then `ant auth login`, which opens the Claude Console in your browser). Settings ▸ *Use my sign-in from Anthropic's ant tool* is on by default and shows whether the sign-in works. Or paste an API key in Settings instead. Your photos are sent to Anthropic, and use is billed to the Console workspace or key. With neither, everything stays on your Mac.

**Covers and page numbers:** with Claude, it looks at every photo, covers included: it says which way up each one is (a page it says is turned is turned and read again), and which is the front cover, the back cover and the copyright page. The front cover goes first wherever it came in the batch, cut out of the photo and kept in its own colours; the back cover goes last. When an import ends, any page whose number couldn't be read is shown to you with a box for its number; skip it and it waits for **File ▸ Number Pages Without Numbers…** The same window can turn a page left or right, mark it as the cover, or remove it.

**The publisher's cover:** a book from photos gets the publisher's cover from Open Library or Google Books as its first page, in place of a photographed cover. Turn it off in Settings, or get one later for the open book with **File ▸ Get Cover from the Internet**.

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
| ⌘1 / ⌘2 | Reading / Writing |
| ⌘3 | the Preview beside your paper in Writing (on or off) |
| ⌘4 | the parking lot (under the paper in Writing, under the PDF in Reading) |
| ⌥⌘C | Cite This Page: `[@key, p. N]` into the parking lot |
| ⇧⌘S | Duplicate Paper… |
| ⌘N | a new note in Writing |
| ⌘B / ⌘I | bold / italic in Writing |
| ⌘' | block quote in Writing (on or off) |
| ⌥⌘' | make straight quotation marks curly |
| ⌘, | settings: papers folder, `library.bib` location, Writing folder |

More detail is in **[PDF Search Guide.pdf](dist/PDF%20Search%20Guide.pdf)**. To try it quickly, drag the `test-pdfs` folder in and search for `glitch`.

## Writing with it

- **Markdown + Pandoc:** write in **Writing** (or any editor), cite with `[@key]`, then export with `pandoc paper.md --citeproc --bibliography ~/Papers/library.bib -o paper.pdf` (or `.docx`). Add `--csl apa.csl` for a specific style. Pandoc exports the whole file, parking lot included, so move or delete the parking lot first.
- **LaTeX / Overleaf:** upload `library.bib` and cite with `\cite{key}`.
- **Preview in a template:** **Preview** (⌘3) typesets the paper in the template in `Writing/Templates` as you write, anonymous, as for a submission.
- **Quotes:** the **Insert** button on a highlight (or right-click a note ▸ *Copy Quote with Citation*) gives `“the passage” [@key, p. 12]`.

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
