# PDF Search: visual quick start

What PDF Search does, step by step. (To install it, see the [TL;DR in the README](README.md#tldr-get-it-running-in-5-minutes).)

---

## 1. Find anything in any PDF

![Searching across all PDFs: results on the left with thumbnails and highlighted snippets; the open PDF with every match marked in orange](docs/guide/01-search.jpg)

- **Type in the search box** (top left). Every PDF in your Papers folder is searched as you type. A PDF must contain **all your words**, anywhere in it (capitals don't matter): `accessible design`.
- For an **exact phrase**, use quotes: `"accessible instrument design"`.
- **Best match first:** papers whose title, authors or year match come first, then papers with your words side by side. Little words (the, at, of) are left out unless quoted. A name one letter off still finds the paper.
- **Wrong author or title?** Right-click the paper ▸ **Edit Details…**.
- **Results** show each paper's first page (a book shows its cover), title, author and year, its citation key (`@davanzo2020dimension`), and the matching text.
- **Click a result** to open it. Your search words are marked in **orange**. The arrows at the top (**‹ 1 of 109 ›**, or ⌘G) jump from match to match.
- **Search in** narrows the search: one folder, **My Notes** (only what you've written), **Recently Edited** (papers you've worked on) or **Recently Added**.

---

## 2. Highlight and write notes in the margin

![A PDF with pink Essential and yellow Interesting highlights; on the right, the Highlights & Notes column with a note card for each highlight](docs/guide/02-read-notes.jpg)

- **Select a passage and press H.** It turns **yellow** (Interesting), and a note card opens in the column on the right. Type your thought; it saves itself.
- **Tick ☐ Essential** on a card for the few passages that matter most. They turn **pink**.
- **Add to a highlight:** select text that touches it and press H. It grows, and keeps its note.
- **Changed your mind?** Click **Remove** on a card, then **⌘Z** to undo or **⇧⌘Z** to redo.
- **Click a card** to jump to its passage in the PDF (it's briefly outlined).
- **About this paper** (top of the column) is for notes on the whole paper.
- Add **#tags** to a note (e.g. `#improvisation`) to group ideas across papers. Click a tag to see every note with it. Tags turn blue as you type.
- Type **@** and a few letters of an author, title or key to cite another paper. ↑ ↓ choose, Return puts in `[@key]`. The **Links** tab (beside Notes) lists the papers this one cites and the notes elsewhere that cite it; click one to open it.
- Everything is saved **inside the PDF**, as standard PDF comments, so Preview and other apps see it too.

---

## 3. Search only what you've written

![Search in My Notes: each result is one of your notes, with Essential ones first and marked with a star; clicking one opens its page](docs/guide/03-my-notes.jpg)

- **Search in ▸ My Notes** (⇧⌘F) searches only your highlights, notes and summaries.
- Each result is **one note**: the passage, your comment, and its page. **Essential** notes come first (★).
- Click a result and the PDF opens at that passage.
- Right-click a note ▸ **Copy Quote with Citation** gives you `“the passage” [@key, p. 2]`, ready to paste into a draft.

---

## 4. Write your paper here

- Click **Writing** at the top of the window (⌘2). **Reading** (⌘1) takes you back to your papers.
- **⌘N** starts a note. Your notes are plain Markdown files in a `Writing` folder next to your Papers folder, listed newest first, with a search box. They save as you type.
- Type **@** and a few letters to cite a paper: `[@key]`. Add a page by hand: `[@key, p. 12]`. **⌘-click** a citation to open the paper at that page.
- While reading, the **Insert** button on a highlight's card puts `“the passage” [@key, p. 2]` into your draft, where the cursor was.
- The **References** column (right) lists the papers the draft cites, most cited first; click one to open it.
- **⌘B** bold, **⌘I** italic. The file keeps plain Markdown (`**bold**`, `*italic*`), ready for Pandoc.
- **The parking lot** under your paper holds loose notes and ideas while you write. Each half shows its word count; drag the bar between them to resize, or click **Parking Lot** in the toolbar to hide it. **Insert** puts a quote into whichever half you last wrote in. It's all one file, so move or delete the parking lot before exporting.
- **Format ▸ Block Quote** (⌘') sets a passage off as a quote. Return carries on a list (`- `, `1. `) or a quote, and an empty line ends it.
- Quotation marks come out curly as you type; **Format ▸ Make Quotation Marks Curly** (⌥⌘') fixes straight ones. **Format ▸ Writing Font** changes the font.
- Go to Reading and back and both halves are where you left them.
- **Preview** in the toolbar (⌘3) shows the paper beside you as it will print, in a conference template from `Writing/Templates` (one folder per template; a .zip dropped there is unpacked). It updates each time the paper saves. Write the title as the first heading, then headings called Abstract and Keywords; every other heading is a section, and `[@key]` citations make the reference list. The line under it gives the page count. Needs MacTeX or Tectonic (`brew install tectonic`).
- **Figures:** drag a picture into the paper; it's copied into the paper's Figures folder and placed as `![Caption](Figures/name.png)`. Right-click it for one or both columns, top or bottom of a page, a banner on page 1, a width, **Previous Page / Next Page**, or **Pin to Page** (`{page=4}`: printed on page 4 whatever else moves; `.bottom`, `.right`). If a figure can't go where it's asked, the line under Preview says why, in orange. Type `@fig:` to refer to a figure by its number.

---

## 5. Cite it

**Copy Citation** (toolbar) copies, then you paste:
- `[@key]`: a citation in any Markdown + Pandoc document
- `\cite{key}`: a citation in LaTeX or Overleaf

All of them use one plain bibliography file, `library.bib`.

**Web pages:** press **⌘L** (or **+ ▸ Add Web Page**) and paste the address. The article is saved as a clean PDF, like Safari's Reader, and the card shows the title, author, site and date it found. Check them and click **Add to Library**. A web page has no page numbers, so quotes from it are cited `[@key]`.

---

## 6. Add pages from a paper book

Photograph the pages you've marked, and they become part of your library. Nothing leaves your Mac except the book and cover lookup, unless you turn Claude on (below).

![A photographed book page in PDF Search: the yellow streak in the margin beside the underlined lines has become a highlight, with a note card on the right and the book's cover in the results](docs/guide/07-book-pages.jpg)

1. **Copy your photos** into the `Book Photos` folder inside your Papers folder (**File ▸ Open Book Photos Folder**).
2. **That's all.** PDF Search takes them within about 10 seconds if it's open, or when you next open it, and then shows you the book.

**The rules:**
- **A new book needs a photo of its copyright page.** That's how PDF Search finds the book, from its ISBN. Later batches usually don't need it, if the pages show the book's title at the top.
- **One book at a time.** To mix books, start each book's photos with its copyright page.

**What you get:**
- One searchable PDF for each book, with the pages in order, and new photos join it. Its first page is the publisher's cover, from Open Library or Google Books (turn this off in **Settings**; **File ▸ Get Cover from the Internet** gets one for the open book).
- Citations use the page numbers printed in the book. If a number can't be read, PDF Search shows you the page when the import ends and asks for it. Skip it and it's cited as `p. ?` until you number it with **File ▸ Number Pages Without Numbers…** (or **File ▸ Set Printed Page Number…** for the page on screen). In that window you can also turn a page left or right, call it the cover, or remove it.
- With Claude turned on, the cover goes first wherever it came in your photos, cut out and kept in its own colours, a back cover goes last, and every page is checked so that none ends up upside down or on its side.
- **A yellow streak in the margin** beside underlined lines becomes a highlight. Underlines with no yellow are left alone.
- **Big pen parentheses** around a word or phrase turn it into a #tag, like `#control-of-affects`. If it isn't inside a highlight, it gets a small highlight of its own. Tags are read from the page, so one can be wrong; edit the note to fix it.
- The text beside each highlight was read from the photo, so a word can be wrong. Select it to copy it, or click **Edit** on the card to correct it. Search and quotes use your correction.

**Want exact quotes?** Turn Claude on, and it reads each page for exact text, handwriting, parentheses and page numbers. No API key is needed: in Terminal, run `brew install anthropics/tap/ant`, then `ant auth login` once (it signs you in to the Claude Console in your browser). **Settings** shows whether the sign-in works. An API key pasted in **Settings** works too. Your photos are sent to Anthropic, and use is billed to your Console workspace or key. Without either, everything stays on your Mac.

**Pages are cleaned up for you.** Each page is turned the right way up, its bent lines straightened and its paper whitened. Nothing is redrawn, so your pen marks stay, and you can turn straightening off in **Settings**. To have your marks read, say how you mark books in **Settings**. With nothing chosen, photos become plain searchable pages.

**Where your photos go:** filed ones move to `Book Photos/Done`, and any it couldn't file move to `Book Photos/Not Filed`. Your originals are never deleted. To file those, add a photo of the copyright page and move them all back into `Book Photos`.

---

## 7. Forgot how it works?

<img src="docs/guide/04-readme.jpg" width="420" alt="The README card inside the app: numbered steps explaining the workflow">

Click **README** at the bottom of the results list (or **Help ▸ PDF Search README**, ⌘?) for this one-page reminder, inside the app.

---

**Adding papers:** drag a PDF onto the window. PDF Search finds its DOI, ISBN or title, fetches the citation details, shows them on a card to check, then files the PDF as `Papers/Library/<key>.pdf`.

**Adding lots of papers:** drag a folder, or more than three PDFs. The details are found in the background, with no cards, and a folder's PDFs stay where they are. Loose PDFs are copied into `Papers/Library` once their details are found, and from then on only that copy shows; your original isn't touched. If a PDF's details can't be confirmed, it stays searchable; right-click it ▸ **Look Up Citation Details…**

**What's new in your library?** **Search in ▸ Recently Added** (⇧⌘D) lists it, newest first.

**Papers for what you're writing:** every paper your draft cites with `[@key]` is in the **References** column beside it in Writing, most cited first. In Reading, **Search in ▸ Cited in “your draft”** (⇧⌘B) lists them.

More detail: the [README](README.md) and [Developer Notes](dist/Developer%20Notes.md).
