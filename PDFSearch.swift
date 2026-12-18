// PDF Search — drag in PDFs, search every word, see the hits highlighted.
// One file, no dependencies: SwiftUI + PDFKit + the SQLite that ships with macOS.

import SwiftUI
import AppKit
import PDFKit
import QuartzCore
import SQLite3
import UniformTypeIdentifiers
import Vision
import CoreImage
import CoreText
import ImageIO
import WebKit

// MARK: - App

@main
struct PDFSearchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var lib = Library.shared
    @AppStorage("writingFont") private var writingFont = "serif"
    @AppStorage("showPreview") private var showPreview = false
    @AppStorage("showParkingLot") private var showParkingLot = true
    @AppStorage("readingLot") private var readingLot = false

    init() {
        // `PDFSearch --selftest` checks the bibliography code and exits (run by build.sh)
        if CommandLine.arguments.contains("--selftest") { SelfTest.run(); exit(0) }
    }

    var body: some Scene {
        Window("PDF Search", id: "main") {
            ContentView()
                .environmentObject(lib)
                .frame(minWidth: 820, minHeight: 520)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Paper") {
                    lib.page = .writing
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Writing.shared.newNote() }
                }
                .keyboardShortcut("n")
                // 2.31: a copy of the open paper, figures and all (also: right-click a paper in the list ▸ Duplicate…)
                Button("Duplicate Paper…") {
                    if let p = Writing.shared.current { Writing.shared.duplicate(p) } else { NSSound.beep() }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Add Paper (PDF)…") { lib.choosePapers() }
                    .keyboardShortcut("o")
                Button("Add Book or Chapter…") { lib.requestAdd([nil]) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Add Web Page…") { lib.requestWebPage() }
                    .keyboardShortcut("l")
                Button("Add Book Pages from Photos…") { lib.choosePhotos() }
                Button("Add Folder to Search…") { lib.choose() }
                Divider()
                Button("Rescan Folders") { lib.refresh() }
                    .keyboardShortcut("r")
                Button("Set Printed Page Number…") { Viewer.current?.askPageNumber() }
                Button("Use Printed Page Numbers in All PDFs") { lib.numberAllPDFs(asked: true) }
                Button("Number Pages Without Numbers…") { lib.askUnnumbered() }
                Button("Get Cover from the Internet") { lib.coverForOpenBook() }
                Button("Open Book Photos Folder") { lib.openPhotoInbox() }
                Button("Clear Index…") { lib.confirmClear() }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    if let v = Viewer.current, !Writing.shared.editorShown, !Writing.typingInReading { v.undoLast() } else { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
                }
                    .keyboardShortcut("z")
                Button("Redo") {
                    if let v = Viewer.current, !Writing.shared.editorShown, !Writing.typingInReading { v.redoLast() } else { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button("PDF Search README") { lib.openReadme(writing: lib.page == .writing) }
                    .keyboardShortcut("?", modifiers: .command)
                Button("How to Write a Paper") { lib.openReadme(writing: true) }
            }
            CommandMenu("Format") {
                Button("Bold") { Writing.shared.editor?.toggleMarkup("**") }
                    .keyboardShortcut("b")
                    .disabled(lib.page != .writing && !lib.readingLotShown)
                Button("Italic") { Writing.shared.editor?.toggleMarkup("*") }
                    .keyboardShortcut("i")
                    .disabled(lib.page != .writing && !lib.readingLotShown)
                Divider()
                Button("Block Quote") { Writing.shared.editor?.toggleQuote() }
                    .keyboardShortcut("'")
                    .disabled(lib.page != .writing && !lib.readingLotShown)
                Button("Make Quotation Marks Curly") { Writing.shared.makeQuotesCurly() }
                    .keyboardShortcut("'", modifiers: [.command, .option])
                    .disabled(lib.page != .writing && !lib.readingLotShown)
                Divider()
                Picker("Writing Font", selection: Binding(get: { writingFont }, set: { f in
                    writingFont = f
                    Writing.shared.fontChanged()
                })) {
                    ForEach(WritingStyle.fontChoices, id: \.tag) { c in Text(c.name).tag(c.tag) }
                }
            }
            CommandGroup(before: .toolbar) {
                Button("Reading") { lib.page = .reading }
                    .keyboardShortcut("1")
                Button("Writing") { lib.page = .writing }
                    .keyboardShortcut("2")
                Button(showPreview && lib.page == .writing ? "Hide Preview" : "Show Preview") {
                    if lib.page != .writing { lib.page = .writing; showPreview = true } else { showPreview.toggle() }
                }
                    .keyboardShortcut("3")
                // 2.28: the parking lot, in Writing under the paper, in Reading under the PDF
                Button((lib.page == .writing ? showParkingLot : readingLot) ? "Hide Parking Lot" : "Show Parking Lot") {
                    if lib.page == .writing { showParkingLot.toggle() }
                    else if readingLot { readingLot = false }
                    else { readingLot = true; lib.focusLotRequest += 1 }
                }
                    .keyboardShortcut("4")
                Divider()
                Button("Zoom to Fit") { lib.zoomRequest += 1 }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
                // 2.25: like a web browser, between the papers you've read, at the page you were on
                Button("Back") { lib.goInHistory(back: true) }
                    .keyboardShortcut("[")
                    .disabled(!lib.canGoBack)
                Button("Forward") { lib.goInHistory(back: false) }
                    .keyboardShortcut("]")
                    .disabled(!lib.canGoForward)
                Divider()
            }
            CommandGroup(replacing: .textEditing) {
                Button("Find…") {
                    // 2.34: ⌘F itself is caught before the menus while writing (`Writing.watchFindKey`); this is the menu click
                    if lib.page == .writing { if !Writing.shared.showFind() { NSSound.beep() } } else { lib.findRequest += 1 }
                }
                    .keyboardShortcut("f")
                Button("Search My Notes") { lib.scope = Library.myNotesScope }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Show Recently Viewed") { lib.page = .reading; lib.showRecentlyViewed() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Show Recently Edited") { lib.scope = Library.recentScope }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Show Recently Added") { lib.scope = Library.addedScope }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Search Papers Cited in Your Draft") { lib.page = .reading; lib.scope = Library.citedScope }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                Button("Highlight Selection (or press H)") { lib.noteRequest += 1 }
                    .keyboardShortcut("h", modifiers: [.command, .control])
                Divider()
                Button("Copy Citation [@key]") { lib.citeRequest += 1 }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Copy LaTeX Citation \\cite{key}") { lib.citeTexRequest += 1 }
                    .keyboardShortcut("c", modifiers: [.command, .shift, .option])
                Button("Cite This Page in the Parking Lot") { lib.citeThisPage() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(lib.page != .reading)
            }
        }
        Settings {
            SettingsView().environmentObject(lib)
        }
        .windowResizability(.contentMinSize)
    }
}

/// PDF Search ▸ Settings (⌘,): where papers, library.bib and notes live.
struct SettingsView: View {
    @EnvironmentObject var lib: Library
    @State private var papers = Paths.papers
    @State private var bib = Paths.libraryBib
    @State private var writing = Paths.writing
    @AppStorage("straightenPages") private var straightenPages = true
    @AppStorage("coverFromInternet") private var coverFromInternet = true
    @State private var claudeKey = ClaudeReader.key ?? ""
    @AppStorage("claudeViaAnt") private var claudeViaAnt = true
    @State private var antStatus = ""
    @State private var style = MarkingStyle.load(from: Library.photoInbox)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                settingsRows
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 520, idealWidth: 640, maxWidth: .infinity,
               minHeight: 360, idealHeight: 800, maxHeight: .infinity)
        .background(ResizableWindow(size: NSSize(width: 640, height: 800)))
    }

    @ViewBuilder private var settingsRows: some View {
            row("Papers folder", papers, help: "Searched automatically. New papers go in its Library folder.") { path in
                set("papersFolder", path); papers = Paths.papers; lib.refresh()
            } reset: { set("papersFolder", nil); papers = Paths.papers; lib.refresh() }
            row("library.bib in", (bib as NSString).deletingLastPathComponent,
                help: "Your bibliography. Point Pandoc or Overleaf at this file.") { path in
                set("libraryBib", path + "/library.bib"); bib = Paths.libraryBib; lib.reloadBib(force: true)
            } reset: { set("libraryBib", nil); bib = Paths.libraryBib; lib.reloadBib(force: true) }
            row("Writing folder", writing, help: "Your notes and drafts (Writing, ⌘2): plain Markdown files. Next to your Papers folder unless you choose another.") { path in
                set("writingFolder", path); writing = Paths.writing; Writing.shared.folderChanged()
            } reset: { set("writingFolder", nil); writing = Paths.writing; Writing.shared.folderChanged() }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Claude API key").frame(width: 110, alignment: .leading)
                    SecureField("Paste your key here (optional)", text: $claudeKey)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: claudeKey) { k in ClaudeReader.setKey(k) }
                }
                Toggle("Use my sign-in from Anthropic's ant tool (no key needed)", isOn: $claudeViaAnt)
                    .toggleStyle(.checkbox)
                    .onChange(of: claudeViaAnt) { _ in
                        AntLogin.forget()
                        Task { antStatus = await AntLogin.statusLine() }
                    }
                if claudeViaAnt && !antStatus.isEmpty {
                    Text(antStatus)
                        .font(.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Optional. Claude gives higher-quality reading of book photos: exact quotes, handwriting, parentheses and page numbers. Sign in once with Anthropic's ant tool, or paste a Claude API key. Your photos are sent to Anthropic, and use is billed to your Claude Console account. With neither, everything still works using your Mac's own text recognition, and nothing leaves this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            .task { antStatus = await AntLogin.statusLine() }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Straighten pages in book photos", isOn: $straightenPages)
                    .toggleStyle(.checkbox)
                Text("Evens out bends and curved lines of print in new photos. Nothing is redrawn, so your marks stay. Books already made don't change.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Use the publisher's cover for books from photos", isOn: $coverFromInternet)
                    .toggleStyle(.checkbox)
                Text("When the book's ISBN is known, its cover is fetched from Open Library or Google Books and put in as page 1, in place of a photo of the cover. For a book already made: File ▸ Get Cover from the Internet.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("How you mark your books").font(.headline)
                Group {
                    Toggle("A yellow streak in the margin marks a passage", isOn: $style.marginStreaks)
                    Toggle("Pen underlines beside the streak pick out the exact words", isOn: $style.underlines)
                        .disabled(!style.marginStreaks)
                    Toggle("Big pen parentheses around a term make it a #tag", isOn: $style.parenthesisTags)
                    Toggle("I write in page numbers by hand", isOn: $style.handwrittenPageNumbers)
                }
                .toggleStyle(.checkbox)
                Text("Some pages have no printed number, such as the first page of a chapter, so citations need one from you. Write it at the top or bottom of the page (for example, p. 95 or pg. 95).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Any other habits (optional)").padding(.top, 4)
                Text("Only for what the boxes above don't cover, in your own words (for example, \u{201C}I circle names\u{201D} or \u{201C}a wavy line means I disagree\u{201D}). Claude reads this when it reads your pages.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("", text: $style.noteForClaude, axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(3...8)
                Text("For book photos. With everything off, photos become plain searchable pages. Kept in Book Photos/Marking Style.json, so it stays with your library.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            .onChange(of: style) { s in
                if FileManager.default.fileExists(atPath: Paths.papers) { s.save(to: Library.photoInbox) }
            }
    }

    private func set(_ key: String, _ value: String?) {
        if let v = value { UserDefaults.standard.set(v, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func row(_ label: String, _ path: String, help: String,
                     choose: @escaping (String) -> Void, reset: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).frame(width: 110, alignment: .leading)
                Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    panel.prompt = "Choose"
                    if panel.runModal() == .OK, let url = panel.url { choose(url.standardizedFileURL.path) }
                }
                .fixedSize()
                Button("Default") { reset() }
                    .fixedSize()
            }
            Text(help).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// SwiftUI gives the Settings window a fixed size. This lets it be resized,
/// and opens it big enough to show everything (or as tall as the screen allows).
struct ResizableWindow: NSViewRepresentable {
    let size: NSSize

    final class Probe: NSView {
        var wanted = NSSize.zero
        private var sized = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard let w = window else { return }
            w.styleMask.insert(.resizable)
            guard !sized, let screen = w.screen ?? NSScreen.main else { return }
            sized = true
            let room = screen.visibleFrame
            var f = w.frame
            let titleBar = f.height - w.contentLayoutRect.height
            let width = min(max(f.width, wanted.width), room.width)
            let height = min(max(f.height, wanted.height + titleBar), room.height)
            f.origin.y -= height - f.height     // the top edge stays where it is
            f.size = NSSize(width: width, height: height)
            if f.minY < room.minY { f.origin.y = room.minY }
            if f.maxX > room.maxX { f.origin.x = max(room.minX, room.maxX - f.width) }
            w.setFrame(f, display: true)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let p = Probe()
        p.wanted = size
        return p
    }

    func updateNSView(_ view: Probe, context: Context) {
        DispatchQueue.main.async { view.apply() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    // PDFs or folders dropped on the Dock icon
    func application(_ application: NSApplication, open urls: [URL]) { Library.shared.handle(urls) }
}

// MARK: - Main window

struct ContentView: View {
    @EnvironmentObject var lib: Library
    @StateObject private var viewer = Viewer()
    @State private var selection: Int?
    @State private var dropTargeted = false
    @State private var showFind = false
    @AppStorage("showMargin") private var showMargin = true
    @AppStorage("marginWidth") private var marginWidth: Double = 290
    /// 2.28: the parking lot under the PDF (⌘4), and the PDF's share of the height above it
    @AppStorage("readingLot") private var readingLot = false
    @AppStorage("readingLotSplit") private var readingLotSplit = 0.68
    @State private var showReadme = false
    /// the paper whose details are being edited (Edit Details…)
    @State private var editing: BibEntry?
    /// a library entry with no PDF (e.g. a book), shown as a card instead of a PDF
    @State private var entryOnly: BibEntry?
    @State private var findText = ""
    @FocusState private var findFocused: Bool

    /// ⌘F text, searched as one phrase, anywhere in a word (like Preview)
    var findTerms: [String] {
        let t = findText.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? [] : [t]
    }
    var findMode: Bool { showFind && !findTerms.isEmpty }
    var activeTerms: [String] { findMode ? findTerms : lib.terms }

    var body: some View {
        Group {
            if lib.page == .writing { WritingView() } else { reading }
        }
        .toolbar {
            // Reading | Writing: the two sides of the app, in this one window
            ToolbarItem(placement: .principal) {
                Picker("", selection: $lib.page) {
                    Text("Reading").tag(AppPage.reading)
                    Text("Writing").tag(AppPage.writing)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Reading: your papers (⌘1). Writing: your notes and drafts (⌘2).")
            }
        }
        .onChange(of: selection) { _ in showSelected() }
        .onChange(of: lib.terms) { _ in
            // only when the words really differ from what's marked (a reload would jump to the first match)
            if !findMode, let p = viewer.path, lib.terms != viewer.shownTerms { viewer.show(path: p, terms: lib.terms, page: 0) }
        }
        .onChange(of: lib.findRequest) { _ in openFind() }
        .onChange(of: lib.citeRequest) { _ in cite(.pandoc) }
        .onChange(of: lib.noteRequest) { _ in
            showMargin = true
            viewer.highlightAndComment(.interesting)
        }
        .onChange(of: viewer.focusNoteID) { id in if id != nil { showMargin = true } }
        .onChange(of: viewer.spotlightNoteID) { id in if id != nil { showMargin = true } }
        .onChange(of: lib.linkRequest) { req in
            guard let req = req else { return }
            lib.page = .reading
            entryOnly = nil
            viewer.show(path: req.path, terms: [], page: req.page)
        }
        .onOpenURL { url in lib.handle([url]) }
        .onAppear { Writing.shared.reopenLast() }
        .sheet(item: $lib.addRequest, onDismiss: { lib.nextAdd() }) { req in
            AddPaperView(file: req.file, web: req.web).environmentObject(lib)
        }
        .onChange(of: lib.citeTexRequest) { _ in cite(.latex) }
        // 2.34: in Writing, ⌘0 fits the preview again
        .onChange(of: lib.zoomRequest) { _ in if lib.page == .writing { PreviewPDFView.zoomToFit() } else { viewer.zoomToFit() } }
        .onChange(of: lib.readmeRequest) { _ in showReadme = true }
        .onChange(of: lib.historyRequest) { req in if let req = req { goInHistory(back: req.back) } }
        .sheet(isPresented: $showReadme) { ReadmeCard(writing: lib.readmeWriting) }
        .sheet(item: $editing) { e in EditDetailsView(entry: e) { editing = nil } }
        .sheet(item: $lib.pageQuestions) { batch in
            PageNumberSheet(batch: batch) { answers in
                lib.pageQuestions = nil
                lib.numberPages(answers)
            }
        }
        .task(id: findText) {
            guard showFind else { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let p = viewer.path else { return }
            viewer.show(path: p, terms: activeTerms, page: 0, wholeWords: !findMode)
        }
    }

    /// the Reading side: results on the left, the PDF and its notes on the right
    var reading: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 280, ideal: 360, max: 560)
        } detail: {
            detail
        }
        .searchable(text: $lib.query, placement: .sidebar, prompt: Text(searchPrompt))
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.accentColor, lineWidth: 4)
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
    }

    // Sidebar: results list + status line
    var searchPrompt: String {
        if inMyNotes { return "Search your notes" }
        if inViewed { return "Search papers you've looked at" }
        if inRecent { return "Search recently edited papers" }
        if inAdded { return "Search recently added papers" }
        if inCited { return "Search the papers your draft cites" }
        if let s = lib.scope, let f = lib.folders.first(where: { $0.path == s }) { return "Search \(f.name)" }
        return "Search everything"
    }
    var scopeFolder: Folder? { lib.scope.flatMap { s in lib.folders.first { $0.path == s } } }
    var inMyNotes: Bool { lib.scope == Library.myNotesScope }
    var inRecent: Bool { lib.scope == Library.recentScope }
    var inViewed: Bool { lib.scope == Library.viewedScope }
    var inAdded: Bool { lib.scope == Library.addedScope }
    var inCited: Bool { lib.scope == Library.citedScope }

    /// the entry behind the first selected result
    func entryFor(_ ids: Set<Int>) -> BibEntry? {
        guard let id = ids.first, let h = lib.results.first(where: { $0.id == id }) else { return nil }
        return h.entry ?? (h.path.isEmpty ? nil : lib.bib.entry(forPath: h.path))
    }

    var scopeBar: some View {
        HStack(spacing: 6) {
            Picker("Search in", selection: $lib.scope) {
                Text("Everything (\(lib.docCount))").tag(String?.none)
                Label("My Notes", systemImage: "highlighter").tag(Optional(Library.myNotesScope))
                Label("Recently Viewed", systemImage: "eye").tag(Optional(Library.viewedScope))
                Label("Recently Edited", systemImage: "clock").tag(Optional(Library.recentScope))
                Label("Recently Added", systemImage: "plus.circle").tag(Optional(Library.addedScope))
                Label(lib.citedTitle.map { "Cited in “\($0)” (\(lib.cited.count))" } ?? "Cited in your draft (open one in Writing)",
                      systemImage: "quote.bubble").tag(Optional(Library.citedScope))
                Divider()
                ForEach(lib.folders) { f in
                    Text(verbatim: String(repeating: "\u{2003}", count: f.depth) + "\(f.name)  (\(f.count))")
                        .tag(Optional(f.path))
                }
            }
            .pickerStyle(.menu)
            Menu {
                if let f = scopeFolder {
                    if f.isRoot { Button("Rename…") { lib.renameFolder(f.path) } }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) }
                    if f.isRoot {
                        Divider()
                        Button("Remove Folder from Index…") { lib.removeFolder(f.path) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(lib.scope == nil || inRecent || inAdded || inViewed)
            .help("Folder options")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    var sidebar: some View {
        VStack(spacing: 0) {
            if !lib.folders.isEmpty {
                scopeBar
                Divider()
            }
            if lib.docCount == 0 && lib.progress == nil {
                emptyState
            } else {
                ScrollViewReader { proxy in
                List(lib.results, selection: $selection) { hit in
                    HitRow(hit: hit)
                }
                .contextMenu(forSelectionType: Int.self) { ids in
                    if let h = hitFor(ids), let n = h.note, !n.quoteText.isEmpty {
                        Button("Copy Quote with Citation") {
                            lib.copyQuote(n.quoteText, pageLabel: n.pageLabel, entry: h.entry, path: h.path.isEmpty ? nil : h.path)
                        }
                        if let t = DraftTarget.shared.title {
                            Button("Insert Quote in “\(t)”") {
                                lib.insertQuote(n.quoteText, pageLabel: n.pageLabel, entry: h.entry, path: h.path.isEmpty ? nil : h.path)
                            }
                        }
                    }
                    Button("Copy Citation [@key]") { citeHit(ids, .pandoc) }
                    Button("Copy LaTeX Citation \\cite{key}") { citeHit(ids, .latex) }
                    Divider()
                    if let h = hitFor(ids), let e = h.entry, e.inLibrary {
                        Button("Edit Details…") { editing = e }
                    }
                    if let id = ids.first, let h = lib.results.first(where: { $0.id == id }), !h.path.isEmpty, h.entry == nil {
                        Button("Look Up Citation Details…") { lib.requestAdd([URL(fileURLWithPath: h.path)]) }
                    }
                    Button("Open in Preview") { openFiles(ids) }
                    Button("Show in Finder") { reveal(ids) }
                    if !inMyNotes {
                        Divider()
                        Button("Remove from Index") { lib.remove(Array(ids).filter { $0 > 0 }) }
                    }
                } primaryAction: { ids in
                    openFiles(ids)
                }
                .overlay {
                    if lib.results.isEmpty && !lib.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(inMyNotes ? "No notes match" : "No matches").foregroundStyle(.secondary)
                    } else if lib.results.isEmpty && inRecent {
                        Text("Nothing yet.\nPapers you highlight or write notes in\nappear here, newest first.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    } else if lib.results.isEmpty && inViewed {
                        Text("Nothing yet.\nPapers you open and read for a few seconds\nappear here, newest first.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    } else if lib.results.isEmpty && inAdded {
                        Text("Nothing yet.\nPapers and books you add\nappear here, newest first.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    } else if lib.results.isEmpty && inMyNotes {
                        Text("No notes yet.\nSelect text in a PDF and press H.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    } else if lib.results.isEmpty && inCited {
                        Text(lib.citedTitle == nil ? "No draft open.\nOpen one in Writing (⌘2)." : "Nothing cited yet.\nIn Writing, type @ to cite a paper.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                }
                // 2.22.1: new words → the new results start at the top (the old scroll place was kept)
                .onChange(of: lib.freshResults) { _ in
                    DispatchQueue.main.async {
                        if let first = lib.results.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
                }
                // 2.22.1: until the results for what's typed arrive, the list on screen is the old one: dim it and
                // don't let a click open a paper from the last search
                .opacity(lib.searching ? 0.4 : 1)
                .disabled(lib.searching)
            }
            Divider()
            statusBar
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Add Paper (PDF)…") { lib.choosePapers() }
                    Button("Add Book or Chapter…") { lib.requestAdd([nil]) }
                    Button("Add Web Page…") { lib.requestWebPage() }
                    Divider()
                    Button("Add Book Pages from Photos…") { lib.choosePhotos() }
                    Button("Add Folder to Search…") { lib.choose() }
                } label: { Label("Add", systemImage: "plus") }
                    .help("Add a paper, a book, a web page, or a folder to search (or drag a PDF into the window)")
            }
        }
    }

    var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop PDFs or folders here")
                .font(.title3.weight(.medium))
            Text("Everything inside gets indexed so you can\nsearch every word in every PDF.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Choose a Folder…") { lib.choose() }
                .padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var statusBar: some View {
        HStack(spacing: 8) {
            if let f = lib.flash {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(f).foregroundStyle(.primary).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            } else if let p = lib.progress {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                    .frame(width: 70)
                Text("Indexing \(p.done) of \(p.total)…")
            } else if let err = lib.errorMessage {
                Text(err).foregroundStyle(.red)
            } else if lib.searching {
                ProgressView().controlSize(.small)
                Text("Searching…")
            } else if inViewed {
                Text(lib.results.count == 1 ? "1 paper you've looked at" : "\(lib.results.count) papers you've looked at")
            } else if inAdded {
                Text(lib.results.count == 1 ? "1 paper recently added" : "\(lib.results.count) papers recently added")
            } else if inRecent {
                Text(lib.results.count == 1 ? "1 paper you've worked on" : "\(lib.results.count) papers you've worked on")
            } else if inMyNotes {
                if lib.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(lib.results.count == 1 ? "1 paper with notes" : "\(lib.results.count) papers with notes")
                } else {
                    Text(lib.results.count == 1 ? "1 note" : "\(lib.results.count) notes")
                }
            } else if lib.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("\(lib.results.count) items")
            } else {
                Text("\(lib.results.count) matches")
            }
            Spacer()
            Button("README") { lib.openReadme(writing: false) }
                .buttonStyle(.link)
                .font(.caption)
                .help("How PDF Search is meant to be used, in one page (also Help ▸ PDF Search README, ⌘?)")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    // Detail: the PDF itself
    var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in this PDF", text: $findText)
                .textFieldStyle(.roundedBorder)
                .focused($findFocused)
                .onSubmit { viewer.step(1) }
                .onExitCommand { closeFind() }
                .frame(maxWidth: 280)
            if findMode {
                Text(viewer.matchCount == 0 ? "No matches" : "\(viewer.matchIndex + 1) of \(viewer.matchCount)")
                    .monospacedDigit()
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button { viewer.step(-1) } label: { Image(systemName: "chevron.left") }
                .disabled(viewer.matchCount == 0)
                .help("Previous (⇧⌘G)")
            Button { viewer.step(1) } label: { Image(systemName: "chevron.right") }
                .disabled(viewer.matchCount == 0)
                .help("Next (Return or ⌘G)")
            Spacer()
            Button("Done") { closeFind() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    var detail: some View {
        VStack(spacing: 0) {
            if showFind {
                findBar
                Divider()
            }
            pdfArea
        }
    }

    var pdfArea: some View {
        HStack(spacing: 0) {
            if readingLot {
                GeometryReader { g in
                    let room = max(Double(g.size.height - ReadingLotBar.height), 1)
                    let top = CGFloat(max(120, min(room - 60, room * readingLotSplit)))
                    VStack(spacing: 0) {
                        pdfPane.frame(height: top)
                        ReadingLotBar(viewer: viewer, split: $readingLotSplit, room: room)
                        ReadingParkingLot(viewer: viewer)
                    }
                }
            } else {
                pdfPane
            }
            if showMargin && viewer.path != nil && entryOnly == nil {
                ColumnHandle(width: $marginWidth, range: 220...600)
                MarginColumn(viewer: viewer)
                    .frame(width: marginWidth)
            }
        }
    }

    var pdfPane: some View {
        PDFKitView(view: viewer.pdfView)
            .overlay {
                if let e = entryOnly {
                    EntryCard(entry: e, cite: { cite($0) })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                } else if viewer.path == nil {
                    Text(lib.docCount == 0 ? "" : "Select a PDF to see where your words appear")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                } else if viewer.missing {
                    VStack(spacing: 10) {
                        Text("This file has been moved or deleted.").foregroundStyle(.secondary)
                        Button("Rescan Folders") { lib.refresh() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            // a little space between the sidebar's edge and the PDF, so the PDF view doesn't
            // fight the column-resize cursor
            .padding(.leading, 6)
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationTitle(entryOnly?.shortCite ?? currentEntry?.shortCite ?? viewer.title)
            .toolbar {
                ToolbarItemGroup {
                    // match arrows: only while there are matches to step through
                    if viewer.matchCount > 0 {
                        Button { viewer.step(-1) } label: { Label("Previous Match", systemImage: "chevron.left") }
                            .keyboardShortcut("g", modifiers: [.command, .shift])
                            .help("Previous match (⇧⌘G)")
                        Text("\(viewer.matchIndex + 1) of \(viewer.matchCount)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button { viewer.step(1) } label: { Label("Next Match", systemImage: "chevron.right") }
                            .keyboardShortcut("g", modifiers: .command)
                            .help("Next match (⌘G)")
                    }
                    Menu {
                        Section("Copy to the clipboard, then paste:") {
                            Button("[@key]   a citation for Pandoc and your writing   ⇧⌘C") { cite(.pandoc) }
                            Button("\\cite{key}   a citation in LaTeX / Overleaf   ⌥⇧⌘C") { cite(.latex) }
                            Button("key   just the citation key") { cite(.key) }
                        }
                    } label: {
                        Text("Copy Citation")
                    }
                        .menuIndicator(.visible)
                        .disabled(viewer.path == nil && entryOnly == nil)
                        .help("Copy this paper's citation, then paste it into your writing")
                    Toggle(isOn: $readingLot) { Text("Parking Lot") }
                        .toggleStyle(.button)
                        .help("Show or hide, under the PDF, the parking lot of the paper you're writing: notes for it while you read (⌘4)")
                    Toggle(isOn: $showMargin) { Text("Notes") }
                        .toggleStyle(.button)
                        .help("Show or hide the notes column (your highlights and notes)")
                    Menu {
                        Button("Zoom to Fit  ⌘0") { viewer.zoomToFit() }
                            .disabled(viewer.path == nil)
                        Button("Open in Preview") {
                            if let p = viewer.path { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
                        }
                            .disabled(viewer.path == nil)
                        Button("Show in Finder") {
                            if let p = viewer.path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                        }
                            .disabled(viewer.path == nil)
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                        .disabled(viewer.path == nil && entryOnly == nil)
                        .help("More: zoom to fit, open in Preview, show in Finder")
                }
            }
    }

    // MARK: actions

    func showSelected() {
        guard let id = selection, let hit = lib.results.first(where: { $0.id == id }) else { return }
        if hit.path.isEmpty {
            entryOnly = hit.entry
            viewer.close()
        } else if let n = hit.note, n.kind != "o" {
            // one of your notes: open its page and point at its card in the notes column
            entryOnly = nil
            viewer.show(path: hit.path, terms: activeTerms, page: hit.page, wholeWords: !findMode,
                        note: NoteTarget(page: n.pageIndex, quote: n.quoteText, comment: n.commentText, isSummary: n.kind == "s"))
        } else {
            entryOnly = nil
            viewer.show(path: hit.path, terms: activeTerms, page: hit.page, wholeWords: !findMode)
        }
    }

    /// View ▸ Back (⌘[) / Forward (⌘]): the paper you were reading before (or after), at the page you were on.
    /// The selected result is let go, so clicking it again opens it.
    func goInHistory(back: Bool) {
        lib.page = .reading
        entryOnly = nil
        selection = nil
        if back { viewer.goBack(terms: activeTerms) } else { viewer.goForward(terms: activeTerms) }
    }

    /// the bibliography entry for whatever is on screen
    var currentEntry: BibEntry? {
        if let e = entryOnly { return e }
        return viewer.path.flatMap { lib.bib.entry(forPath: $0) }
    }

    func cite(_ style: CiteStyle) {
        if let e = entryOnly { lib.cite(entry: e, path: nil, style: style) }
        else if let p = viewer.path { lib.cite(entry: lib.bib.entry(forPath: p), path: p, style: style) }
    }

    func hitFor(_ ids: Set<Int>) -> Hit? {
        guard let id = ids.first else { return nil }
        return lib.results.first(where: { $0.id == id })
    }

    func citeHit(_ ids: Set<Int>, _ style: CiteStyle) {
        guard let id = ids.first, let h = lib.results.first(where: { $0.id == id }) else { return }
        lib.cite(entry: h.entry, path: h.path.isEmpty ? nil : h.path, style: style)
    }

    func openFind() {
        showFind = true
        DispatchQueue.main.async { findFocused = true }
    }

    func closeFind() {
        showFind = false
        findText = ""
        findFocused = false
        if let p = viewer.path { viewer.show(path: p, terms: lib.terms, page: 0) }
    }

    func paths(_ ids: Set<Int>) -> [URL] {
        lib.results.filter { ids.contains($0.id) && !$0.path.isEmpty }.map { URL(fileURLWithPath: $0.path) }
    }
    func openFiles(_ ids: Set<Int>) { paths(ids).forEach { NSWorkspace.shared.open($0) } }
    func reveal(_ ids: Set<Int>) { NSWorkspace.shared.activateFileViewerSelecting(paths(ids)) }

    func handleDrop(_ providers: [NSItemProvider]) {
        let lib = self.lib
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url = url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { lib.handleDropped(urls) }
    }
}

struct HitRow: View {
    let hit: Hit
    /// a picture for entries without a PDF
    private var symbol: String {
        if !hit.path.isEmpty { return "doc" }
        switch hit.entry?.type ?? "" {
        case "book": return "book.closed"
        case "incollection", "inbook": return "book"
        case "online": return "globe"
        default: return "doc.text"
        }
    }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 3) {
                Thumb(path: hit.path, isbn: hit.entry.flatMap { $0.type == "book" || hit.path.isEmpty ? Thumbnails.isbns($0.fields["isbn"]) : nil },
                      symbol: symbol,
                      book: hit.path.isEmpty ? nil : hit.entry.flatMap { $0.type == "book" ? $0.title + "|" + ($0.people.first.map(BibEntry.lastName) ?? "") : nil })
                    .padding(.top, 2)
            }
            details
        }
    }
    var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(hit.displayTitle).font(.headline).lineLimit(2)
                Spacer(minLength: 6)
                Text(hit.badge).font(.caption).foregroundStyle(.secondary)
            }
            if let e = hit.entry {
                HStack(spacing: 6) {
                    Text(e.shortCite).font(.subheadline)
                    if e.inLibrary {
                        Text("@" + e.key).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
            if let n = hit.note {
                // one of your notes (Search in ▸ My Notes)
                if n.kind == "e" {
                    Label("Essential", systemImage: "star.fill").font(.caption.weight(.semibold))
                        .foregroundStyle(Color(nsColor: HighlightLevel.essential.nsColor.withAlphaComponent(1)))
                } else if n.kind == "s" {
                    Text("About this paper").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else if n.kind == "o" {
                    Text("In your paper note").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                if let q = n.quote {
                    Text(q).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                        .padding(.leading, 9)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color(nsColor: (n.kind == "e" ? HighlightLevel.essential : .interesting).nsColor.withAlphaComponent(0.9)))
                                .frame(width: 3)
                        }
                }
                if let c = n.comment {
                    Text(c).font(.callout).lineLimit(5)
                }
            } else if let s = hit.snippet {
                Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
            if let ns = hit.noteSnippet {
                // a normal search that also matched your notes on this paper
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "highlighter").font(.caption).foregroundStyle(.orange)
                    Text(ns).font(.callout).lineLimit(3)
                }
                if hit.noteCount > 1 {
                    Text("+ \(hit.noteCount - 1) more of your notes").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !hit.path.isEmpty {
                Text(hit.folder).font(.caption2).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.head)
            }
        }
        .padding(.vertical, 3)
    }
}

/// README: how the app is meant to be used (Help ▸ PDF Search README, ⌘?, the README link under the results, and
/// How to Write in the Writing toolbar). Two tabs: Reading, and Writing, which is a whole example paper with
/// what each part becomes, the figure settings with sketches of where they put a figure, and a button that opens
/// the example as a real paper.
struct ReadmeCard: View {
    @Environment(\.dismiss) private var dismiss
    @State private var tab: String

    init(writing: Bool = false) { _tab = State(initialValue: writing ? "writing" : "reading") }

    private let steps: [(String, String)] = [
        ("Add a paper",
         "Drag a PDF onto the window. Check the citation details on the card, then click Add to Library. The PDF is filed in your Papers folder."),
        ("Add a web page",
         "Press ⌘L and paste the page’s address. PDF Search saves the article as a clean PDF, like Safari’s Reader, and fills in the citation details. A web page has no page numbers, so its quotes are cited without them."),
        ("Add book pages",
         "Put photos of book pages in the Book Photos folder (File ▸ Open Book Photos Folder), and PDF Search takes them by itself. They become a searchable PDF of the book, in page order. Add one book at a time, or start each book’s photos with its copyright page. A new book always needs its copyright page."),
        ("Find",
         "Type words: a PDF must contain them all, anywhere in it (capitals don’t matter). Put \"quotes\" around an exact phrase. Use “Search in” to narrow it: a folder, My Notes (only what you’ve written), Recently Viewed (papers you’ve read, ⇧⌘R), Recently Edited (papers you’ve worked on), or the papers your draft cites."),
        ("Read",
         "Click a result. Your search words are marked in orange; ⌘G jumps to the next one. ⌘[ goes back to the paper you were reading before, at the page you were on, and ⌘] forward again, as in a web browser."),
        ("Highlight",
         "Select a passage and press H, then type your thought in the box on the right. Tick Essential for the few passages that matter most. Add #tags (e.g. #improvisation) to group ideas across papers; click a tag to see them all."),
        ("Your notes stay with the PDF",
         "Highlights and notes are saved inside the PDF itself, so they go wherever the PDF goes."),
        ("Jot notes for your paper",
         "Press ⌘4, or click Parking Lot in the toolbar: the parking lot of the paper you have open in Writing opens under the PDF, with your highlights still beside it. It’s the same text as under the paper in Writing. Drag the bar between them to give the PDF more or less room. Type a thought, then press ⌥⌘C (Cite This Page): it adds [@key, p. 66] for the page you’re reading, so the note keeps its source. ⌘4 again hides it."),
        ("Cite",
         "Copy Citation gives you [@key] for your writing, or \\cite{key} for LaTeX and Overleaf. The Insert button on a highlight puts the quote and its citation into your paper where you last wrote, or into the parking lot while it’s showing beside the PDF."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("How PDF Search works").font(.title2.weight(.semibold))
                Spacer()
                Picker("", selection: $tab) {
                    Text("Reading").tag("reading")
                    Text("Writing").tag("writing")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
            }
            ScrollView {
                Group {
                    if tab == "writing" { writing } else { reading }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 10)
            }
            .frame(height: 620)
            HStack {
                Text("The full manual is “PDF Search Manual.md” in the Obsidian Vault folder on your Research drive.").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                if tab == "writing" {
                    Button("Open This Example as a Paper") {
                        dismiss()
                        Writing.shared.openExample()
                    }
                    .help("Makes “Example Paper” in your Writing folder (if it isn’t there yet), with its two figures, and opens it beside its Preview")
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 820)
    }

    // MARK: Reading

    private var reading: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(steps.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(i + 1)").font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(steps[i].0).font(.headline)
                        Text(steps[i].1).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Writing has its own tab: an example paper, citations and figures.").foregroundStyle(.secondary).padding(.top, 6)
        }
    }

    // MARK: Writing

    private var writing: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Writing a paper").font(.headline)
                Text(verbatim: "Click Writing at the top of the window (⌘2). A paper is one plain-text file, in a folder of its own in your Writing folder, with a Figures folder beside it (File ▸ New Paper, ⌘N). Preview (⌘3) typesets it in the conference template as you write. Here is a whole short paper, exactly as you’d type it; on the right, what each part becomes.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            example
            figures
            more
        }
    }

    /// The example paper, a part at a time, with what each becomes.
    private var example: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 0) {
            GridRow {
                Text("You type").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("You get").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.bottom, 6)
            ForEach(WritingGuide.parts.indices, id: \.self) { i in
                GridRow {
                    Text(WritingGuide.parts[i].source)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 430, alignment: .leading)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 10)
                        .background(Color.secondary.opacity(i % 2 == 0 ? 0.10 : 0.06))
                    Text(WritingGuide.parts[i].becomes)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 7)
                }
            }
        }
    }

    /// The figure settings: a sketch of the page for each, then the table.
    private var figures: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Figures: how wide, and where").font(.headline)
            Text(verbatim: "Drag a picture into your paper where you want it: from the Finder, a web page or a screenshot. It’s copied into the paper’s Figures folder, and goes in as ![Caption](Figures/name.png) on a line of its own, after the paragraph you dropped it on, with “Caption” selected: type the caption. (Pictures dropped on the Figures column instead, the References | Figures switch at the top of the right-hand column, wait there until you double-click or drag one into the paper.) To make a figure wider or move it, right-click it (in the paper or in the Figures column), or type settings in braces right after it. Where each one puts the figure (blue):")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                ForEach(WritingGuide.sketches.indices, id: \.self) { i in
                    let s = WritingGuide.sketches[i]
                    VStack(spacing: 5) {
                        PageSketch(wide: s.wide, place: s.place)
                        Text(s.code).font(.system(size: 11, design: .monospaced))
                        Text(s.words).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 96)
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(WritingGuide.settings.indices, id: \.self) { i in
                    GridRow {
                        Text(WritingGuide.settings[i].0).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Text(WritingGuide.settings[i].1).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            Text(verbatim: "Put several in one pair of braces: {.wide .bottom width=80%}. A figure across both columns comes on the next page at the earliest (that’s LaTeX’s rule, so {.wide .top} can’t reach page 1: use {.banner} for that), and LaTeX moves any figure on to the next page if it doesn’t fit where you asked. In the paper, each picture sits on a grey band with “Fig. 1”, “Fig. 2” … in the margin. Its file name turns orange if the picture isn’t in Figures, and a setting PDF Search doesn’t know turns orange too.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Also").font(.headline)
            ForEach(WritingGuide.tips.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(.secondary)
                    (Text(WritingGuide.tips[i].0).fontWeight(.semibold) + Text(" " + WritingGuide.tips[i].1).foregroundColor(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A little page in two columns, with a figure (blue) where a setting puts it: for the Writing README.
struct PageSketch: View {
    let wide: Bool
    let place: PaperTeX.Layout.Place

    var body: some View {
        Canvas { ctx, size in
            let page = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            ctx.fill(Path(roundedRect: page, cornerRadius: 3), with: .color(Color(nsColor: .textBackgroundColor)))
            ctx.stroke(Path(roundedRect: page, cornerRadius: 3), with: .color(Color.secondary.opacity(0.6)))
            let m: CGFloat = 7, gap: CGFloat = 5
            let colW = (size.width - 2 * m - gap) / 2
            let figH = size.height * 0.27
            let full = size.width - 2 * m
            let fig: CGRect
            switch (wide, place) {
            case (_, .banner): fig = CGRect(x: m, y: m + 8, width: full, height: figH * 0.8)
            case (_, .page): fig = CGRect(x: m, y: m, width: full, height: size.height - 2 * m)
            case (true, .bottom): fig = CGRect(x: m, y: size.height - m - figH, width: full, height: figH)
            case (true, _): fig = CGRect(x: m, y: m, width: full, height: figH)
            case (false, .bottom): fig = CGRect(x: m, y: size.height - m - figH, width: colW, height: figH)
            case (false, .here): fig = CGRect(x: m, y: size.height * 0.40, width: colW, height: figH * 0.85)
            default: fig = CGRect(x: m, y: m, width: colW, height: figH)
            }
            // a banner sits under the title (the short line at the top)
            let titleBand = place == .banner ? CGRect(x: m, y: m, width: full, height: 7) : .null
            if place == .banner {
                ctx.fill(Path(CGRect(x: size.width * 0.25, y: m + 2, width: size.width * 0.5, height: 2.4)), with: .color(Color.secondary.opacity(0.8)))
            }
            for col in 0..<2 {
                let x = m + CGFloat(col) * (colW + gap)
                var y = m + 1
                while y < size.height - m {
                    let line = CGRect(x: x, y: y, width: colW, height: 1.6)
                    if !fig.insetBy(dx: 0, dy: -2.5).intersects(line) && !titleBand.intersects(line) {
                        ctx.fill(Path(line), with: .color(Color.secondary.opacity(0.45)))
                    }
                    y += 4.2
                }
            }
            ctx.fill(Path(roundedRect: fig, cornerRadius: 2), with: .color(Color.accentColor.opacity(0.45)))
        }
        .frame(width: 70, height: 92)
    }
}

/// The example paper in the Writing README, the figure settings, and the example's pictures.
enum WritingGuide {
    struct Part { let source: String; let becomes: String }

    static let parts: [Part] = [
        Part(source: "# Clicks from a Shift Register",
             becomes: "The title. The first heading is always the title."),
        Part(source: "# Abstract\nWe present a small library of drum circuits built from CMOS logic chips.",
             becomes: "The abstract: a heading called Abstract, and the paragraph under it."),
        Part(source: "# Keywords\nCMOS, rhythm, youth programs",
             becomes: "The keywords, separated by commas."),
        Part(source: "# Introduction",
             becomes: "Any other heading starts a section: “1 Introduction”."),
        Part(source: "Circuit bending began as a folk practice [@ghazala2004folk]. @collins2009handmade turned it into a course.",
             becomes: "Each line is a paragraph. [@key] cites in brackets: “… a folk practice [3].” @key names the author in your sentence: “Collins [2] turned it …”. Type @ and a few letters to pick a paper from your library; the references are listed at the end, numbered A–Z by author."),
        Part(source: "A shift register can be heard as a rhythm [@blasser2015stores, p. 66].",
             becomes: "With a page: “[1, p. 66]”. Several papers at once: [@a; @b]."),
        Part(source: "## The circuit",
             becomes: "## makes a subsection (“1.1 The circuit”); ### one level further down."),
        Part(source: "The clock is set by *one* resistor, **not** two.^[Footnotes go in here.]",
             becomes: "Italic, bold (⌘I, ⌘B), and a footnote: ^[ … ] becomes a footnote at the bottom of the page."),
        Part(source: "> A long quotation sits on its own line as a block quote.",
             becomes: "A block quote (⌘'), set in from both sides."),
        Part(source: "- one oscillator\n- one shift register",
             becomes: "A bulleted list. Numbered: 1. 2. 3."),
        Part(source: "![The drum circuit on a breadboard.](Figures/breadboard.png)",
             becomes: "A figure: “Figure 1: The drum circuit on a breadboard.” You don’t type this line: drag the picture into the paper and it’s written for you; you type the caption, in [ ]. The picture is breadboard.png in this paper’s Figures folder. With nothing after it, it’s one column wide, and LaTeX puts it where there’s room."),
        Part(source: "![The whole schematic, clock to output.](Figures/schematic.png){.wide .top}",
             becomes: "Figure 2, with settings in braces: across both columns, at the top of a page (here, page 2: a two-column figure never comes before the next page; for a picture across the top of page 1, under the title, use {.banner}). Right-click a figure to choose these instead of typing them (see below)."),
        Part(source: "# Acknowledgments\nThanks to the students and the library.",
             becomes: "Goes where the template puts acknowledgments."),
        Part(source: "<!-- check the parts list -->",
             becomes: "A note to yourself: left out of the paper."),
    ]

    /// The sketches: what to type, and where it puts the figure.
    static let sketches: [(code: String, words: String, wide: Bool, place: PaperTeX.Layout.Place)] = [
        ("{.banner}", "page 1, across the top, under the title", true, .banner),
        ("(nothing)", "one column, where LaTeX finds room", false, .auto),
        ("{.bottom}", "one column, bottom of a page", false, .bottom),
        ("{.here}", "one column, right where it is in the text", false, .here),
        ("{.wide}", "both columns, top of a page", true, .top),
        ("{.wide .bottom}", "both columns, bottom of a page", true, .bottom),
        ("{.page}", "a page of its own", false, .page),
    ]

    static let settings: [(String, String)] = [
        ("{.banner}", "a banner across the top of page 1, under the title (the template’s “teaser figure”); numbered Figure 1"),
        ("{.wide}", "across both columns (without it: one column)"),
        ("{.top}   {.bottom}", "at the top, or the bottom, of a page"),
        ("{.here}", "right here in the text (one-column figures only; a wide one goes to the top)"),
        ("{.page}", "on a page of its own"),
        ("{.previous}   {.next}", "a page earlier, or later, than LaTeX would put it; the picture's line stays where it is in your text"),
        ("{page=4}   {page=4 .bottom .right}", "pinned: on page 4 whatever else moves, at the top (or .bottom); .right for the right-hand column"),
        ("{width=70%}", "70% of the column, or of the page with .wide or .banner"),
        ("{.wide .bottom width=80%}", "several at once"),
    ]

    static let tips: [(String, String)] = [
        ("Parking lot.", "Below the bar under the paper is your parking lot: loose notes and ideas, in the same file, never in the paper. ⌘4 shows or hides it. While reading, ⌘4 shows it under the PDF, and ⌥⌘C (Cite This Page) adds [@key, p. 66] for the page you’re on."),
        ("Figure numbers.", "To mention a figure, type @fig: and choose it from the list: @fig:course-datasheet prints as “Figure 6” and stays right when figures are added or moved. Its number shows in grey beside it; ⌘-click goes to the figure. [@fig:a; @fig:b] prints “Figures 5 and 6”."),
        ("Keep a long version.", "Before cutting, right-click the paper in the list ▸ Duplicate… (or File ▸ Duplicate Paper…, ⇧⌘S). The copy, figures and all, is a new paper with the name you give it. Keep cutting in the original."),
        ("References column.", "Lists every paper the draft cites, most cited first; click one to open it. Search in ▸ Cited in your draft (⇧⌘B) searches just those."),
        ("Quotes from your reading.", "The Insert button on a highlight puts the quote and its citation where you last wrote."),
        ("Templates.", "Preview uses the template in Writing ▸ Templates (NIME is there). Drop another conference’s template folder or .zip in it to use that one."),
        ("Curly quotes.", "Quotation marks turn curly as you type; Format ▸ Writing Font chooses the typeface."),
    ]

    /// The example as a file: the parts above, then the parking lot.
    static var text: String {
        parts.map { $0.source }.joined(separator: "\n\n") + "\n\n" + WritingMarkup.parkingMarker + "\n\nLoose ideas go down here, under the bar. They're never part of the paper.\n"
    }

    /// The example's two pictures: a breadboard (one column) and a wide block diagram.
    static func drawFigures(into dir: String) {
        func save(_ w: Int, _ h: Int, _ name: String, _ draw: (CGContext, CGFloat, CGFloat) -> Void) {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let g = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = g
            let c = g.cgContext
            c.setFillColor(NSColor.white.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            draw(c, CGFloat(w), CGFloat(h))
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir + "/" + name))
            }
        }
        save(900, 600, "breadboard.png") { c, w, h in
            c.setFillColor(NSColor(white: 0.92, alpha: 1).cgColor)
            c.fill(CGRect(x: 40, y: 40, width: w - 80, height: h - 80))
            c.setFillColor(NSColor(white: 0.6, alpha: 1).cgColor)
            var y: CGFloat = 70
            while y < h - 60 {
                var x: CGFloat = 70
                while x < w - 60 { c.fillEllipse(in: CGRect(x: x, y: y, width: 9, height: 9)); x += 26 }
                y += 26
            }
            c.setFillColor(NSColor(white: 0.15, alpha: 1).cgColor)
            c.fill(CGRect(x: 190, y: 255, width: 210, height: 90))
            c.fill(CGRect(x: 500, y: 255, width: 250, height: 90))
            c.setLineWidth(7)
            c.setLineCap(.round)
            c.setStrokeColor(NSColor.systemRed.cgColor)
            c.move(to: CGPoint(x: 300, y: 345)); c.addLine(to: CGPoint(x: 610, y: 480)); c.strokePath()
            c.setStrokeColor(NSColor.systemBlue.cgColor)
            c.move(to: CGPoint(x: 240, y: 255)); c.addLine(to: CGPoint(x: 560, y: 125)); c.strokePath()
            c.setStrokeColor(NSColor.systemGreen.cgColor)
            c.move(to: CGPoint(x: 400, y: 300)); c.addLine(to: CGPoint(x: 500, y: 300)); c.strokePath()
        }
        save(1800, 480, "schematic.png") { c, w, h in
            let names = ["Clock", "Shift register", "Mixer", "Output"]
            let bw: CGFloat = 300, bh: CGFloat = 150
            let step = (w - 160 - bw) / CGFloat(names.count - 1)
            c.setLineWidth(5)
            c.setStrokeColor(NSColor.black.cgColor)
            let font: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black]
            for (i, n) in names.enumerated() {
                let r = CGRect(x: 80 + CGFloat(i) * step, y: (h - bh) / 2, width: bw, height: bh)
                c.stroke(r)
                if i > 0 {
                    c.move(to: CGPoint(x: r.minX - step + bw, y: h / 2)); c.addLine(to: CGPoint(x: r.minX, y: h / 2)); c.strokePath()
                }
                let s = n as NSString
                let size = s.size(withAttributes: font)
                s.draw(at: CGPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: font)
            }
        }
    }
}

extension Writing {
    /// Help ▸ Writing ▸ Open This Example as a Paper: "Example Paper" in the Writing folder (made the first time,
    /// with its two figures), opened with its Preview and Figures column showing.
    func openExample() {
        let dir = folder + "/Example Paper"
        let path = dir + "/Example Paper.md"
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            do {
                try fm.createDirectory(atPath: dir + "/Figures", withIntermediateDirectories: true)
                try WritingGuide.text.write(toFile: path, atomically: true, encoding: .utf8)
            } catch {
                NSSound.beep()
                status = "Couldn't make the example paper: \(error.localizedDescription)"
                return
            }
            WritingGuide.drawFigures(into: dir + "/Figures")
        }
        Library.shared.page = .writing
        UserDefaults.standard.set(true, forKey: "showPreview")
        UserDefaults.standard.set(true, forKey: "showReferences")
        UserDefaults.standard.set("figures", forKey: "sideColumn")
        query = ""
        reload()
        open(path)
    }
}

/// A #tag under a note: click to see every note with that tag (in My Notes).
/// Asks for the number printed on each page that couldn't be read, showing the page. Skipped pages keep "?".
/// A page can also be turned, called the cover, or taken out of the book.
struct PageNumberSheet: View {
    let batch: PageQuestions
    let done: ([PageAnswer]) -> Void
    @State private var at = 0
    @State private var typed = ""
    @State private var turn = 0             // degrees clockwise, for the page on show
    @State private var answers: [PageAnswer] = []
    @FocusState private var focused: Bool

    var body: some View {
        let q = batch.questions[min(at, batch.questions.count - 1)]
        VStack(alignment: .leading, spacing: 12) {
            Text("What page number is printed on this page?").font(.headline)
            Text("@\(q.book) · page \(at + 1) of \(batch.questions.count) without a number")
                .font(.caption).foregroundStyle(.secondary)
            Group {
                if let img = q.picture {
                    Image(nsImage: BookPhotos.turned(img, by: turn)).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Text("No picture of this page").foregroundStyle(.secondary)
                }
            }
            .frame(width: 420, height: 460)
            .background(Color.secondary.opacity(0.08))
            HStack(spacing: 8) {
                Button { turn = (turn + 270) % 360 } label: { Label("Turn Left", systemImage: "rotate.left") }
                    .help("Turn this page a quarter turn to the left")
                Button { turn = (turn + 90) % 360 } label: { Label("Turn Right", systemImage: "rotate.right") }
                    .help("Turn this page a quarter turn to the right")
                Spacer()
                Button("This Is the Cover") { answer(label: BookPages.cover) }
                    .help("It's the book's cover: no page number, and it goes first")
                Button("Remove This Page") { answer(remove: true) }
                    .help("Take this page out of the book's PDF. The photo stays in Book Photos ▸ Done.")
            }
            HStack {
                TextField("42, or xiv", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                    .focused($focused)
                    .onSubmit { answer() }
                Spacer()
                Button("Cancel") { done(answers) }
                    .keyboardShortcut(.cancelAction)
                    .help("Stop asking. Pages you already answered keep their answers; the rest stay p. ? (File ▸ Number Pages Without Numbers… asks again)")
                Button("Skip") { typed = ""; answer() }
                    .help(turn == 0 ? "Leave this page without a number for now" : "Keep the turn, leave the page without a number for now")
                Button("Set") { answer() }
                    .buttonStyle(.borderedProminent)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("A page you skip is cited as p. ? until you number it: File ▸ Number Pages Without Numbers…")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .onAppear { focused = true }
    }

    /// Keeps the answer for the page on show (a number, the cover, a turn, or taking it out), then shows the next.
    private func answer(label given: String? = nil, remove: Bool = false) {
        let label = given ?? typed.trimmingCharacters(in: .whitespaces).lowercased()
        if !label.isEmpty || turn != 0 || remove {
            answers.append(PageAnswer(question: batch.questions[at], label: remove ? "" : label, turn: turn, remove: remove))
        }
        typed = ""
        turn = 0
        if at + 1 < batch.questions.count { at += 1; focused = true } else { done(answers) }
    }
}

/// What you said about a page in the page-number window.
struct PageAnswer {
    let question: PageQuestion
    let label: String       // the printed number, "cover", or "" (no number yet)
    var turn = 0            // degrees clockwise to turn the page
    var remove = false      // take it out of the book
}

struct TagChip: View {
    let tag: String
    var body: some View {
        Button { Library.shared.showTag(tag) } label: {
            Text("#" + tag)
                .font(.caption)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        .help("Show every note tagged #\(tag)")
    }
}

/// Lays its children out left to right, wrapping onto new lines (for tag chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 4
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: width, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

/// A draggable divider for the notes column: a 9-pt-wide grab area with a hairline in the middle, which
/// keeps showing the resize cursor (the PDF view next to it would otherwise keep resetting the cursor).
struct ColumnHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var startWidth: Double?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 4)
            .background(Color(nsColor: .windowBackgroundColor))
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.resizeLeftRight.set()
                case .ended: NSCursor.arrow.set()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        if startWidth == nil { startWidth = width }
                        NSCursor.resizeLeftRight.set()
                        // dragging left makes the notes column wider
                        width = min(range.upperBound, max(range.lowerBound, (startWidth ?? width) - v.translation.width))
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .help("Drag to resize the notes column")
    }
}

/// The little picture at the left of a result: page 1 of the PDF (a book's cover, a paper's first page),
/// a book's cover from Open Library for entries without a PDF, or a symbol.
struct Thumb: View {
    let path: String
    let isbn: String?
    let symbol: String
    var book: String? = nil     // "title|author", to search for a cover when there's no ISBN to go on
    @State private var image: NSImage?
    @State private var loadedKey = ""

    var body: some View {
        ZStack {
            if let img = image {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .background(Color.white)
                    .overlay(Rectangle().stroke(Color.secondary.opacity(0.35), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
            } else {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.secondary.opacity(0.08))
                    .overlay(Image(systemName: symbol).foregroundStyle(.tertiary))
            }
        }
        .frame(width: 36, height: 48)
        // .task(id:), not .onChange: an onChange closure still sees the old values, so a book's details arriving
        // after the row was drawn never reached load()
        .task(id: path + "|" + (isbn ?? "") + "|" + (book ?? "")) { load() }
    }

    private func load() {
        let key = path + "|" + (isbn ?? "") + "|" + (book ?? "")
        guard key != loadedKey else { return }
        loadedKey = key
        image = nil
        Thumbnails.shared.image(pdf: path.isEmpty ? nil : path, isbn: isbn, book: book) { img in
            if loadedKey == key { image = img }
        }
    }
}

/// Makes and caches the result pictures (~/Library/Caches/PDF Search/Thumbnails). A PDF's picture is
/// remade when the file changes; covers that Open Library doesn't have are remembered as missing.
final class Thumbnails {
    static let shared = Thumbnails()
    private let memory = NSCache<NSString, NSImage>()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()
    private let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PDF Search/Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var waiting: [String: [(NSImage?) -> Void]] = [:]   // main thread only

    init() { memory.countLimit = 800 }

    /// The first ISBN in a bibliography field ("978-0-262-01234-5; 0262…").
    static func isbn(_ field: String?) -> String? {
        guard let f = field else { return nil }
        for token in f.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " || $0 == "/" }) {
            if let i = Lookup.isbn(in: String(token)) { return i }
        }
        return Lookup.isbn(in: f)
    }

    /// Every ISBN in a bibliography field, separated by spaces, or nil if there are none.
    static func isbns(_ field: String?) -> String? {
        guard let f = field else { return nil }
        let all = f.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " || $0 == "/" }).compactMap { Lookup.isbn(in: String($0)) }
        return all.isEmpty ? Lookup.isbn(in: f) : all.joined(separator: " ")
    }

    /// Calls back on the main thread with the picture, or nil.
    func image(pdf path: String?, isbn: String?, book: String? = nil, done: @escaping (NSImage?) -> Void) {
        let key: String
        if let p = path {
            let a = try? FileManager.default.attributesOfItem(atPath: p)
            let m = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let s = (a?[.size] as? NSNumber)?.intValue ?? 0
            key = "pdf|\(p)|\(m)|\(s)" + (isbn == nil && book == nil ? "" : "|cover2|" + (isbn ?? ""))
        } else if let i = isbn {
            key = "isbn|\(i)"
        } else {
            done(nil)
            return
        }
        if let img = memory.object(forKey: key as NSString) { done(img); return }
        if waiting[key] != nil { waiting[key]?.append(done); return }
        waiting[key] = [done]
        let name = Thumbnails.hash(key)
        let file = dir.appendingPathComponent(name + ".jpg")
        let none = dir.appendingPathComponent(name + ".none")
        queue.addOperation {
            let fm = FileManager.default
            var data: Data?
            if let d = try? Data(contentsOf: file) {
                data = d
            } else if !fm.fileExists(atPath: none.path) {
                if let p = path {
                    // a book shows its real cover, unless you photographed the cover yourself
                    var cover: Cover = .missing
                    if isbn != nil || book != nil, !BookPhotos.hasCover(URL(fileURLWithPath: p)) { cover = Thumbnails.cover(isbn ?? "", book: book) }
                    if case .found(let d) = cover { data = d }
                    else { data = autoreleasepool { Thumbnails.render(p) } }
                    if data == nil { fm.createFile(atPath: none.path, contents: nil) }
                    if case .offline = cover {     // show the page for now; look for the cover again another time
                        let img = data.flatMap { NSImage(data: $0) }
                        DispatchQueue.main.async {
                            let calls = self.waiting.removeValue(forKey: key) ?? []
                            for c in calls { c(img) }
                        }
                        return
                    }
                } else if let i = isbn {
                    switch Thumbnails.cover(i) {
                    case .found(let d): data = d
                    case .missing: fm.createFile(atPath: none.path, contents: nil)
                    case .offline: break          // try again another time
                    }
                }
                if let d = data { try? d.write(to: file) }
            }
            let img = data.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                if let img = img { self.memory.setObject(img, forKey: key as NSString) }
                let calls = self.waiting.removeValue(forKey: key) ?? []
                for c in calls { c(img) }
            }
        }
    }

    /// FNV-1a, for cache file names
    static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// Page 1 as a small JPEG on white.
    static func render(_ path: String) -> Data? {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)), !doc.isLocked,
              let page = doc.page(at: 0) else { return nil }
        var box = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 { box = NSSize(width: box.height, height: box.width) }
        guard box.width > 1, box.height > 1 else { return nil }
        // 160 px on the long side: sharp at 36 × 48 pt on a Retina screen
        let scale = 160 / max(box.width, box.height)
        let w = max(1, Int((box.width * scale).rounded())), h = max(1, Int((box.height * scale).rounded()))
        let thumb = page.thumbnail(of: NSSize(width: w, height: h), for: .cropBox)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let r = NSRect(x: 0, y: 0, width: w, height: h)
        NSColor.white.setFill()
        r.fill()
        thumb.draw(in: r)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75])
    }

    enum Cover { case found(Data), missing, offline }

    /// A book cover from Open Library (no picture → .missing; no connection → .offline).
    /// Tries each ISBN (hardback and paperback often differ) at Open Library and Google Books, then, for a
    /// `book` ("title|author"), a search by title and author.
    /// `large` asks for the biggest picture there is (Open Library's L size, Google's zoom 3), for a cover page.
    static func cover(_ isbns: String, book: String? = nil, large: Bool = false) -> Cover {
        let size = large ? "L" : "M"
        var offline = false
        func tried(_ c: Cover) -> Data? {
            switch c {
            case .found(let d): return d
            case .offline: offline = true; return nil
            case .missing: return nil
            }
        }
        let list = isbns.split(separator: " ").map(String.init)
        for i in list { if let d = tried(picture("https://covers.openlibrary.org/b/isbn/\(i)-\(size).jpg?default=false")) { return .found(d) } }
        for i in list { if let d = tried(googleCover("isbn:" + i, large: large)) { return .found(d) } }
        if let parts = book?.components(separatedBy: "|"), parts.count == 2 {
            let title = parts[0].components(separatedBy: CharacterSet(charactersIn: ":;")).first ?? parts[0]
            if let d = tried(openLibrarySearch(title: title, author: parts[1], size: size)) { return .found(d) }
            if let d = tried(googleCover("intitle:" + title + (parts[1].isEmpty ? "" : " inauthor:" + parts[1]), large: large)) { return .found(d) }
        }
        return offline ? .offline : .missing
    }

    private static func fetch(_ url: URL) -> (data: Data?, status: Int?) {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(Lookup.userAgent, forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var out: (data: Data?, status: Int?) = (nil, nil)
        URLSession.shared.dataTask(with: req) { d, r, _ in
            out = (d, (r as? HTTPURLResponse)?.statusCode)
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    private static func picture(_ address: String) -> Cover {
        guard let url = URL(string: address) else { return .missing }
        let (d, s) = fetch(url)
        if s == 200, let d = d, d.count > 500, NSImage(data: d) != nil { return .found(d) }
        return s == nil ? .offline : .missing
    }

    private static func googleCover(_ query: String, large: Bool = false) -> Cover {
        var c = URLComponents(string: "https://www.googleapis.com/books/v1/volumes")
        c?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let api = c?.url else { return .missing }
        let (body, status) = fetch(api)
        guard status != nil else { return .offline }
        guard let b = body, let j = (try? JSONSerialization.jsonObject(with: b)) as? [String: Any],
              let items = j["items"] as? [[String: Any]] else { return .missing }
        for item in items {
            if let v = item["volumeInfo"] as? [String: Any], let links = v["imageLinks"] as? [String: Any],
               let t = links["thumbnail"] as? String {
                let small = t.replacingOccurrences(of: "http://", with: "https://")
                // a bigger zoom, kept only if it really is bigger (Google answers a missing size with a small stand-in)
                if large, case .found(let big) = picture(small.replacingOccurrences(of: "&edge=curl", with: "").replacingOccurrences(of: "zoom=1", with: "zoom=3")),
                   case .found(let little) = picture(small),
                   let b = NSBitmapImageRep(data: big), let l = NSBitmapImageRep(data: little), b.pixelsWide > l.pixelsWide {
                    return .found(big)
                }
                return picture(small)
            }
        }
        return .missing
    }

    private static func openLibrarySearch(title: String, author: String, size: String = "M") -> Cover {
        var c = URLComponents(string: "https://openlibrary.org/search.json")
        c?.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "author", value: author),
                         URLQueryItem(name: "fields", value: "cover_i"), URLQueryItem(name: "limit", value: "5")]
        guard let api = c?.url else { return .missing }
        let (body, status) = fetch(api)
        guard status != nil else { return .offline }
        guard let b = body, let j = (try? JSONSerialization.jsonObject(with: b)) as? [String: Any],
              let docs = j["docs"] as? [[String: Any]],
              let id = docs.compactMap({ $0["cover_i"] as? Int }).first else { return .missing }
        return picture("https://covers.openlibrary.org/b/id/\(id)-\(size).jpg?default=false")
    }
}

/// Shown instead of a PDF for library entries without one (books you don't have as PDFs, etc.).
struct EntryCard: View {
    let entry: BibEntry
    let cite: (CiteStyle) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.kindLabel.uppercased() + " · NO PDF")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(entry.title).font(.title2.weight(.semibold)).textSelection(.enabled)
            if !entry.people.isEmpty {
                Text((entry.fields["author"] == nil ? "Edited by " : "") + entry.people.joined(separator: "; "))
                    .font(.title3).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(["booktitle", "journal", "publisher", "address", "year", "pages", "edition", "isbn", "doi", "url"], id: \.self) { k in
                    if let v = entry.fields[k], !v.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(k.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                                .frame(width: 80, alignment: .trailing)
                            Text(v).textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(.top, 4)
            HStack(spacing: 8) {
                Button("Copy [@\(entry.key)]") { cite(.pandoc) }
                Button("Copy \\cite{\(entry.key)}") { cite(.latex) }
            }
            .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: 560, alignment: .leading)
    }
}

// MARK: - PDF viewer with highlighted matches

/// Saving marks without freezing the window. Writing a PDF with PDFKit rewrites every page (a whole book takes
/// many seconds), and the window's PDF can't be written on another thread while you keep marking it. So the marks
/// (highlights, notes, page-number markers) are copied on the main thread, and a fresh copy of the PDF, opened from
/// its file, gets them and is written on `Viewer.saveQ`. Links, form fields and anything else are left as in the file.
enum SavedMarks {
    struct Snapshot {
        let pages: [[PDFAnnotation]]    // copies, one list per page
        let expect: [[String]]          // what each page should hold when read back
    }

    static func kind(_ a: PDFAnnotation) -> String { (a.type ?? "").replacingOccurrences(of: "/", with: "") }
    /// the kinds PDF Search makes or changes
    static func ours(_ a: PDFAnnotation) -> Bool { let k = kind(a); return Marginalia.markupTypes.contains(k) || k == "Square" }
    /// what's checked after the write: kind, level, number of line boxes, text
    static func mark(_ a: PDFAnnotation) -> String {
        "\(kind(a))|\(HighlightLevel.of(a)?.rawValue ?? "")|\(a.quadrilateralPoints?.count ?? 0)|\(a.contents ?? "")"
    }

    /// On the main thread: copies of the marks on every page.
    static func snapshot(_ doc: PDFDocument) -> Snapshot {
        var pages: [[PDFAnnotation]] = [], expect: [[String]] = []
        for i in 0..<doc.pageCount {
            let anns = doc.page(at: i)?.annotations.filter(ours) ?? []
            pages.append(anns.compactMap { a in
                guard let c = a.copy() as? PDFAnnotation else { return nil }
                c.popup = nil       // a popup belongs to the window's PDF
                return c
            })
            expect.append(anns.map(mark).sorted())
        }
        return Snapshot(pages: pages, expect: expect)
    }

    /// On `Viewer.saveQ`: puts the marks into a fresh copy of the file, writes it beside the file, reads it back to
    /// check, then swaps it in. False (and the file untouched) if anything doesn't match.
    static func write(_ s: Snapshot, onto url: URL) -> Bool {
        guard let copy = PDFDocument(url: url), !copy.isLocked, copy.pageCount == s.pages.count else { return false }
        for i in 0..<copy.pageCount {
            guard let page = copy.page(at: i) else { return false }
            for a in page.annotations where ours(a) { page.removeAnnotation(a) }
            for a in s.pages[i] { page.addAnnotation(a) }
        }
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).pdfsearch-saving")
        guard copy.write(to: tmp) else { try? fm.removeItem(at: tmp); return false }
        guard let back = PDFDocument(url: tmp), back.pageCount == s.pages.count,
              (0..<back.pageCount).allSatisfy({ i in
                  (back.page(at: i)?.annotations.filter(ours).map(mark).sorted() ?? []) == s.expect[i]
              }) else {
            try? fm.removeItem(at: tmp)
            return false
        }
        do {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
            return true
        } catch {
            try? fm.removeItem(at: tmp)
            return false
        }
    }
}

struct PDFKitView: NSViewRepresentable {
    let view: PDFView
    func makeNSView(context: Context) -> PDFView { view }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}

/// Two kinds of highlight. The level *is* the colour in the PDF, so other PDF apps show it too:
/// yellow = Interesting (the everyday kind), any other colour = Essential (the few passages that matter most).
enum HighlightLevel: String, CaseIterable, Identifiable {
    case essential, interesting
    var id: String { rawValue }
    var name: String { self == .essential ? "Essential" : "Interesting" }
    var nsColor: NSColor {
        switch self {
        // solid colours: PDF files don't keep a highlight's transparency, so a see-through colour looks
        // different after every save. These are the old half-transparent colours, already mixed with white.
        case .essential:   return NSColor(srgbRed: 0.98, green: 0.665, blue: 0.725, alpha: 1)
        case .interesting: return NSColor(srgbRed: 1.00, green: 0.93, blue: 0.55, alpha: 1)
        }
    }
    /// Highlights saved before the colours went solid show at full strength; this gives them today's colour.
    /// (On screen only, until the PDF is next saved.)
    static func refreshColor(_ a: PDFAnnotation) {
        guard (a.type ?? "").replacingOccurrences(of: "/", with: "") == "Highlight",
              let c = a.color.usingColorSpace(.sRGB) else { return }
        func near(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> Bool {
            abs(c.redComponent - r) < 0.02 && abs(c.greenComponent - g) < 0.02 && abs(c.blueComponent - b) < 0.02
        }
        if near(1, 0.86, 0.10) { a.color = interesting.nsColor }
        else if near(0.96, 0.33, 0.45) { a.color = essential.nsColor }
    }
    /// Highlights, underlines etc.: yellow → Interesting, other colours → Essential. Notes (sticky notes) have no level.
    static func of(_ a: PDFAnnotation) -> HighlightLevel? {
        let t = (a.type ?? "").replacingOccurrences(of: "/", with: "")
        guard ["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(t) else { return nil }
        return isYellow(a.color) ? .interesting : .essential
    }
    static func isYellow(_ c: NSColor) -> Bool {
        guard let rgb = c.usingColorSpace(.sRGB) ?? c.usingColorSpace(.deviceRGB) else { return true }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        // no colour at all counts as the everyday kind; grey or any real hue outside yellow is Essential
        if rgb.redComponent == 0 && rgb.greenComponent == 0 && rgb.blueComponent == 0 && a == 0 { return true }
        return s >= 0.15 && h >= 0.11 && h < 0.20
    }
}

/// PDFView with "Highlight" / "Remove Highlight" in its right-click menu.
/// Keeps a selection dragged within one column to that column. In some PDFs (scans especially) the hidden text runs
/// wider than the print, so a line of the left column reaches into the right one and the Mac joins them into one line;
/// a drag down the left column then picks up the right column too. The columns are found from the page's ink, which
/// is right even when the hidden text isn't, and each line's text is told apart by where it starts.
enum ColumnGuard {
    /// Columns from a count of dark pixels in each column of pixels: ink separated by white gaps at least `minGap` wide.
    /// A few specks in a gap don't count. Narrower than `minWidth` (a rule, a mark) isn't a column.
    static func columns(dark: [Int], rows: Int, minGap: Int, minWidth: Int) -> [ClosedRange<Int>] {
        let noise = max(1, rows / 100)
        var runs: [ClosedRange<Int>] = []
        var x = 0
        while x < dark.count {
            guard dark[x] > noise else { x += 1; continue }
            var e = x
            while e + 1 < dark.count && dark[e + 1] > noise { e += 1 }
            if let last = runs.last, x - last.upperBound - 1 < minGap { runs[runs.count - 1] = last.lowerBound...e }
            else { runs.append(x...e) }
            x = e + 1
        }
        return runs.filter { $0.count >= minWidth }
    }

    /// Which selected words to keep. Words run in the Mac's reading order; a new piece of text starts at a new line,
    /// or where a word starts back over the word before it (the next column's part of a joined line). Each piece
    /// belongs to the column it starts in (where a line starts is right, even when the hidden text runs too wide).
    static func keep(_ words: [(minX: CGFloat, maxX: CGFloat, y: CGFloat, h: CGFloat)], column: (CGFloat) -> Int, keepColumn: Int) -> [Bool] {
        var out: [Bool] = []
        var pieceColumn: Int? = nil
        var last: (minX: CGFloat, maxX: CGFloat, y: CGFloat, h: CGFloat)? = nil
        for w in words {
            guard w.h > 0 else { out.append(pieceColumn == keepColumn); continue }
            if let l = last {
                let newLine = abs(w.y - l.y) > max(l.h, w.h) * 0.5
                let startsBack = w.minX < l.maxX - max(3, min(l.h, w.h) * 0.5)
                if newLine || startsBack { pieceColumn = nil }
            }
            if pieceColumn == nil { pieceColumn = column(w.minX) }
            out.append(pieceColumn == keepColumn)
            last = w
        }
        return out
    }

    /// the last page drawn, so each drag on the same page doesn't draw it again
    private static var drawn: (page: PDFPage, box: CGRect, width: Int, height: Int, row: Int, pixels: [UInt8])?

    /// The page's columns (as x ranges on the page) over a band of it, from its ink.
    static func inkColumns(_ page: PDFPage, band: ClosedRange<CGFloat>) -> [ClosedRange<CGFloat>] {
        guard page.rotation % 360 == 0 else { return [] }
        if drawn?.page != page {
            let box = page.bounds(for: .mediaBox)
            let w = Int(box.width.rounded(.up)), h = Int(box.height.rounded(.up))
            guard w > 50, h > 50, w <= 4000, h <= 4000,
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return [] }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            page.draw(with: .mediaBox, to: ctx)
            guard let data = ctx.data else { return [] }
            let row = ctx.bytesPerRow
            let px = Array(UnsafeBufferPointer(start: data.bindMemory(to: UInt8.self, capacity: row * h), count: row * h))
            drawn = (page, box, w, h, row, px)
        }
        guard let d = drawn else { return [] }
        // rows of pixels run from the top of the page; page y counts up from the bottom
        let top = max(0, min(d.height - 1, d.height - 1 - Int(band.upperBound - d.box.minY)))
        let bottom = max(0, min(d.height - 1, d.height - 1 - Int(band.lowerBound - d.box.minY)))
        guard bottom > top else { return [] }
        var dark = [Int](repeating: 0, count: d.width)
        for y in top...bottom {
            let base = y * d.row
            for x in 0..<d.width where d.pixels[base + x] < 128 { dark[x] += 1 }
        }
        return columns(dark: dark, rows: bottom - top + 1, minGap: 8, minWidth: 60)
            .map { (CGFloat($0.lowerBound) + d.box.minX)...(CGFloat($0.upperBound + 1) + d.box.minX) }
    }

    /// A drag from `a` to `b` on one page, both in the same column: the selection without text from other columns,
    /// that column's edges, and the quote. nil when there's nothing to take out (or the drag crossed columns).
    static func cut(_ sel: PDFSelection, on page: PDFPage, from a: NSPoint, to b: NSPoint)
        -> (selection: PDFSelection, edges: ClosedRange<CGFloat>, quote: String)? {
        guard sel.pages.count == 1, sel.pages.first == page, let doc = page.document else { return nil }
        let sb = sel.bounds(for: page)
        guard sb.height > 0 else { return nil }
        // a band at least 120 pt tall, so gaps between words never look like a gap between columns
        let half = max(sb.height / 2 + 12, 60)
        let cols = inkColumns(page, band: (sb.midY - half)...(sb.midY + half))
        guard cols.count >= 2 else { return nil }
        func column(_ x: CGFloat) -> Int { cols.lastIndex { $0.lowerBound <= x + 3 } ?? 0 }
        let mine = column(a.x)
        guard column(b.x) == mine else { return nil }
        var idx: [Int] = []
        for r in 0..<sel.numberOfTextRanges(on: page) {
            let range = sel.range(at: r, on: page)
            guard range.location != NSNotFound, range.length > 0 else { continue }
            idx += Array(range.location..<(range.location + range.length))
        }
        let text = (page.string ?? "") as NSString
        guard !idx.isEmpty, idx.last! < text.length else { return nil }
        let blank = idx.map { text.substring(with: NSRange(location: $0, length: 1)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // the selected words, placed by PDFKit's own selection of each (in such files characterBounds(at:) can be out of
        // step with the page's text, so it isn't used)
        var words: [(first: Int, last: Int)] = []   // positions in idx
        var k = 0
        while k < idx.count {
            if blank[k] { k += 1; continue }
            var e = k
            while e + 1 < idx.count && !blank[e + 1] && idx[e + 1] == idx[e] + 1 { e += 1 }
            words.append((k, e))
            k = e + 1
        }
        let boxes = words.map { w -> (minX: CGFloat, maxX: CGFloat, y: CGFloat, h: CGFloat) in
            let r = page.selection(for: NSRange(location: idx[w.first], length: idx[w.last] - idx[w.first] + 1))?.bounds(for: page) ?? .zero
            return (r.minX, r.maxX, r.midY, r.height)
        }
        let keepWord = ColumnGuard.keep(boxes, column: column, keepColumn: mine)
        // each character goes with its word; a space goes with the word before it
        var kept = [Bool](repeating: false, count: idx.count)
        var previous = false
        var w = 0
        for i in 0..<idx.count {
            while w < words.count && words[w].last < i { w += 1 }
            if w < words.count && words[w].first <= i { previous = keepWord[w] }
            kept[i] = previous
        }
        // hidden text running well past the printed column: it can't be trusted for the quote either
        let overruns = zip(boxes, keepWord).contains { $1 && $0.maxX > cols[mine].upperBound + 8 }
        guard kept.contains(true), kept.contains(false) || overruns else { return nil }
        let out = PDFSelection(document: doc)
        var pieces: [String] = []
        var i = 0
        while i < idx.count {
            guard kept[i] else { i += 1; continue }
            var j = i
            while j + 1 < idx.count && kept[j + 1] && idx[j + 1] == idx[j] + 1 { j += 1 }
            let range = NSRange(location: idx[i], length: idx[j] - idx[i] + 1)
            if let s = page.selection(for: range) { out.add(s) }
            pieces.append(text.substring(with: range))
            i = j + 1
        }
        var quote = pieces.joined(separator: " ").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // re-join words hyphenated across lines ("compo- sition"), as quotes read from a page are
        if let re = try? NSRegularExpression(pattern: "([a-z])- ([a-z])") {
            quote = re.stringByReplacingMatches(in: quote, range: NSRange(quote.startIndex..., in: quote), withTemplate: "$1$2")
        }
        return (out, cols[mine], quote)
    }

    /// The words printed between `a` and `b` in one column, read from the page's picture with Apple's text
    /// recognition. In such PDFs the hidden text sits in the wrong place, so it can't say where a passage starts and
    /// ends ("They" came out as "ey", "the day's lesson." as "th").
    static func printedText(on page: PDFPage, column: ClosedRange<CGFloat>, from a: NSPoint, to b: NSPoint) -> String? {
        let sameLine = abs(a.y - b.y) < 6
        let (s, e) = sameLine ? (a.x <= b.x ? (a, b) : (b, a)) : (a.y > b.y ? (a, b) : (b, a))
        let box = page.bounds(for: .mediaBox)
        let region = CGRect(x: column.lowerBound - 4, y: e.y - 30, width: column.upperBound - column.lowerBound + 8,
                            height: s.y - e.y + 60).intersection(box)
        guard page.rotation % 360 == 0, region.width > 20, region.height > 8 else { return nil }
        let scale: CGFloat = 3
        let w = Int(region.width * scale), h = Int(region.height * scale)
        guard w > 0, h > 0, w < 8000, h < 8000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -(region.minX - box.minX), y: -(region.minY - box.minY))
        page.draw(with: .mediaBox, to: ctx)
        guard let picture = ctx.makeImage() else { return nil }
        // Vision's boxes are fractions of the picture, from its bottom left: back to page coordinates
        func place(_ r: CGRect) -> CGRect {
            CGRect(x: region.minX + r.minX * region.width, y: region.minY + r.minY * region.height,
                   width: r.width * region.width, height: r.height * region.height)
        }
        let words = BookPhotos.recognise(CIImage(cgImage: picture)).flatMap { $0.words.map { (text: $0.text, box: place($0.box)) } }
        return passage(words, from: s, to: e)
    }

    /// From words read off the page: those from the one at `s` (top left) to the one at `e`, line by line.
    /// A drop cap (a big first letter beside the first lines) is joined to the word it begins.
    static func passage(_ found: [(text: String, box: CGRect)], from s: NSPoint, to e: NSPoint) -> String? {
        let all = found.filter { !$0.text.isEmpty && $0.box.height > 0 }
        guard !all.isEmpty else { return nil }
        let heights = all.map { $0.box.height }.sorted()
        let typical = heights[heights.count / 2]
        let isCap = { (w: (text: String, box: CGRect)) in w.box.height > typical * 1.8 && w.text.count <= 2 }
        let caps = all.filter(isCap)
        var rows: [[(text: String, box: CGRect)]] = []
        for w in all.filter({ !isCap($0) }).sorted(by: { $0.box.midY > $1.box.midY }) {
            if let i = rows.firstIndex(where: { abs($0[0].box.midY - w.box.midY) < typical * 0.5 }) { rows[i].append(w) }
            else { rows.append([w]) }
        }
        rows = rows.map { $0.sorted { $0.box.minX < $1.box.minX } }
        guard !rows.isEmpty else { return nil }
        func row(at p: NSPoint) -> Int {
            rows.indices.min { abs(rows[$0][0].box.midY - p.y) < abs(rows[$1][0].box.midY - p.y) } ?? 0
        }
        let r0 = row(at: s), r1 = row(at: e)
        guard r0 <= r1 else { return nil }
        var out: [String] = []
        for r in r0...r1 {
            for (i, w) in rows[r].enumerated() {
                if r == r0 && w.box.maxX <= s.x { continue }
                if r == r1 && w.box.minX >= e.x { continue }
                var t = w.text
                if i == 0, let cap = caps.first(where: { $0.box.maxX <= w.box.minX + 8 && $0.box.minY <= w.box.midY && $0.box.maxY >= w.box.midY }) {
                    t = cap.text + t
                }
                out.append(t)
            }
        }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }
}

/// One word of a scanned page as printed: its text and where it is on the page (page points, y up).
struct ScanWord { let text: String; let box: CGRect }
/// One printed line: its words left to right.
struct ScanLine { let words: [ScanWord]; let box: CGRect }
/// Where a selection runs on a scanned page: for each line, its first and last word.
struct ScanSpan { let line: Int; let first: Int; let last: Int }

/// A scanned page read from its picture with Apple's text recognition: the printed lines in reading order.
final class ScanPage {
    let lines: [ScanLine]
    /// drop caps (a big first letter beside the first line of a paragraph)
    let caps: [ScanWord]
    /// a typical word's height
    let typical: CGFloat
    /// a typical distance from one line to the next
    let pitch: CGFloat
    /// true when the PDF's own hidden text doesn't sit on the print (or there is none): then selecting and
    /// highlighting on this page go by `lines`
    let takeOver: Bool
    /// how many sampled words the hidden text has in the right place, of how many tried (for the log)
    let matched: Int, checked: Int
    init(lines: [ScanLine], caps: [ScanWord], typical: CGFloat, pitch: CGFloat, takeOver: Bool, matched: Int, checked: Int) {
        self.lines = lines; self.caps = caps; self.typical = typical; self.pitch = pitch
        self.takeOver = takeOver; self.matched = matched; self.checked = checked
    }
}

/// A selection made on a scanned page from its printed words.
struct ScanSelection {
    let page: PDFPage
    let scan: ScanPage
    let spans: [ScanSpan]
    let rects: [CGRect]
    let quote: String
}

/// Selecting and highlighting on scanned pages whose hidden text is in the wrong place.
/// In some scans (JSTOR's, for one) the invisible text runs wider than the print, so the Mac selects words other than
/// the ones under the pointer, joins lines of two columns, and puts highlights on the wrong words. On such pages the
/// app reads the page's picture itself and selects the printed words: the blue, the yellow and the quote all come
/// from where the words really are. Pages whose hidden text is right are left to the Mac, as before.
enum ScanText {
    // MARK: reading a page

    /// The biggest picture drawn on a page, in pixels (0 if none). Scans are one big picture per page.
    static func biggestImage(in dict: CGPDFDictionaryRef, depth: Int) -> Int {
        var res: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dict, "Resources", &res), let r = res else { return 0 }
        var xo: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(r, "XObject", &xo), let x = xo else { return 0 }
        var best = 0
        CGPDFDictionaryApplyBlock(x, { _, obj, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(obj, .stream, &stream), let s = stream, let sd = CGPDFStreamGetDictionary(s) else { return true }
            var sub: UnsafePointer<Int8>?
            guard CGPDFDictionaryGetName(sd, "Subtype", &sub), let name = sub else { return true }
            let kind = String(cString: name)
            if kind == "Image" {
                var w: CGPDFInteger = 0, h: CGPDFInteger = 0
                if CGPDFDictionaryGetInteger(sd, "Width", &w), CGPDFDictionaryGetInteger(sd, "Height", &h) {
                    best = max(best, Int(w) * Int(h))
                }
            } else if kind == "Form", depth < 2 {
                best = max(best, ScanText.biggestImage(in: sd, depth: depth + 1))
            }
            return true
        }, nil)
        return best
    }

    /// Worth reading from its picture: a page with a big picture on it, or with (almost) no text.
    static func mayBeScanned(_ page: PDFPage) -> Bool {
        if (page.string ?? "").filter({ !$0.isWhitespace }).count < 20 { return true }
        guard let dict = page.pageRef?.dictionary else { return false }
        return biggestImage(in: dict, depth: 0) >= 1_500_000
    }

    /// Letters and digits only, lower case, for comparing words read two ways.
    static func plain(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map { Character($0) })
    }

    /// The longest run of letters two strings share.
    static func shared(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var best = 0
        var prev = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            var cur = [Int](repeating: 0, count: y.count + 1)
            for j in 1...y.count where x[i - 1] == y[j - 1] {
                cur[j] = prev[j - 1] + 1
                best = max(best, cur[j])
            }
            prev = cur
        }
        return best
    }

    /// The page drawn in grey, for finding ink.
    struct Ink {
        let pixels: [UInt8]
        let width: Int, height: Int, row: Int
        let scale: CGFloat
        let box: CGRect
        /// pixel column / row of a page point (rows run from the top)
        func px(_ x: CGFloat) -> Int { Int(((x - box.minX) * scale).rounded(.down)) }
        func py(_ y: CGFloat) -> Int { height - 1 - Int(((y - box.minY) * scale).rounded(.down)) }
        func x(_ px: Int) -> CGFloat { box.minX + CGFloat(px) / scale }
        func y(_ py: Int) -> CGFloat { box.minY + CGFloat(height - 1 - py) / scale }
        func dark(_ c: Int, _ r: Int) -> Bool { c >= 0 && r >= 0 && c < width && r < height && pixels[r * row + c] < 128 }
        /// the box around the ink inside a page rectangle, if any
        func inkBox(in rect: CGRect) -> CGRect? {
            let c0 = max(0, px(rect.minX)), c1 = min(width - 1, px(rect.maxX))
            let r0 = max(0, py(rect.maxY)), r1 = min(height - 1, py(rect.minY))
            guard c1 > c0, r1 > r0 else { return nil }
            var minC = Int.max, maxC = -1, minR = Int.max, maxR = -1
            for r in r0...r1 {
                let base = r * row
                for c in c0...c1 where pixels[base + c] < 128 {
                    minC = min(minC, c); maxC = max(maxC, c); minR = min(minR, r); maxR = max(maxR, r)
                }
            }
            guard maxC >= 0 else { return nil }
            return CGRect(x: x(minC), y: y(maxR), width: CGFloat(maxC - minC + 1) / scale, height: CGFloat(maxR - minR + 1) / scale)
        }
    }

    /// Fits each word's box to its ink: runs of ink along the line, split at gaps as wide as a space. A run goes to the
    /// word whose box holds most of it; words given no run keep the box text recognition gave them.
    static func snap(_ words: [ScanWord], _ ink: Ink) -> [ScanWord] {
        guard let first = words.first else { return words }
        let line = words.dropFirst().reduce(first.box) { $0.union($1.box) }
        let c0 = max(0, ink.px(line.minX - 4)), c1 = min(ink.width - 1, ink.px(line.maxX + 4))
        let r0 = max(0, ink.py(line.maxY)), r1 = min(ink.height - 1, ink.py(line.minY))
        guard c1 > c0, r1 > r0 else { return words }
        var inked = [Bool](repeating: false, count: c1 - c0 + 1)
        for c in c0...c1 {
            for r in r0...r1 where ink.pixels[r * ink.row + c] < 128 { inked[c - c0] = true; break }
        }
        let gap = max(2, Int(line.height * 0.15 * ink.scale))
        var runs: [(CGFloat, CGFloat)] = []
        var start: Int? = nil, last = 0
        for i in 0..<inked.count where inked[i] {
            if let s = start, i - last > gap { runs.append((ink.x(c0 + s), ink.x(c0 + last + 1))); start = i }
            else if start == nil { start = i }
            last = i
        }
        if let s = start { runs.append((ink.x(c0 + s), ink.x(c0 + last + 1))) }
        return words.map { w in
            var lo = CGFloat.greatestFiniteMagnitude, hi = -CGFloat.greatestFiniteMagnitude
            for (a, b) in runs {
                let inside = min(b, w.box.maxX) - max(a, w.box.minX)
                if inside >= (b - a) * 0.6 { lo = min(lo, a); hi = max(hi, b) }
            }
            guard hi > lo else { return w }
            return ScanWord(text: w.text, box: CGRect(x: lo, y: w.box.minY, width: hi - lo, height: w.box.height))
        }
    }

    /// Lines in reading order from the lines text recognition found. A line that jumps a wide gap (a line of each of two
    /// columns read as one) is split. Lines are gathered into blocks (lines of one column, one under the next), and
    /// blocks are read column by column, top to bottom.
    static func layout(_ raw: [[ScanWord]]) -> (lines: [ScanLine], caps: [ScanWord], typical: CGFloat, pitch: CGFloat) {
        let all = raw.joined().filter { !$0.text.isEmpty && $0.box.height > 0 }
        guard !all.isEmpty else { return ([], [], 0, 0) }
        let heights = all.map { $0.box.height }.sorted()
        let h = heights[heights.count / 2]
        let isCap = { (w: ScanWord) in w.box.height > h * 1.8 && w.text.count == 1 && w.text.first?.isLetter == true }
        let caps = all.filter(isCap)
        var lines: [ScanLine] = []
        for l in raw {
            let ws = l.filter { !$0.text.isEmpty && $0.box.height > 0 && !isCap($0) }.sorted { $0.box.minX < $1.box.minX }
            var cur: [ScanWord] = []
            func close() {
                guard let f = cur.first else { return }
                lines.append(ScanLine(words: cur, box: cur.dropFirst().reduce(f.box) { $0.union($1.box) }))
                cur = []
            }
            for w in ws {
                if let p = cur.last, w.box.minX - p.box.maxX > max(h * 1.2, 8) { close() }
                cur.append(w)
            }
            close()
        }
        lines.sort { $0.box.maxY > $1.box.maxY }
        func across(_ a: CGRect, _ b: CGRect) -> CGFloat { min(a.maxX, b.maxX) - max(a.minX, b.minX) }
        var blocks: [[ScanLine]] = []
        for l in lines {
            var best: Int? = nil, bestGap = CGFloat.greatestFiniteMagnitude
            for (i, b) in blocks.enumerated() {
                guard let last = b.last, across(l.box, last.box) >= 0.5 * min(l.box.width, last.box.width) else { continue }
                let gap = last.box.minY - l.box.maxY
                if gap >= -0.5 * h, gap <= 1.6 * h, gap < bestGap { best = i; bestGap = gap }
            }
            if let i = best { blocks[i].append(l) } else { blocks.append([l]) }
        }
        let boxes = blocks.map { b in b.dropFirst().reduce(b[0].box) { $0.union($1.box) } }
        let n = blocks.count
        // a block comes before another below it in the same column, and before any block wholly to its right
        var after = [[Int]](repeating: [], count: n)
        var waiting = [Int](repeating: 0, count: n)
        for i in 0..<n {
            for j in 0..<n where i != j {
                let a = boxes[i], b = boxes[j]
                let ov = across(a, b)
                let first = ov >= 0.5 * min(a.width, b.width) ? a.midY > b.midY : (ov <= 0 && a.maxX <= b.minX + 5)
                if first { after[i].append(j); waiting[j] += 1 }
            }
        }
        var order: [Int] = []
        var done = [Bool](repeating: false, count: n)
        func rank(_ i: Int) -> (Int, CGFloat) { (Int((boxes[i].minX / 20).rounded()), -boxes[i].maxY) }
        while order.count < n {
            var ready = (0..<n).filter { !done[$0] && waiting[$0] == 0 }
            if ready.isEmpty { ready = (0..<n).filter { !done[$0] } }
            guard let i = ready.min(by: { rank($0) < rank($1) }) else { break }
            done[i] = true
            order.append(i)
            for j in after[i] { waiting[j] -= 1 }
        }
        // line to line, within blocks
        var steps: [CGFloat] = []
        for b in blocks where b.count > 1 {
            for k in 1..<b.count { steps.append(b[k - 1].box.midY - b[k].box.midY) }
        }
        steps.sort()
        let pitch = steps.isEmpty ? h * 1.25 : steps[steps.count / 2]
        return (order.flatMap { blocks[$0] }, caps, h, pitch)
    }

    /// A drop cap found from the ink, beside a first line that's set in from the lines under it, read on its own.
    static func inkCaps(_ lines: [ScanLine], _ h: CGFloat, _ ink: Ink, _ picture: CGImage, known: [ScanWord],
                        hidden: (CGRect) -> String) -> [ScanWord] {
        var out: [ScanWord] = []
        for (i, l) in lines.enumerated() {
            if known.contains(where: { $0.box.maxX <= l.box.minX + 8 && $0.box.minY <= l.box.maxY && $0.box.maxY >= l.box.minY }) { continue }
            // nothing just above it in its column (it starts a paragraph)
            let above = lines.contains { o in
                o.box.minY > l.box.maxY - 1 && o.box.minY - l.box.maxY < 1.6 * h
                    && min(o.box.maxX, l.box.maxX) - max(o.box.minX, l.box.minX) > 0.5 * min(o.box.width, l.box.width)
            }
            guard !above else { continue }
            // a line under it starts well to the left
            let back = lines[(i + 1)..<min(lines.count, i + 5)].first { o in
                o.box.midY < l.box.midY - 0.5 * h && l.box.minY - o.box.maxY < 4 * h && o.box.maxX > l.box.minX && o.box.minX < l.box.minX - 2 * h
            }
            // (text recognition's line boxes are roomy: the line's ink says where its print really stops)
            guard let under = back, let underInk = ink.inkBox(in: under.box) else { continue }
            // the cap: ink left of the line, above the line that starts at the margin, and its top may reach over the line
            let edge = l.box.minX - 0.3 * h
            let left = CGRect(x: under.box.minX - 2, y: underInk.maxY + 0.5, width: edge - (under.box.minX - 2), height: l.box.maxY + 5 * h - underInk.maxY)
            guard left.width > h, var blob = ink.inkBox(in: left),
                  blob.height >= 1.8 * h, blob.width >= 0.4 * h, blob.minY <= l.box.maxY, blob.maxY >= l.box.minY else { continue }
            let over = CGRect(x: edge, y: l.box.maxY + 0.5, width: 3 * h, height: 5 * h)
            if let top = ink.inkBox(in: over), top.minX <= blob.maxX + 1.5, top.minY < blob.maxY { blob = blob.union(top) }
            guard !lines.indices.contains(where: { $0 != i && lines[$0].box.insetBy(dx: 1, dy: lines[$0].box.height * 0.25).intersects(blob) }) else { continue }
            // the letter alone on white (the line's own words left out)
            func allowed(_ c: Int, _ r: Int) -> Bool {
                let x = ink.x(c), y = ink.y(r)
                return blob.insetBy(dx: -0.5, dy: -0.5).contains(CGPoint(x: x, y: y)) && (x < edge || y > l.box.maxY + 0.5)
            }
            let c0 = ink.px(blob.minX) - 1, c1 = ink.px(blob.maxX) + 1, r0 = ink.py(blob.maxY) - 1, r1 = ink.py(blob.minY) + 1
            let pad = max(8, (r1 - r0) * 3 / 5)
            let cw = c1 - c0 + 1 + 2 * pad, ch = r1 - r0 + 1 + 2 * pad
            guard cw > 4, ch > 4, cw < 2000, ch < 2000 else { continue }
            var letter = [UInt8](repeating: 255, count: cw * ch)
            for r in r0...r1 {
                for c in c0...c1 where ink.dark(c, r) && allowed(c, r) {
                    letter[(r - r0 + pad) * cw + (c - c0 + pad)] = 0
                }
            }
            guard let provider = CGDataProvider(data: Data(letter) as CFData),
                  let piece = CGImage(width: cw, height: ch, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: cw,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: piece, options: [:]).perform([request])
            let read = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Vision may not read a lone letter: then the PDF's own hidden text, whose lines start in the right place
            var letter1 = read
            if !((1...2).contains(read.count) && read.allSatisfy({ $0.isLetter })) {
                let under = hidden(blob).trimmingCharacters(in: .whitespacesAndNewlines)
                letter1 = under.first.map { String($0) } ?? ""
            }
            guard letter1.count >= 1, letter1.count <= 2, letter1.allSatisfy({ $0.isLetter && $0.isUppercase }) else { continue }
            out.append(ScanWord(text: letter1, box: blob))
        }
        return out
    }

    /// Reads a page from its picture and checks whether its hidden text sits on the print. nil for pages that aren't
    /// scans (or can't be read). Slow (about a second): use `page(_:)`, which keeps the result.
    static func read(_ page: PDFPage) -> ScanPage? {
        guard page.rotation % 360 == 0, mayBeScanned(page) else { return nil }
        let box = page.bounds(for: .mediaBox)
        guard box.width > 50, box.height > 50 else { return nil }
        let scale = min(3, 3000 / max(box.width, box.height))
        let w = Int(box.width * scale), hgt = Int(box.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: hgt, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: hgt))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        page.draw(with: .mediaBox, to: ctx)
        guard let picture = ctx.makeImage(), let data = ctx.data else { return nil }
        let row = ctx.bytesPerRow
        let ink = Ink(pixels: Array(UnsafeBufferPointer(start: data.bindMemory(to: UInt8.self, capacity: row * hgt), count: row * hgt)),
                      width: w, height: hgt, row: row, scale: scale, box: box)
        // Vision's boxes are fractions of the picture, from its bottom left
        func place(_ r: CGRect) -> CGRect {
            CGRect(x: box.minX + r.minX * box.width, y: box.minY + r.minY * box.height, width: r.width * box.width, height: r.height * box.height)
        }
        let raw = BookPhotos.recognise(CIImage(cgImage: picture)).map { line in
            snap(line.words.map { ScanWord(text: $0.text, box: place($0.box)) }, ink)
        }
        let found = layout(raw)
        guard !found.lines.isEmpty else { return nil }
        let caps = found.caps + inkCaps(found.lines, found.typical, ink, picture, known: found.caps,
                                        hidden: { page.selection(for: $0)?.string ?? "" })
        // does the Mac's hidden text have these words where they're printed?
        let longWords = found.lines.flatMap { $0.words }.filter { plain($0.text).count >= 5 }
        let step = max(1, longWords.count / 40)
        var matched = 0, checked = 0
        for k in stride(from: 0, to: longWords.count, by: step) {
            let word = longWords[k]
            let want = plain(word.text)
            let got = plain(page.selection(for: word.box.insetBy(dx: 0.5, dy: word.box.height * 0.25))?.string ?? "")
            checked += 1
            if got.contains(want) || shared(want, got) * 10 >= want.count * 7 { matched += 1 }
        }
        let noText = (page.string ?? "").filter({ !$0.isWhitespace }).count < 20
        let takeOver = noText || (checked >= 8 && matched * 10 < checked * 6)
        return ScanPage(lines: found.lines, caps: caps, typical: found.typical, pitch: found.pitch, takeOver: takeOver, matched: matched, checked: checked)
    }

    // MARK: kept per page

    private static let kept = NSMapTable<PDFPage, ScanPage>.weakToStrongObjects()
    private static let notScanned = NSHashTable<PDFPage>.weakObjects()
    private static var reading = Set<ObjectIdentifier>()
    private static let queue = DispatchQueue(label: "pdfsearch.scantext", qos: .userInitiated)
    /// a second copy of the open PDF, so pages can be read off the main thread without touching the one on screen
    private static var copy: (url: URL, doc: PDFDocument)?

    /// The page as read (from memory, or read now). Main thread. nil when it isn't a scan.
    static func page(_ page: PDFPage) -> ScanPage? {
        if let s = kept.object(forKey: page) { return s }
        if notScanned.contains(page) { return nil }
        let s = ScanText.read(page)
        store(s, for: page)
        return s
    }

    private static func store(_ s: ScanPage?, for page: PDFPage) {
        if let s = s { kept.setObject(s, forKey: page) } else { notScanned.add(page) }
    }

    /// Reads a page in the background, so it's ready by the time you drag on it. Main thread.
    static func prepare(_ page: PDFPage) {
        guard kept.object(forKey: page) == nil, !notScanned.contains(page), !reading.contains(ObjectIdentifier(page)),
              let doc = page.document, let url = doc.documentURL else { return }
        let index = doc.index(for: page)
        reading.insert(ObjectIdentifier(page))
        queue.async { [weak page] in
            if ScanText.copy?.url != url {
                ScanText.copy = nil
                if let d = PDFDocument(url: url) { ScanText.copy = (url: url, doc: d) }
            }
            // the copy's own highlights aren't drawn (no AppKit drawing off the main thread; the words are what matter)
            let copyPage = ScanText.copy?.doc.page(at: index)
            copyPage?.displaysAnnotations = false
            let s = copyPage.flatMap { ScanText.read($0) }
            DispatchQueue.main.async {
                guard let page = page else { return }
                ScanText.reading.remove(ObjectIdentifier(page))
                if ScanText.kept.object(forKey: page) == nil && !ScanText.notScanned.contains(page) { ScanText.store(s, for: page) }
            }
        }
    }

    // MARK: selecting

    /// The line a point is on (or nearest to), or the line a drop cap under the point begins.
    static func locate(_ s: ScanPage, _ p: CGPoint) -> (line: Int, cap: Bool)? {
        guard !s.lines.isEmpty else { return nil }
        for c in s.caps where c.box.insetBy(dx: -2, dy: -2).contains(p) {
            if let k = capLine(s, c) { return (k, true) }
        }
        func dx(_ b: CGRect) -> CGFloat { max(b.minX - p.x, 0, p.x - b.maxX) }
        func dy(_ b: CGRect) -> CGFloat { max(b.minY - p.y, 0, p.y - b.maxY) }
        let row = s.lines.indices.filter { s.lines[$0].box.minY - 1 <= p.y && p.y <= s.lines[$0].box.maxY + 1 }
        if let k = row.min(by: { dx(s.lines[$0].box) < dx(s.lines[$1].box) }) { return (k, false) }
        guard let k = s.lines.indices.min(by: { dy(s.lines[$0].box) * 4 + dx(s.lines[$0].box) < dy(s.lines[$1].box) * 4 + dx(s.lines[$1].box) })
        else { return nil }
        return (k, false)
    }

    /// The line a drop cap begins: the top line just right of it.
    static func capLine(_ s: ScanPage, _ c: ScanWord) -> Int? {
        let near = s.lines.indices.filter { i in
            let b = s.lines[i].box
            return b.minX >= c.box.maxX - 8 && b.minX <= c.box.maxX + s.typical * 3 && b.maxY >= c.box.minY && b.minY <= c.box.maxY
                && c.box.height > min(b.height, s.pitch) * 1.6
        }
        return near.max { s.lines[$0].box.maxY < s.lines[$1].box.maxY }
    }

    static func cap(_ s: ScanPage, line: Int) -> ScanWord? { s.caps.first { capLine(s, $0) == line } }

    /// The words from the one at `a` to the one at `b`, in reading order (either way round), whole words only.
    static func select(_ s: ScanPage, from a: CGPoint, to b: CGPoint) -> [ScanSpan] {
        guard var la = locate(s, a), var lb = locate(s, b) else { return [] }
        var a = a, b = b
        if la.line > lb.line || (la.line == lb.line && a.x > b.x && !la.cap) { swap(&la, &lb); swap(&a, &b) }
        let lines = s.lines
        // the first word: the one under the start or the next one to its right (past the end: the next line)
        var start = (line: la.line, word: 0)
        if !la.cap {
            if let k = lines[la.line].words.firstIndex(where: { $0.box.maxX >= a.x }) { start.word = k }
            else if la.line + 1 < lines.count { start = (la.line + 1, 0) }
            else { start.word = lines[la.line].words.count - 1 }
        }
        // the last word: the one under the end or the last one to its left (before the start: the line before)
        var end = (line: lb.line, word: 0)
        if !lb.cap {
            if let k = lines[lb.line].words.lastIndex(where: { $0.box.minX <= b.x }) { end.word = k }
            else if lb.line > 0 { end = (lb.line - 1, lines[lb.line - 1].words.count - 1) }
        }
        guard start.line < end.line || (start.line == end.line && start.word <= end.word) else { return [] }
        var out: [ScanSpan] = []
        for i in start.line...end.line {
            let first = i == start.line ? start.word : 0
            let last = i == end.line ? end.word : lines[i].words.count - 1
            if first <= last { out.append(ScanSpan(line: i, first: first, last: last)) }
        }
        return out
    }

    /// One rectangle per line, round the selected words (and a drop cap the selection starts with).
    static func rects(_ s: ScanPage, _ spans: [ScanSpan]) -> [CGRect] {
        spans.map { sp in
            let l = s.lines[sp.line]
            var x0 = l.words[sp.first].box.minX
            let x1 = l.words[sp.last].box.maxX
            if sp.first == 0, let c = cap(s, line: sp.line) { x0 = min(x0, c.box.minX) }
            // as tall as the line, but no taller than the step to the next line, so lines don't overlap
            let half = (s.pitch > 0 ? min(l.box.height, s.pitch) : l.box.height) / 2
            return CGRect(x: x0 - 1, y: l.box.midY - half, width: x1 - x0 + 2, height: half * 2)
        }
    }

    /// The selected words as one quote: a drop cap joined to its word, words broken across lines ("instru- ment") joined.
    static func quote(_ s: ScanPage, _ spans: [ScanSpan]) -> String {
        var out: [String] = []
        for sp in spans {
            var words = s.lines[sp.line].words[sp.first...sp.last].map { $0.text }
            if sp.first == 0, let c = cap(s, line: sp.line), !words.isEmpty { words[0] = c.text + words[0] }
            for (k, w) in words.enumerated() {
                if k == 0, let p = out.last, p.count > 1, p.hasSuffix("-"), p.dropLast().last?.isLetter == true,
                   w.first?.isLowercase == true {
                    out[out.count - 1] = String(p.dropLast()) + w
                } else {
                    out.append(w)
                }
            }
        }
        return out.joined(separator: " ")
    }

    /// The words under a highlight's line boxes (for a highlight joined to an older one), in reading order.
    static func spans(_ s: ScanPage, under rects: [CGRect]) -> [ScanSpan] {
        var out: [ScanSpan] = []
        for (i, l) in s.lines.enumerated() {
            let inside = l.words.indices.filter { k in
                let c = CGPoint(x: l.words[k].box.midX, y: l.words[k].box.midY)
                return rects.contains { $0.insetBy(dx: -1, dy: -1).contains(c) }
            }
            if let f = inside.first, let e = inside.last { out.append(ScanSpan(line: i, first: f, last: e)) }
        }
        return out
    }
}

/// A view laid over the PDF that never takes clicks (the blue of a selection on a scanned page).
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class HighlightingPDFView: PDFView {
    var onHighlightAndNote: ((PDFSelection, HighlightLevel) -> Void)?
    var onRemove: ((PDFAnnotation) -> Void)?
    var onEditNote: ((PDFAnnotation) -> Void)?
    var onSetLevel: ((PDFAnnotation, HighlightLevel) -> Void)?

    static func isHighlight(_ a: PDFAnnotation) -> Bool {
        (a.type ?? "").replacingOccurrences(of: "/", with: "") == "Highlight"
    }

    /// A selection made on a scanned page from its printed words (see ScanText); nil otherwise.
    private(set) var scanSelection: ScanSelection?
    /// told when a scanned-page selection starts or ends (true = there is one)
    var onScanSelection: ((Bool) -> Void)?
    private var scanViews: [PassThroughView] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        watchPages()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        watchPages()
    }

    /// Scanned pages are read in the background as they come into view, so a drag on them needn't wait.
    private func watchPages() {
        // queue nil: delivered on the posting thread (the main one). A main-queue observer can deadlock when PDFKit
        // posts while the app is still starting; the work is put off to the next turn of the main loop instead.
        let nc = NotificationCenter.default
        _ = nc.addObserver(forName: .PDFViewPageChanged, object: self, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.prepareScans() }
        }
        _ = nc.addObserver(forName: .PDFViewDocumentChanged, object: self, queue: nil) { [weak self] _ in
            DispatchQueue.main.async {
                self?.setScanSelection(nil)
                self?.prepareScans()
            }
        }
        _ = nc.addObserver(forName: .PDFViewScaleChanged, object: self, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.placeScanViews() }
        }
        _ = nc.addObserver(forName: NSView.frameDidChangeNotification, object: self, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.placeScanViews() }
        }
    }

    private var prepareWork: DispatchWorkItem?
    /// Reads the page in view and its neighbours, once scrolling has paused for a moment.
    private func prepareScans() {
        prepareWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.prepareNow() }
        prepareWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
    private func prepareNow() {
        guard let doc = document, let page = currentPage else { return }
        let i = doc.index(for: page)
        for k in [i, i + 1, i - 1] where k >= 0 && k < doc.pageCount {
            if let p = doc.page(at: k) { ScanText.prepare(p) }
        }
    }

    /// Shows (or clears) a scanned-page selection, drawn as blue boxes over the page.
    func setScanSelection(_ sel: ScanSelection?) {
        let had = scanSelection != nil
        scanSelection = sel
        placeScanViews()
        if had != (sel != nil) { onScanSelection?(sel != nil) }
    }

    private func placeScanViews() {
        guard let docView = documentView, let sel = scanSelection, sel.page.document === document else {
            scanViews.forEach { $0.removeFromSuperview() }
            scanViews = []
            return
        }
        while scanViews.count < sel.rects.count {
            let v = PassThroughView(frame: .zero)
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.selectedTextBackgroundColor.withAlphaComponent(0.45).cgColor
            scanViews.append(v)
        }
        while scanViews.count > sel.rects.count { scanViews.removeLast().removeFromSuperview() }
        for (v, r) in zip(scanViews, sel.rects) {
            v.frame = docView.convert(convert(r, from: sel.page), from: self)
            // on top of the page (PDFKit adds page views as you scroll)
            v.removeFromSuperview()
            docView.addSubview(v)
        }
    }

    /// The scanned page under a window point, if it's one whose selecting the app does itself.
    private func scanPage(at windowPoint: NSPoint) -> (page: PDFPage, point: NSPoint, scan: ScanPage)? {
        guard let hit = pagePoint(windowPoint), let scan = ScanText.page(hit.page), scan.takeOver else { return nil }
        return (hit.page, hit.point, scan)
    }

    /// A drag on a scanned page with misplaced hidden text: select the printed words between the drag's ends.
    /// A click without a drag goes to PDFKit as usual (links, clicking a highlight).
    private func dragOnScan(_ down: NSEvent, _ start: (page: PDFPage, point: NSPoint, scan: ScanPage)) {
        guard let w = window else { return }
        var moved = false
        func show(_ e: NSEvent) {
            let p = convert(convert(e.locationInWindow, from: nil), to: start.page)
            let spans = ScanText.select(start.scan, from: start.point, to: p)
            if spans.isEmpty { setScanSelection(nil); return }
            setScanSelection(ScanSelection(page: start.page, scan: start.scan, spans: spans,
                                           rects: ScanText.rects(start.scan, spans), quote: ScanText.quote(start.scan, spans)))
        }
        while let e = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseDragged {
                if !moved {
                    let dx = e.locationInWindow.x - down.locationInWindow.x, dy = e.locationInWindow.y - down.locationInWindow.y
                    if dx * dx + dy * dy < 9 { continue }
                    moved = true
                }
                _ = documentView?.autoscroll(with: e)
                show(e)
            } else {
                if moved { show(e); return }
                // just a click: hand it to PDFKit
                w.postEvent(e, atStart: true)
                super.mouseDown(with: down)
                return
            }
        }
    }

    /// where the last drag started, for keeping a selection to one column
    private var dragStart: (page: PDFPage, point: NSPoint)?
    /// set when a selection was kept to one column: its highlight stops at the column's edges and keeps this quote
    private(set) var columnCut: (text: String, page: PDFPage, edges: ClosedRange<CGFloat>, quote: String, from: NSPoint, to: NSPoint)?

    private func pagePoint(_ windowPoint: NSPoint) -> (page: PDFPage, point: NSPoint)? {
        let p = convert(windowPoint, from: nil)
        guard let page = page(for: p, nearest: true) else { return nil }
        return (page, convert(p, to: page))
    }

    override func mouseDown(with event: NSEvent) {
        setScanSelection(nil)
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
           let start = scanPage(at: event.locationInWindow) {
            let onLink = start.page.annotations.contains {
                ($0.type ?? "").replacingOccurrences(of: "/", with: "") == "Link" && $0.bounds.contains(start.point)
            }
            if !onLink {
                // PDFKit would take the keyboard on a click; it doesn't see this one, so take it here (for H, ⌘C)
                window?.makeFirstResponder(self)
                clearSelection()
                dragStart = nil
                columnCut = nil
                dragOnScan(event, start)
                return
            }
        }
        // a double click on such a page selects the printed word under it, a triple click its line
        if event.clickCount == 2 || event.clickCount == 3, let at = scanPage(at: event.locationInWindow),
           let hit = ScanText.locate(at.scan, at.point), !hit.cap {
            let line = at.scan.lines[hit.line]
            let spans = event.clickCount == 3 ? [ScanSpan(line: hit.line, first: 0, last: line.words.count - 1)]
                                              : ScanText.select(at.scan, from: at.point, to: at.point)
            if !spans.isEmpty {
                window?.makeFirstResponder(self)
                clearSelection()
                setScanSelection(ScanSelection(page: at.page, scan: at.scan, spans: spans,
                                               rects: ScanText.rects(at.scan, spans), quote: ScanText.quote(at.scan, spans)))
                return
            }
        }
        // shift-click extends a selection on purpose, maybe into the next column: leave that alone
        dragStart = event.modifierFlags.contains(.shift) ? nil : pagePoint(event.locationInWindow)
        columnCut = nil
        super.mouseDown(with: event)
        // PDFView may follow the whole drag inside mouseDown; if the button is already up, the selection is final
        if NSEvent.pressedMouseButtons & 1 == 0, let w = window { keepToOneColumn(end: pagePoint(w.mouseLocationOutsideOfEventStream)) }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        keepToOneColumn(end: pagePoint(event.locationInWindow))
    }

    /// A drag that starts and ends in the same column selects only that column (see ColumnGuard).
    private func keepToOneColumn(end: (page: PDFPage, point: NSPoint)?) {
        guard let start = dragStart, let end = end, start.page == end.page, let sel = currentSelection,
              let cut = ColumnGuard.cut(sel, on: start.page, from: start.point, to: end.point) else { return }
        columnCut = (cut.selection.string ?? "", start.page, cut.edges, cut.quote, start.point, end.point)
        setCurrentSelection(cut.selection, animate: false)
    }

    /// H highlights the selected text (as Interesting; tick Essential on its card to change that).
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "h", scanSelection != nil {
            onHighlightAndNote?(PDFSelection(document: document ?? PDFDocument()), .interesting)
            return
        }
        if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "h",
           let sel = currentSelection, let t = sel.string, t.contains(where: { !$0.isWhitespace }) {
            onHighlightAndNote?(sel, .interesting)
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        var extra: [NSMenuItem] = []
        if scanSelection != nil || (currentSelection?.string ?? "").contains(where: { !$0.isWhitespace }) {
            let item = NSMenuItem(title: "Highlight", action: #selector(noteSelectionItem(_:)), keyEquivalent: "")
            item.target = self
            extra.append(item)
        }
        let pt = convert(event.locationInWindow, from: nil)
        if let page = page(for: pt, nearest: false) {
            let pagePoint = convert(pt, to: page)
            if let ann = page.annotation(at: pagePoint), Marginalia.isMarkup(ann) {
                let edit = NSMenuItem(title: (ann.contents ?? "").isEmpty ? "Add a Note" : "Edit Note",
                                      action: #selector(editNoteItem(_:)), keyEquivalent: "")
                edit.target = self
                edit.representedObject = ann
                extra.append(edit)
                if let level = HighlightLevel.of(ann) {
                    let other: HighlightLevel = level == .essential ? .interesting : .essential
                    let mark = NSMenuItem(title: "Mark as \(other.name)", action: #selector(setLevelItem(_:)), keyEquivalent: "")
                    mark.target = self
                    mark.representedObject = [ann, other.rawValue] as [Any]
                    extra.append(mark)
                }
                let item = NSMenuItem(title: "Remove Highlight", action: #selector(removeHighlightItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ann
                extra.append(item)
            }
        }
        if !extra.isEmpty {
            menu.insertItem(.separator(), at: 0)
            for item in extra.reversed() { menu.insertItem(item, at: 0) }
        }
        return menu
    }

    @objc private func removeHighlightItem(_ sender: NSMenuItem) {
        if let ann = sender.representedObject as? PDFAnnotation { onRemove?(ann) }
    }
    @objc private func noteSelectionItem(_ sender: NSMenuItem) {
        let level = HighlightLevel(rawValue: sender.representedObject as? String ?? "") ?? .interesting
        if scanSelection != nil { onHighlightAndNote?(PDFSelection(document: document ?? PDFDocument()), level) }
        else if let sel = currentSelection { onHighlightAndNote?(sel, level) }
    }

    /// ⌘C on a scanned page copies the printed words selected.
    @objc override func copy(_ sender: Any?) {
        guard let sel = scanSelection else { super.copy(sender); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sel.quote, forType: .string)
    }
    @objc private func setLevelItem(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [Any], pair.count == 2,
              let ann = pair[0] as? PDFAnnotation, let raw = pair[1] as? String,
              let level = HighlightLevel(rawValue: raw) else { return }
        onSetLevel?(ann, level)
    }
    @objc private func editNoteItem(_ sender: NSMenuItem) {
        if let ann = sender.representedObject as? PDFAnnotation { onEditNote?(ann) }
    }
}

/// 2.25: View ▸ Back (⌘[) and Forward (⌘]) between papers, as in a web browser. A place is a paper and the page
/// you were on (1-based). Only papers you read for a few seconds go on Back (`Viewer.dwellSeconds`). Opening a paper
/// yourself clears Forward. Plain Swift, so --selftest can check it.
struct ViewHistory {
    struct Place: Equatable {
        let path: String
        var page: Int
    }
    private(set) var back: [Place] = []
    private(set) var forward: [Place] = []
    static let limit = 50

    /// You opened another paper (not with Back or Forward). `left`: the paper you left, if you'd read it.
    mutating func opened(leaving left: Place?) {
        if let l = left { ViewHistory.push(l, on: &back) }
        forward.removeAll()
    }

    /// ⌘[: where to go, or nil. The paper on screen (`here`) goes on Forward.
    mutating func goBack(from here: Place?) -> Place? {
        while let last = back.last, last.path == here?.path { back.removeLast() }   // the paper already on screen
        guard let to = back.popLast() else { return nil }
        if let h = here { ViewHistory.push(h, on: &forward) }
        return to
    }

    /// ⌘]: where to go, or nil. The paper on screen goes back on Back.
    mutating func goForward(from here: Place?) -> Place? {
        while let last = forward.last, last.path == here?.path { forward.removeLast() }
        guard let to = forward.popLast() else { return nil }
        if let h = here { ViewHistory.push(h, on: &back) }
        return to
    }

    func canGoBack(from path: String?) -> Bool { back.contains { $0.path != path } }
    func canGoForward(from path: String?) -> Bool { forward.contains { $0.path != path } }

    /// the same paper twice in a row is kept once, at its latest page; the oldest go past `limit`
    private static func push(_ p: Place, on list: inout [Place]) {
        if list.last?.path == p.path { list[list.count - 1] = p } else { list.append(p) }
        if list.count > ViewHistory.limit { list.removeFirst(list.count - ViewHistory.limit) }
    }
}

final class Viewer: ObservableObject {
    /// the app's one viewer, so menu commands and background work can reach it
    private(set) static weak var current: Viewer?
    let pdfView: HighlightingPDFView = {
        let v = HighlightingPDFView()
        v.autoScales = false   // we manage zoom ourselves so a pinch-zoom sticks
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        return v
    }()
    @Published private(set) var path: String? {
        didSet {
            PrintedPages.setOpen(path)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let l = self.currentPageLabel ?? ""
                if l != self.pageLabel { self.pageLabel = l }
            }
        }
    }
    @Published private(set) var title = "PDF Search"
    @Published private(set) var matchCount = 0
    @Published private(set) var matchIndex = 0
    @Published private(set) var missing = false
    private var selections: [PDFSelection] = []
    private var gen = 0
    private let queue = DispatchQueue(label: "pdfsearch.viewer", qos: .userInitiated)
    /// The zoom the user chose by pinching / ⌘+ / ⌘−. nil = fit to window.
    private var userScale: CGFloat?
    private var settingScale = false
    /// on the Writing side the PDF view is out of the window; zoom and frame changes then aren't the reader's
    private var parked = false
    /// the words marked in the PDF on screen
    private(set) var shownTerms: [String] = []
    /// where the reader was (page, place on it, zoom) when Writing was opened: put back on return
    private var parkedPlace: (dest: PDFDestination, scale: CGFloat, userScale: CGFloat?)?
    private var observers: [NSObjectProtocol] = []
    private var mouseMonitor: Any?

    private var unsaved = false
    private var saveWork: DispatchWorkItem?
    /// pages were added, removed or moved: the next save writes the whole PDF from the window, as before 2.16.3
    private var needsFullSave = false
    /// saves run here, one at a time, each on its own copy of the PDF (see `SavedMarks`)
    static let saveQ = DispatchQueue(label: "pdfsearch.save", qos: .userInitiated)
    /// saves not finished yet, by path (main thread only)
    private static var pending: [String: Int] = [:]
    /// highlights / notes in the open PDF, in page order (shown in the margin column)
    @Published private(set) var notes: [MarginNote] = []
    /// the note card to scroll to and put the cursor in
    @Published var focusNoteID: ObjectIdentifier?
    /// the note card to scroll to and outline, without taking the keyboard (a My Notes result)
    @Published var spotlightNoteID: ObjectIdentifier?
    /// true while text is selected in the PDF (shows the Highlight button)
    @Published private(set) var hasSelection = false
    /// notes about the whole paper (stored in the PDF as a page-1 note starting with "Summary")
    @Published private(set) var summary = ""
    /// bumped each time a document finishes loading (resets the summary box)
    @Published private(set) var docGen = 0
    /// 2.28: the printed number of the page on screen ("" for a saved web page), for Cite This Page
    @Published private(set) var pageLabel = ""
    /// the same, worked out now; nil when no PDF is showing
    var currentPageLabel: String? {
        guard path != nil, let doc = pdfView.document, let page = pdfView.currentPage else { return nil }
        return PageLabels.label(of: page, index: doc.index(for: page))
    }

    // 2.25: papers you've looked at (Search in ▸ Recently Viewed) and Back / Forward between them
    /// a paper counts as looked at once it has been on screen this long, so arrowing down the results doesn't
    /// fill Recently Viewed or Back with papers you only passed through
    static let dwellSeconds = 5.0
    private var history = ViewHistory()
    /// the paper on screen has counted as looked at (its page is written down when you leave it)
    private var counted = false
    private var dwellWork: DispatchWorkItem?
    /// the PDF whose pages are in the view (`path` changes first; the PDF follows once loaded)
    private var loadedPath: String?

    /// the page on screen, 1-based (0: none, or the PDF asked for isn't loaded yet)
    var pageNumber: Int {
        guard let p = path, p == loadedPath, let doc = pdfView.document, let page = pdfView.currentPage else { return 0 }
        return doc.index(for: page) + 1
    }

    init() {
        Viewer.current = self
        let nc = NotificationCenter.default
        // Any zoom we didn't set ourselves came from the user: remember it.
        observers.append(nc.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: nil) { [weak self] _ in
            guard let self = self, !self.settingScale, !self.parked, self.pdfView.window != nil, self.pdfView.document != nil else { return }
            self.userScale = self.pdfView.scaleFactor
        })
        // While nothing has been zoomed, keep the page fitted when the window or sidebar changes size.
        pdfView.postsFrameChangedNotifications = true
        observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: pdfView, queue: nil) { [weak self] _ in
            guard let self = self, self.userScale == nil, !self.parked, self.pdfView.window != nil else { return }
            self.applyScale()
        })
        observers.append(nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.flushSave()
            _ = self?.leave(wait: true)      // the page you were on, for Recently Viewed next time
        })
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewDocumentChanged] {
            observers.append(nc.addObserver(forName: name, object: pdfView, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                let l = self.currentPageLabel ?? ""
                if l != self.pageLabel { self.pageLabel = l }
            })
        }
        pdfView.onHighlightAndNote = { [weak self] _, level in self?.highlightAndComment(level) }
        pdfView.onScanSelection = { [weak self] has in
            guard let self = self, has != self.hasSelection else { return }
            self.hasSelection = has
        }
        pdfView.onSetLevel = { [weak self] ann, level in self?.setLevel(ann, level) }
        pdfView.onRemove = { [weak self] ann in self?.removeHighlight(ann) }
        pdfView.onEditNote = { [weak self] ann in
            self?.refreshNotes()
            self?.focusNoteID = ObjectIdentifier(ann)
        }
        observers.append(nc.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            let t = self.pdfView.currentSelection?.string ?? ""
            let has = t.contains(where: { !$0.isWhitespace }) || self.pdfView.scanSelection != nil
            if has != self.hasSelection { self.hasSelection = has }
        })
        // Clicking a highlight in the PDF selects its note card.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self = self, event.window === self.pdfView.window else { return event }
            let p = self.pdfView.convert(event.locationInWindow, from: nil)
            guard self.pdfView.bounds.contains(p), event.clickCount == 1,
                  let page = self.pdfView.page(for: p, nearest: false) else { return event }
            let pagePoint = self.pdfView.convert(p, to: page)
            DispatchQueue.main.async {
                guard !self.hasSelection,
                      let ann = page.annotations.last(where: { Marginalia.isMarkup($0) && $0.bounds.contains(pagePoint) })
                else { return }
                self.spotlightNoteID = ObjectIdentifier(ann)
                self.focusNoteID = ObjectIdentifier(ann)
            }
            return event
        }
    }

    // MARK: highlights (saved into the PDF file, like Preview)

    /// H, the Highlight button or ⌃⌘H: highlight the selected text and put the cursor in its note.
    func highlightAndComment(_ level: HighlightLevel = .interesting) {
        if let scan = pdfView.scanSelection {
            let made = addScanHighlight(scan, level: level)
            hasSelection = false
            if let a = made { focusNoteID = ObjectIdentifier(a) }
            return
        }
        guard let sel = pdfView.currentSelection, let text = sel.string, text.contains(where: { !$0.isWhitespace }) else {
            Library.shared.showFlash("Select some text in the PDF first, then press H")
            return
        }
        let made = addHighlight(sel, level: level)
        hasSelection = false
        if let a = made.first { focusNoteID = ObjectIdentifier(a) }
    }

    /// Store a note in its highlight (the PDF's own comment field, so every PDF app shows it).
    /// Called as you type; the PDF is saved a moment after you stop.
    func updateComment(_ note: MarginNote, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = BookMarks.splitContents(note.annotation.contents ?? "")
        guard parts.note != t else { return }
        note.annotation.contents = BookMarks.joinContents(note: t, quote: parts.quote)
        note.annotation.modificationDate = Date()
        markUnsaved(after: 1.5)
    }

    /// The Edit button on a photo highlight: corrects the text read from the page. Empty goes back to what was read.
    func updateQuote(_ note: MarginNote, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = BookMarks.splitContents(note.annotation.contents ?? "")
        guard (parts.quote ?? "") != t else { return }
        note.annotation.contents = BookMarks.joinContents(note: parts.note, quote: t)
        note.annotation.modificationDate = Date()
        markUnsaved(after: 1.5)
        refreshNotes()
    }

    /// "About this paper": kept in a note on page 1 of the PDF; removed when emptied.
    func updateSummary(_ text: String) {
        guard let doc = pdfView.document, let page = doc.page(at: 0) else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = Marginalia.summaryAnnotation(doc)
        if t.isEmpty {
            guard let a = existing else { return }
            page.removeAnnotation(a)
        } else {
            let contents = Marginalia.summaryHeading + "\n" + t
            if let a = existing {
                guard a.contents != contents else { return }
                a.contents = contents
                a.modificationDate = Date()
            } else {
                let box = page.bounds(for: .cropBox)
                let a = PDFAnnotation(bounds: CGRect(x: box.minX + 8, y: box.maxY - 28, width: 20, height: 20),
                                      forType: .text, withProperties: nil)
                a.contents = contents
                a.color = .systemYellow
                a.userName = NSFullUserName()
                a.modificationDate = Date()
                page.addAnnotation(a)
            }
        }
        summary = t
        markUnsaved(after: 1.5)
    }

    /// Make a highlight Essential or Interesting (changes its colour in the PDF).
    func setLevel(_ ann: PDFAnnotation, _ level: HighlightLevel) {
        guard let before = HighlightLevel.of(ann), before != level else { return }
        ann.color = level.nsColor
        ann.modificationDate = Date()
        pdfView.undoManager?.registerUndo(withTarget: self) { v in v.setLevel(ann, before) }
        pdfView.undoManager?.setActionName("Mark as \(level.name)")
        markUnsaved()
        refreshNotes()
    }

    /// Scroll to a highlight, outline its card, and briefly outline it in the PDF.
    func reveal(_ note: MarginNote) {
        guard let page = note.annotation.page else { return }
        // scroll only if the highlight isn't already fully on screen (so clicking into a note box doesn't jump)
        let onScreen = pdfView.convert(note.annotation.bounds, from: page)
        if !pdfView.bounds.contains(onScreen) || pdfView.currentPage == nil {
            pdfView.go(to: note.annotation.bounds.insetBy(dx: -40, dy: -80), on: page)
        }
        spotlightNoteID = note.id
        let ann = note.annotation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.flash(ann) }
    }

    private var flashView: NSView?

    /// A thin dark outline around an annotation that fades in and out quickly (drawn over the page, never saved).
    func flash(_ ann: PDFAnnotation) {
        guard let page = ann.page, let docView = pdfView.documentView else { return }
        flashView?.removeFromSuperview()
        let viewRect = pdfView.convert(ann.bounds.insetBy(dx: -3, dy: -3), from: page)
        let v = NSView(frame: docView.convert(viewRect, from: pdfView))
        v.wantsLayer = true
        v.layer?.borderColor = NSColor.black.withAlphaComponent(0.7).cgColor
        v.layer?.borderWidth = 1.5
        v.layer?.cornerRadius = 3
        v.alphaValue = 0
        docView.addSubview(v)
        flashView = v
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            v.animator().alphaValue = 1
        }, completionHandler: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.3
                    v.animator().alphaValue = 0
                }, completionHandler: {
                    v.removeFromSuperview()
                    if self.flashView === v { self.flashView = nil }
                })
            }
        })
    }

    func refreshNotes() {
        notes = pdfView.document.map(Marginalia.collect) ?? []
        notes.forEach { HighlightLevel.refreshColor($0.annotation) }
    }

    @discardableResult
    func addHighlight(_ sel: PDFSelection, level: HighlightLevel = .interesting) -> [PDFAnnotation] {
        guard pdfView.document != nil else { return [] }
        var made: [PDFAnnotation] = []
        // a selection kept to one column: stop each line at the column's edges, and keep the quote as selected,
        // since reading the text back from under the highlight would pick up the other column again
        let cut = pdfView.columnCut.flatMap { $0.text == (sel.string ?? "") ? $0 : nil }
        // one annotation per page, one quad per line (like Preview)
        var byPage: [PDFPage: [CGRect]] = [:]
        var order: [PDFPage] = []
        for line in sel.selectionsByLine() {
            for page in line.pages {
                var r = line.bounds(for: page)
                if let c = cut, c.page == page {
                    let x0 = max(r.minX, c.edges.lowerBound - 1), x1 = min(r.maxX, c.edges.upperBound + 1)
                    r = CGRect(x: x0, y: r.minY, width: max(0, x1 - x0), height: r.height)
                }
                guard r.width > 0.5, r.height > 0.5 else { continue }
                if byPage[page] == nil { order.append(page) }
                byPage[page, default: []].append(r)
            }
        }
        for page in order {
            guard var rects = byPage[page] else { continue }
            // touching an existing highlight extends it, keeping its note and level, instead of stacking a second one
            let touched = page.annotations.filter { old in
                (old.type ?? "").replacingOccurrences(of: "/", with: "") == "Highlight"
                    && Marginalia.lineRects(old).contains { o in rects.contains { $0.intersects(o) } }
            }
            for old in touched { rects += Marginalia.lineRects(old) }
            rects = BookMarks.mergeLines(rects)
            guard let first = rects.first else { continue }
            let box = rects.dropFirst().reduce(first) { $0.union($1) }
            let ann = PDFAnnotation(bounds: box, forType: .highlight, withProperties: nil)
            ann.color = touched.compactMap { HighlightLevel.of($0) }.first?.nsColor ?? level.nsColor
            let kept = touched.map { BookMarks.splitContents($0.contents ?? "").note }.filter { !$0.isEmpty }
            if !kept.isEmpty { ann.contents = kept.joined(separator: "\n") }
            if let c = cut, c.page == page, touched.isEmpty {
                // the words as printed, read off the page; the hidden text's version if that fails
                var q = ColumnGuard.printedText(on: page, column: c.edges, from: c.from, to: c.to) ?? c.quote
                if let re = try? NSRegularExpression(pattern: "([a-z])- ([a-z])") {
                    q = re.stringByReplacingMatches(in: q, range: NSRange(q.startIndex..., in: q), withTemplate: "$1$2")
                }
                ann.contents = BookMarks.joinContents(note: "", quote: q)
            }
            ann.quadrilateralPoints = rects.flatMap { r -> [NSValue] in
                let x0 = r.minX - box.minX, x1 = r.maxX - box.minX
                let y0 = r.minY - box.minY, y1 = r.maxY - box.minY
                return [NSValue(point: NSPoint(x: x0, y: y1)), NSValue(point: NSPoint(x: x1, y: y1)),
                        NSValue(point: NSPoint(x: x0, y: y0)), NSValue(point: NSPoint(x: x1, y: y0))]
            }
            ann.userName = NSFullUserName()
            ann.modificationDate = Date()
            swapHighlights(on: page, remove: touched, add: [ann], name: "Highlight")
            made.append(ann)
        }
        pdfView.clearSelection()
        markUnsaved()
        refreshNotes()
        return made
    }

    /// A highlight on a scanned page, from words read off the page: one box per printed line, and the printed words
    /// as its quote (kept in the highlight as "Edited quote:", since the hidden text under it is wrong).
    @discardableResult
    func addScanHighlight(_ sel: ScanSelection, level: HighlightLevel = .interesting) -> PDFAnnotation? {
        let page = sel.page
        guard pdfView.document != nil, page.document === pdfView.document, !sel.rects.isEmpty else { return nil }
        var rects = sel.rects
        // touching an existing highlight extends it, keeping its note and level, instead of stacking a second one
        let touched = page.annotations.filter { old in
            HighlightingPDFView.isHighlight(old) && Marginalia.lineRects(old).contains { o in rects.contains { $0.intersects(o) } }
        }
        for old in touched { rects += Marginalia.lineRects(old) }
        rects = BookMarks.mergeLines(rects)
        guard let first = rects.first else { return nil }
        let box = rects.dropFirst().reduce(first) { $0.union($1) }
        let ann = PDFAnnotation(bounds: box, forType: .highlight, withProperties: nil)
        ann.color = touched.compactMap { HighlightLevel.of($0) }.first?.nsColor ?? level.nsColor
        let kept = touched.map { BookMarks.splitContents($0.contents ?? "").note }.filter { !$0.isEmpty }
        let quote = touched.isEmpty ? sel.quote : ScanText.quote(sel.scan, ScanText.spans(sel.scan, under: rects))
        ann.contents = BookMarks.joinContents(note: kept.joined(separator: "\n"), quote: quote)
        ann.quadrilateralPoints = rects.flatMap { r -> [NSValue] in
            let x0 = r.minX - box.minX, x1 = r.maxX - box.minX
            let y0 = r.minY - box.minY, y1 = r.maxY - box.minY
            return [NSValue(point: NSPoint(x: x0, y: y1)), NSValue(point: NSPoint(x: x1, y: y1)),
                    NSValue(point: NSPoint(x: x0, y: y0)), NSValue(point: NSPoint(x: x1, y: y0))]
        }
        ann.userName = NSFullUserName()
        ann.modificationDate = Date()
        pdfView.setScanSelection(nil)
        swapHighlights(on: page, remove: touched, add: [ann], name: "Highlight")
        markUnsaved()
        refreshNotes()
        return ann
    }

    func removeHighlight(_ ann: PDFAnnotation) {
        guard let page = ann.page else { return }
        swapHighlights(on: page, remove: [ann], add: [], name: "Remove Highlight")
    }

    /// Takes highlights off a page and puts others on, and records the reverse, so Undo and Redo work.
    private func swapHighlights(on page: PDFPage, remove: [PDFAnnotation], add: [PDFAnnotation], name: String) {
        remove.forEach { page.removeAnnotation($0) }
        add.forEach { page.addAnnotation($0) }
        pdfView.undoManager?.registerUndo(withTarget: self) { v in
            v.swapHighlights(on: page, remove: add, add: remove, name: name)
        }
        pdfView.undoManager?.setActionName(name)
        markUnsaved()
        refreshNotes()
    }

    /// Edit ▸ Undo / Redo: for the note box you're typing in if there is one, otherwise for highlights.
    func undoLast() {
        if !NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) { pdfView.undoManager?.undo() }
    }
    func redoLast() {
        if !NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) { pdfView.undoManager?.redo() }
    }

    private func markUnsaved(after delay: Double = 0.8) {
        unsaved = true
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save(wait: false) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Save the open PDF now and wait until it's on disk (before something else uses the file, and at quit).
    func flushSave() { save(wait: true) }

    /// Saves highlights and notes. The marks are copied (quick) and written into a fresh copy of the PDF on
    /// `saveQ`, so the window never waits for a big PDF to be written (2.16.3: a 294-page book froze it ~15 s per
    /// highlight). If that fails, or the copy read back doesn't hold the same marks, the whole PDF is written from
    /// the window as before.
    private func save(wait: Bool) {
        saveWork?.cancel()
        saveWork = nil
        guard unsaved, let doc = pdfView.document, let url = doc.documentURL else {
            if wait { Viewer.saveQ.sync {} }        // a save still running: let it finish
            return
        }
        unsaved = false
        if needsFullSave {
            needsFullSave = false
            writeWhole(doc, url)
            return
        }
        let snap = SavedMarks.snapshot(doc)
        let path = url.path
        Viewer.pending[path, default: 0] += 1
        let finish: (Bool) -> Void = { ok in
            Viewer.pending[path] = max(0, (Viewer.pending[path] ?? 1) - 1)
            if ok {
                Library.shared.afterSave(path: path, notes: Marginalia.collect(doc), summary: Marginalia.summary(doc))
            } else {
                NSLog("PDF Search: quick save of %@ didn't check out; writing the whole PDF", url.lastPathComponent)
                self.writeWhole(doc, url)
            }
        }
        if wait {
            finish(Viewer.saveQ.sync { SavedMarks.write(snap, onto: url) })
        } else {
            Viewer.saveQ.async {
                let ok = SavedMarks.write(snap, onto: url)
                DispatchQueue.main.async { finish(ok) }
            }
        }
    }

    /// The old way: the whole PDF from the window, on the main thread (via a temp file, then swapped in).
    private func writeWhole(_ doc: PDFDocument, _ url: URL) {
        Viewer.saveQ.sync {}                        // earlier saves first
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).pdfsearch-saving")
        var ok = doc.write(to: tmp)
        if ok {
            do { _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp) } catch { ok = false }
        }
        if ok { Library.shared.afterSave(path: url.path, notes: Marginalia.collect(doc), summary: Marginalia.summary(doc)) }
        if !ok {
            try? FileManager.default.removeItem(at: tmp)
            let alert = NSAlert()
            alert.messageText = "Couldn't save the highlights"
            alert.informativeText = "“\(url.lastPathComponent)” may be locked, read-only or password-protected."
            alert.runModal()
        }
    }

    /// File ▸ Set Printed Page Number…: fixes the number cited for the page on screen. On an ordinary PDF the
    /// pages after it count up from it; on a photo book only this page changes, and it moves to its place.
    func askPageNumber() {
        guard let doc = pdfView.document, let page = pdfView.currentPage else { return }
        if WebCapture.isCapture(doc) {
            Library.shared.showFlash("A saved web page has no page numbers")
            return
        }
        let index = doc.index(for: page)
        let photo = PageLabels.isPhotoPage(page)
        let alert = NSAlert()
        alert.messageText = "Printed page number"
        alert.informativeText = photo ? "The number printed on this page." : "The number printed on this page. The pages after it will count up from it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.stringValue = PageLabels.label(of: page, index: index)
        alert.accessoryView = field
        alert.addButton(withTitle: "Set")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let label = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return }
        if photo {
            PageLabels.set(label, on: page, photo: true)
            if let rank = BookPages.rank(label) {
                doc.removePage(at: index)
                let ranks = (0..<doc.pageCount).map { i in doc.page(at: i).flatMap(PageLabels.marked).flatMap(BookPages.rank) }
                doc.insert(page, at: BookPages.insertionIndex(rank: rank, among: ranks))
                needsFullSave = true
                BookPhotos.keepSummaryOnFirstPage(doc)
                pdfView.go(to: page)
            }
        } else {
            for i in index..<doc.pageCount {
                guard let p = doc.page(at: i), let l = i == index ? label : BookPages.counted(label, by: i - index) else { continue }
                PageLabels.set(l, on: p, photo: false)
            }
        }
        markUnsaved(after: 0.1)
        refreshNotes()
    }

    /// 2.26: printed page numbers found for the open PDF (`numberOpenPDF`), unless it has been numbered meanwhile.
    func applyPrintedPages(_ labels: [String], path p: String) {
        guard path == p, let doc = pdfView.document, doc.documentURL?.path == p, doc.pageCount == labels.count,
              !(0..<doc.pageCount).contains(where: { doc.page(at: $0)?.annotations.contains(where: PageLabels.isMarker) == true })
        else { return }
        PrintedPages.apply(labels, to: doc)
        markUnsaved(after: 0.1)
        refreshNotes()
    }

    private func applyScale() {
        guard pdfView.document != nil else { return }
        settingScale = true
        pdfView.autoScales = false
        pdfView.scaleFactor = userScale ?? pdfView.scaleFactorForSizeToFit
        settingScale = false
    }

    /// Going to Writing: remember exactly where the reader is, before the PDF view leaves the window.
    func park() {
        guard !parked else { return }
        if pdfView.document != nil, pdfView.window != nil, let d = pdfView.currentDestination {
            parkedPlace = (d, pdfView.scaleFactor, userScale)
        } else {
            parkedPlace = nil
        }
        parked = true
    }

    /// Back to Reading: the same page, place and zoom, once the view is back in the window and laid out.
    func unpark() {
        guard parked else { return }
        let place = parkedPlace
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, let p = place, self.pdfView.window != nil,
                      let page = p.dest.page, page.document != nil, page.document === self.pdfView.document else { return }
                self.settingScale = true
                self.userScale = p.userScale
                self.pdfView.scaleFactor = p.scale
                self.settingScale = false
                self.pdfView.go(to: p.dest)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.parked = false
            self?.parkedPlace = nil
        }
    }

    func zoomToFit() {
        userScale = nil
        applyScale()
    }

    /// `fromHistory`: Back or Forward asked for it (`goBack`/`goForward` have already moved the history), so it opens
    /// at `page` even when search words are marked.
    func show(path: String, terms: [String], page: Int, wholeWords: Bool = true, note: NoteTarget? = nil, fromHistory: Bool = false) {
        pdfView.undoManager?.removeAllActions(withTarget: self)     // a load makes fresh pages; old undo steps no longer apply
        save(wait: false)
        // a save of this PDF still being written: read the file once it's done, or the new marks would be missing
        let saving = (Viewer.pending[path] ?? 0) > 0
        gen += 1
        let g = gen
        let sameDoc = (path == self.path) && pdfView.document != nil
        let keepPage = sameDoc ? pdfView.currentPage.flatMap { pdfView.document?.index(for: $0) } : nil
        if path != self.path {
            // another paper: the one you're leaving goes on Back (if you read it), and Forward is gone, as in a browser
            let left = leave()
            if !fromHistory { history.opened(leaving: left) }
        }
        self.path = path
        self.shownTerms = terms
        self.title = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        publishHistory()

        queue.async {
            if saving { Viewer.saveQ.sync {} }
            // Load a fresh copy off the main thread and find every match in it,
            // then hand the finished document to the view.
            let doc = FileManager.default.fileExists(atPath: path) ? PDFDocument(url: URL(fileURLWithPath: path)) : nil
            var sels: [PDFSelection] = []
            if let doc = doc, !doc.isLocked {
                for t in terms {
                    let found = doc.findString(t, withOptions: [.caseInsensitive, .diacriticInsensitive])
                    sels += wholeWords ? found.filter(Viewer.startsAtWord) : found
                    if sels.count > 5000 { break }
                }
                sels.sort { a, b in
                    guard let pa = a.pages.first, let pb = b.pages.first else { return false }
                    let ia = doc.index(for: pa), ib = doc.index(for: pb)
                    if ia != ib { return ia < ib }
                    let ra = a.bounds(for: pa), rb = b.bounds(for: pb)
                    if abs(ra.maxY - rb.maxY) > 2 { return ra.maxY > rb.maxY }
                    return ra.minX < rb.minX
                }
                let hitColor = NSColor.systemOrange.withAlphaComponent(0.45)  // search hits: orange, so they don't look like saved highlights
                sels.forEach { $0.color = hitColor }
            }
            DispatchQueue.main.async {
                guard g == self.gen else { return }
                self.missing = (doc == nil)
                self.pdfView.highlightedSelections = nil
                self.settingScale = true
                self.pdfView.document = doc
                self.settingScale = false
                self.applyScale()
                self.selections = sels
                self.matchCount = sels.count
                self.matchIndex = 0
                self.pdfView.highlightedSelections = sels.isEmpty ? nil : sels
                self.focusNoteID = nil
                self.spotlightNoteID = nil
                self.hasSelection = false
                self.refreshNotes()
                self.summary = doc.map(Marginalia.summary) ?? ""
                self.docGen += 1
                self.loadedPath = doc == nil ? nil : path
                if !sameDoc, doc != nil { self.startDwell(path) }
                if fromHistory, let doc = doc, page > 0 {
                    // Back / Forward: the page you were on
                    if let p = doc.page(at: min(page - 1, max(doc.pageCount - 1, 0))) { self.pdfView.go(to: p) }
                } else if let t = note, let doc = doc, !t.isSummary,
                   let m = self.notes.first(where: { $0.pageIndex == t.page && $0.quote == t.quote && $0.comment == t.comment })
                        ?? self.notes.first(where: { $0.pageIndex == t.page && ($0.quote == t.quote || $0.comment == t.comment) })
                        ?? self.notes.first(where: { $0.pageIndex == t.page }) {
                    // a My Notes result: go to that highlight and outline its card
                    if let k = sels.firstIndex(where: { s in s.pages.first.map { doc.index(for: $0) } == t.page }) {
                        self.matchIndex = k
                    }
                    self.reveal(m)
                    DispatchQueue.main.async { self.spotlightNoteID = m.id }
                } else if note?.isSummary == true, let doc = doc {
                    if let p = doc.page(at: 0) { self.pdfView.go(to: p) }
                } else if !sels.isEmpty {
                    self.focus(0)
                } else if let doc = doc {
                    let idx = page > 0 ? page - 1 : (keepPage ?? 0)
                    if let p = doc.page(at: min(idx, max(doc.pageCount - 1, 0))) { self.pdfView.go(to: p) }
                }
            }
        }
    }

    func step(_ delta: Int) { focus(matchIndex + delta) }

    // MARK: papers you've looked at (2.25)

    /// The paper on screen will count as looked at if it's still there in `dwellSeconds`.
    private func startDwell(_ path: String) {
        dwellWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self = self, self.path == path, self.loadedPath == path, !self.counted else { return }
            self.counted = true
            Library.shared.markViewed(path, page: self.pageNumber)
        }
        dwellWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Viewer.dwellSeconds, execute: w)
    }

    /// Leaving the paper on screen: if it counted, its page is written down for Recently Viewed, and it's returned
    /// as the place for Back. `wait`: write it before returning (when the app quits).
    @discardableResult
    private func leave(wait: Bool = false) -> ViewHistory.Place? {
        dwellWork?.cancel()
        dwellWork = nil
        guard counted, let p = path else { return nil }
        counted = false
        let place = ViewHistory.Place(path: p, page: pageNumber)
        if place.page > 0 { Library.shared.viewedPage(p, page: place.page, wait: wait) }
        return place
    }

    /// ⌘[: the paper you were reading before, at the page you were on.
    func goBack(terms: [String]) {
        let here = path.map { ViewHistory.Place(path: $0, page: pageNumber) }
        guard let to = history.goBack(from: here) else { NSSound.beep(); publishHistory(); return }
        show(path: to.path, terms: terms, page: to.page, fromHistory: true)
    }

    /// ⌘]: back to where you were before ⌘[.
    func goForward(terms: [String]) {
        let here = path.map { ViewHistory.Place(path: $0, page: pageNumber) }
        guard let to = history.goForward(from: here) else { NSSound.beep(); publishHistory(); return }
        show(path: to.path, terms: terms, page: to.page, fromHistory: true)
    }

    /// greys out View ▸ Back / Forward when there's nowhere to go
    private func publishHistory() {
        Library.shared.setHistory(back: history.canGoBack(from: path), forward: history.canGoForward(from: path))
    }

    /// Show nothing (used when a library entry without a PDF is selected).
    func close() {
        flushSave()
        history.opened(leaving: leave())
        loadedPath = nil
        gen += 1
        pdfView.highlightedSelections = nil
        pdfView.document = nil
        selections = []
        notes = []
        summary = ""
        docGen += 1
        focusNoteID = nil
        spotlightNoteID = nil
        hasSelection = false
        path = nil
        missing = false
        matchCount = 0
        matchIndex = 0
        title = "PDF Search"
        publishHistory()
    }

    private func focus(_ i: Int) {
        guard !selections.isEmpty else { return }
        let n = selections.count
        matchIndex = ((i % n) + n) % n
        let s = selections[matchIndex]
        pdfView.setCurrentSelection(s, animate: true)
        pdfView.go(to: s)
    }

    /// Search hits should start at the beginning of a word ("art" shouldn't light up "start").
    static func startsAtWord(_ s: PDFSelection) -> Bool {
        guard let c = s.copy() as? PDFSelection, let orig = s.string else { return true }
        c.extend(atStart: 1)
        guard let ext = c.string, ext.count > orig.count, let first = ext.unicodeScalars.first else { return true }
        return !CharacterSet.alphanumerics.contains(first)
    }
}

// MARK: - Library: the index and everything that talks to it

/// 2.17: PDF Search no longer uses an Obsidian vault. At launch, library.bib is moved out of the vault into the
/// Papers folder (once): copied, checked byte for byte, then the old file is renamed `library.bib.moved-to-Papers`
/// so nothing goes on using it. (2.17.0 moved Bookmarks.md too; bookmarks are gone since 2.18.) Returns what was moved.
enum LeavingObsidian {
    /// the Obsidian vault a folder is inside (the nearest folder at or above it holding `.obsidian`), if any
    static func vaultRoot(_ folder: String) -> String? {
        var dir = folder
        while dir.count > 1 {
            if FileManager.default.fileExists(atPath: dir + "/.obsidian") { return dir }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    static func run() -> [String] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        // the drive not plugged in: try again next time
        guard fm.fileExists(atPath: Paths.papers, isDirectory: &isDir), isDir.boolValue else { return [] }
        var moved: [String] = []
        // library.bib
        let oldBib = Paths.setting("libraryBib") ?? NSHomeDirectory() + "/Obsidian Vault/library.bib"
        let newBib = Paths.papers + "/library.bib"
        if oldBib != newBib, vaultRoot((oldBib as NSString).deletingLastPathComponent) != nil,
           let data = fm.contents(atPath: oldBib) {
            if !fm.fileExists(atPath: newBib) { try? fm.copyItem(atPath: oldBib, toPath: newBib) }
            if fm.contents(atPath: newBib) == data {
                UserDefaults.standard.removeObject(forKey: "libraryBib")
                try? fm.moveItem(atPath: oldBib, toPath: oldBib + ".moved-to-Papers")
                moved.append("library.bib")
            } else {
                NSLog("PDF Search: %@ is already there and differs from %@; library.bib not moved", newBib, oldBib)
            }
        } else if Paths.setting("libraryBib") == oldBib, oldBib != newBib, !fm.fileExists(atPath: oldBib),
                  fm.fileExists(atPath: oldBib + ".moved-to-Papers"), fm.fileExists(atPath: newBib) {
            // moved already on the other Mac: just use it
            UserDefaults.standard.removeObject(forKey: "libraryBib")
        }
        return moved
    }
}

/// Where the library lives; change it in Settings (⌘,).
enum Paths {
    static func setting(_ key: String) -> String? {
        let v = UserDefaults.standard.string(forKey: key)
        return (v?.isEmpty ?? true) ? nil : v
    }
    static var papers: String { setting("papersFolder") ?? NSHomeDirectory() + "/Papers" }
    static var libraryFolder: String { papers + "/Library" }
    static var libraryBib: String { setting("libraryBib") ?? papers + "/library.bib" }
    /// paper notes (@key.md) were for Obsidian; they're no longer written (2.17)
    static var notesFolder: String { setting("notesFolder") ?? papers + "/Notes" }
    /// your own notes and drafts (Writing): a Writing folder next to the Papers folder unless set
    static var writing: String { setting("writingFolder") ?? (papers as NSString).deletingLastPathComponent + "/Writing" }
    /// "Library/x.pdf" for files inside the Papers folder (so library.bib and notes work wherever
    /// that folder lives: home folder, USB stick, another Mac); anything else stays a full path.
    static func relative(_ path: String) -> String {
        let root = papers.hasSuffix("/") ? papers : papers + "/"
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }
    /// the reverse: a path from library.bib or a note link → a full path on this Mac
    static func absolute(_ path: String) -> String {
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~") { return (path as NSString).expandingTildeInPath }
        return papers + "/" + path
    }
    /// paper notes (@key.md for each annotated paper) are no longer written (2.17); the code stays, switched off
    static var writeNotes: Bool { false }
}

enum CiteStyle { case pandoc, latex, key }

/// The two sides of the window: your papers, and your own writing.
enum AppPage: String { case reading, writing }

struct AddRequest: Identifiable {
    let id = UUID()
    let file: URL?
    var web = false     // Add Web Page…
}

/// A photographed page with no page number that you're asked about at the end of an import.
struct PageQuestion: Identifiable {
    let id = UUID()
    let path: String        // the book's PDF
    let book: String        // its cite key, for the heading
    let index: Int          // where the page was in the PDF when you were asked
    let text: String        // its words, to find it again if other pages have gone in since
    let picture: NSImage?
}
struct PageQuestions: Identifiable {
    let id = UUID()
    let questions: [PageQuestion]
}

struct HistoryRequest: Equatable {
    let back: Bool
    let n: Int
}

struct LinkRequest: Equatable {
    let path: String
    let page: Int
    let n: Int
}

struct Hit: Identifiable {
    let id: Int                 // file id; negative for library entries without a PDF
    let path: String            // "" for entries without a PDF
    let page: Int
    let badge: String
    let snippet: AttributedString?
    var entry: BibEntry? = nil
    /// set for a single note (Search in ▸ My Notes)
    var note: NoteInfo? = nil
    /// a normal search that also matched your notes on this paper: the best one, and how many
    var noteSnippet: AttributedString? = nil
    var noteCount = 0
    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var displayTitle: String {
        if let t = entry?.title, !t.isEmpty { return t }
        return path.isEmpty ? (entry?.key ?? "") : name
    }
    var sortKey: String {
        guard let e = entry else { return name }
        return (e.people.first.map(BibEntry.lastName) ?? "") + " " + e.year + " " + e.title
    }
    var folder: String {
        let dir = (path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        return dir.hasPrefix(home) ? "~" + dir.dropFirst(home.count) : dir
    }
}

/// One of your notes as a search result.
struct NoteInfo {
    let kind: String            // "e" Essential / "h" other highlight or note in the PDF, "s" About this paper, "o" your writing in the paper's Markdown note
    let quote: AttributedString?
    let comment: AttributedString?
    let quoteText: String
    let commentText: String
    let pageIndex: Int          // 0-based
    let pageLabel: String
    let notePath: String?       // the .md file, for "o"
}

/// Which note to point at when a PDF opens from a My Notes result.
struct NoteTarget {
    let page: Int               // 0-based
    let quote: String
    let comment: String
    let isSummary: Bool
}

/// A note as stored in the search index (see DB.store).
struct IndexedNote {
    let kind: String            // "e" Essential highlight, "h" other highlight or note, "s" summary
    let page: Int
    let label: String
    let quote: String
    let comment: String
}

/// Your own writing in a paper note (@key.md): everything below the automatic section.
enum OwnNotes {
    /// pdf: the `pdf:` line of the frontmatter (relative to Papers, as written); key: `citekey:` or the file name
    static func parse(_ text: String, fileName: String) -> (pdf: String, key: String, paragraphs: [String]) {
        var body = text.replacingOccurrences(of: "\r\n", with: "\n")
        var pdf = "", key = ""
        if body.hasPrefix("---\n"), let end = body.range(of: "\n---", range: body.index(body.startIndex, offsetBy: 4)..<body.endIndex) {
            let front = body[body.index(body.startIndex, offsetBy: 4)..<end.lowerBound]
            for line in front.split(separator: "\n") {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespaces)
                var v = parts[1].trimmingCharacters(in: .whitespaces)
                if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") {
                    v = String(v.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
                }
                if name == "pdf" { pdf = v } else if name == "citekey" { key = v }
            }
            // skip the rest of the closing --- line
            let after = body[end.upperBound...]
            body = String(after.drop(while: { $0 != "\n" }))
        }
        if key.isEmpty {
            var k = fileName
            if k.lowercased().hasSuffix(".md") { k = String(k.dropLast(3)) }
            if k.hasPrefix("@") { k = String(k.dropFirst()) }
            key = k
        }
        // a note PDF Search wrote: only what comes after its automatic section is yours
        if let s = body.range(of: Marginalia.startMarker),
           let e = body.range(of: Marginalia.endMarker, range: s.upperBound..<body.endIndex) {
            body = String(body[e.upperBound...])
        }
        var paragraphs: [String] = []
        var cur: [Substring] = []
        func flush() {
            let p = cur.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            cur = []
            guard !p.isEmpty else { return }
            // a heading on its own ("## Notes", "# Title") isn't a note
            if !p.contains("\n") && p.hasPrefix("#") { return }
            paragraphs.append(p)
        }
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush() } else { cur.append(line) }
        }
        flush()
        return (pdf, key, paragraphs)
    }
}

struct Folder: Identifiable, Hashable {
    let path: String
    let name: String
    let count: Int
    var depth = 0          // 0 = a folder you added; 1–2 = folders inside it
    var isRoot = true
    var id: String { path }
}

final class Library: ObservableObject {
    static let shared = Library()
    /// the "Search in ▸ My Notes" choice (not a folder path)
    static let myNotesScope = "\u{1}mynotes"
    /// the "Search in ▸ Recently Edited" choice: papers you've highlighted or written notes in, newest first
    static let recentScope = "\u{1}recent"
    static let addedScope = "\u{1}added"
    /// the "Search in ▸ Recently Viewed" choice (2.25): papers you've had open for a few seconds, newest first
    static let viewedScope = "\u{1}viewed"
    /// the "Search in ▸ Cited in …" choice: the papers the draft open in Writing cites
    static let citedScope = "\u{1}cited"
    /// keys cited in the draft open in Writing, with how often (set by `Writing`)
    @Published private(set) var cited: [String: Int] = [:]
    /// that draft's title (nil: none open)
    @Published private(set) var citedTitle: String?

    @Published var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    @Published private(set) var results: [Hit] = []
    @Published private(set) var terms: [String] = []
    @Published private(set) var docCount = 0
    @Published private(set) var progress: (done: Int, total: Int)?
    @Published private(set) var errorMessage: String?
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var scopedCount = 0
    /// bumped by ⌘F; the window opens its find bar when this changes
    @Published var findRequest = 0
    /// bumped by ⇧⌘C / ⌥⇧⌘C
    @Published var citeRequest = 0
    @Published var citeTexRequest = 0
    /// bumped by Edit ▸ Highlight Selection (⌃⌘H)
    @Published var noteRequest = 0
    /// bumped by View ▸ Zoom to Fit (⌘0) and File ▸ Open Paper Note (⌥⌘O)
    @Published var zoomRequest = 0
    /// bumped by Help ▸ PDF Search README
    @Published var readmeRequest = 0
    /// which tab the README opens on
    var readmeWriting = false
    /// 2.28: the parking lot is showing under the PDF in Reading (Format and Insert go to it)
    @Published var readingLotShown = false
    /// bumped to put the cursor in Reading's parking lot (View ▸ Show Parking Lot, Cite This Page)
    @Published var focusLotRequest = 0

    /// Cite This Page (⌥⌘C): [@key, p. 66] for the paper and printed page on screen, put in the parking lot
    /// of the paper open in Writing at its cursor; shows the parking lot under the PDF if it isn't showing.
    func citeThisPage() {
        guard let v = Viewer.current, let path = v.path, let label = v.currentPageLabel else {
            showFlash("Open a PDF to cite its page")
            return
        }
        var e = bib.entry(forPath: path)
        if let x = e, !x.inLibrary { e = ensureInLibrary(x)?.entry ?? x }
        guard let entry = e else {
            showFlash("This PDF has no citation details yet: Edit Details… first")
            return
        }
        let cite = WritingMarkup.pageCitation(key: entry.key, label: label)
        UserDefaults.standard.set(true, forKey: "readingLot")
        guard let title = DraftTarget.shared.title, Writing.shared.insert(cite, into: .lot) != nil else {
            showFlash("Open a paper in Writing first (⌘2): its parking lot is where page citations go")
            return
        }
        focusLotRequest += 1
        showFlash("Added \(cite) to the parking lot of “\(title)”")
    }
    func openReadme(writing: Bool) { readmeWriting = writing; readmeRequest += 1 }
    /// View ▸ Back / Forward (2.25): the window goes there (`ContentView.goInHistory`)
    @Published private(set) var historyRequest: HistoryRequest?
    /// whether Back / Forward have somewhere to go (set by `Viewer`)
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// a pdfsearch://open?file=…&page=… link to show
    @Published private(set) var linkRequest: LinkRequest?
    /// Reading or Writing (the switch at the top of the window); kept for next time
    @Published var page: AppPage = AppPage(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .reading {
        didSet {
            guard page != oldValue else { return }
            UserDefaults.standard.set(page.rawValue, forKey: "page")
            // runs before the window redraws, so the PDF's place is taken while it's still on screen
            if page == .writing { Viewer.current?.park() } else { Viewer.current?.unpark() }
        }
    }
    private var lastLinkTime = Date.distantPast
    /// everything in library.bib and any reference .bib files (e.g. a conference archive's)
    @Published private(set) var bib = BibIndex()
    /// the "Add to Library" card being shown (nil file = a book or chapter without a PDF)
    @Published var addRequest: AddRequest?
    /// pages with no number, to ask about once a batch of photos is in
    @Published var pageQuestions: PageQuestions?
    private var addQueue: [URL?] = []
    /// the batch of book photos being worked through (a new batch waits for it)
    private var photoTask: Task<Void, Never>?
    /// photos already being worked on, so none is read twice
    private var photoQueued = Set<String>()
    /// 2.26: the pass that gives every PDF its printed page numbers is running
    var numberingPages = false
    /// short confirmation shown in the status bar ("Copied [@key]")
    @Published private(set) var flash: String?
    private var flashGen = 0
    private let bibQ = DispatchQueue(label: "pdfsearch.bib", qos: .userInitiated)
    private var bibStamp: [String: Date] = [:]          // only touched on bibQ
    private var bibForIndex = BibIndex()                  // only touched on writeQ
    private var indexedPaths = Set<String>()              // NFC paths of indexed PDFs (main thread)
    /// nil = all PDFs, otherwise the path of an added folder
    @Published var scope: String? = UserDefaults.standard.string(forKey: "scope") {
        didSet {
            guard scope != oldValue else { return }
            UserDefaults.standard.set(scope, forKey: "scope")
            searching = true
            runSearchNow()
        }
    }

    private let writer: DB
    private let reader: DB
    /// index.sqlite
    private let indexFile: String
    private let writeQ = DispatchQueue(label: "pdfsearch.write", qos: .utility)
    private let readQ = DispatchQueue(label: "pdfsearch.read", qos: .userInitiated)
    private var searchGen = 0
    /// 2.22.1: the newest search asked for, readable on readQ. Each keystroke used to queue a whole search, and they
    /// ran one after another, so the list showed old results for several seconds after typing stopped (clicks landed
    /// on papers from the last search). Now a search that has been overtaken is skipped, or stopped mid-query.
    private let liveLock = NSLock()
    private var liveGen = 0
    private func markLive(_ g: Int) { liveLock.lock(); liveGen = g; liveLock.unlock() }
    private func isLive(_ g: Int) -> Bool { liveLock.lock(); defer { liveLock.unlock() }; return liveGen == g }
    /// true from a change of the words (or of Search in) until its results are on screen: the list meanwhile is the old one
    @Published private(set) var searching = false
    /// bumped when results arrive for other words or another Search in, so the list goes back to the top
    @Published private(set) var freshResults = 0
    private var shownFor = ""

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PDF Search", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("index.sqlite").path
        indexFile = file
        let w = DB(path: file)
        let err = w.setup()
        writer = w
        reader = DB(path: file)
        errorMessage = err
        let moved = LeavingObsidian.run()
        if !moved.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.showFlash("Moved \(moved.joined(separator: " and ")) into your Papers folder", seconds: 10)
            }
        }
        refresh()
        numberPagesOnceAtLaunch()       // 2.26: once per Mac, after the index is up to date
        // pick up edits to library.bib (or new reference .bib files) whenever the app comes to the front
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reloadBib()
            self?.checkPhotoInbox()
            self?.syncOwnNotesSoon()   // what you wrote in your paper notes since
        }
        // new photos are picked up on their own while the app is open
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.checkPhotoInbox() }
    }

    private func noDetailsAlert() {
        let alert = NSAlert()
        alert.messageText = "No citation details for this PDF yet"
        alert.informativeText = "PDF Search only knows the details of items in your library.bib (and reference .bib files inside your Papers folders). Add an entry for it to library.bib, and name the PDF after its key."
        alert.runModal()
    }

    // MARK: bibliography

    /// Re-read library.bib plus any .bib file in an added folder or the folders directly inside it.
    func reloadBib(force: Bool = false) {
        let roots = Array(Set(folders.filter { $0.isRoot }.map(\.path) + [Paths.papers]))
        let libPath = Paths.libraryBib
        bibQ.async {
            let fm = FileManager.default
            var files: [(path: String, isLibrary: Bool)] = [(libPath, true)]
            for root in roots {
                var dirs = [root]
                for k in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where !k.hasPrefix(".") {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: root + "/" + k, isDirectory: &isDir), isDir.boolValue { dirs.append(root + "/" + k) }
                }
                for d in dirs {
                    for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.lowercased().hasSuffix(".bib") {
                        let p = d + "/" + f
                        if p != libPath && !files.contains(where: { $0.path == p }) { files.append((p, false)) }
                    }
                }
            }
            var stamp: [String: Date] = [:]
            for f in files {
                stamp[f.path] = ((try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date) ?? .distantPast
            }
            guard force || stamp != self.bibStamp else { return }
            self.bibStamp = stamp
            var all: [BibEntry] = []
            for f in files {
                guard let data = fm.contents(atPath: f.path) else { continue }
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                all += BibParser.parse(text, inLibrary: f.isLibrary)
            }
            let index = BibIndex(entries: all)
            DispatchQueue.main.async {
                self.bib = index
                self.runSearchNow()
            }
            self.writeQ.async {
                self.bibForIndex = index
                self.applyBibToIndex(index)
            }
        }
    }

    /// Make PDFs findable by their title, authors, year and citation key (the "page 0" row of each file).
    private func applyBibToIndex(_ bib: BibIndex) {
        var rows: [(Int, String)] = []
        for (path, k) in writer.knownFiles() {
            guard let e = bib.entry(forPath: path) else { continue }
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                .replacingOccurrences(of: "_", with: " ")
            rows.append((k.id, name + "\n" + e.searchText))
        }
        if !rows.isEmpty { writer.setNameRows(rows) }
    }

    /// Copy a citation for an entry (or the PDF at `path`). Reference entries (e.g. from a conference archive's .bib)
    /// are first added to library.bib with a new key.
    func cite(entry: BibEntry?, path: String?, style: CiteStyle) {
        guard var e = entry ?? path.flatMap({ bib.entry(forPath: $0) }) else {
            noDetailsAlert()
            return
        }
        var added = false
        if !e.inLibrary {
            guard let r = ensureInLibrary(e) else { return }
            e = r.entry
            added = r.added
        }
        let text: String
        switch style {
        case .pandoc: text = "[@\(e.key)]"
        case .latex: text = "\\cite{\(e.key)}"
        case .key: text = e.key
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showFlash("Copied \(text)" + (added ? " · added to library.bib" : ""))
    }

    /// A reference entry (e.g. from a conference archive) becomes a library entry with a regular key.
    /// Returns nil if library.bib couldn't be written (an alert explains why).
    func ensureInLibrary(_ e: BibEntry) -> (entry: BibEntry, added: Bool)? {
        if e.inLibrary { return (e, false) }
        // already in the library under another key (same DOI or same PDF)?
        let doi = e.fields["doi"]?.lowercased()
        if let existing = bib.entries.first(where: { x in
            x.inLibrary && ((doi != nil && x.fields["doi"]?.lowercased() == doi) || (x.file != nil && x.file == e.file))
        }) {
            return (existing, false)
        }
        let key = CiteKey.make(for: e, existing: bib.libraryKeys)
        var fields = e.raw
        fields["file"] = nil
        let text = BibWriter.format(type: e.type, key: key, fields: fields, file: e.file)
        do {
            try BibWriter.append(text, to: URL(fileURLWithPath: Paths.libraryBib))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't add the entry to library.bib"
            alert.informativeText = "\(Paths.libraryBib)\n\n\(error.localizedDescription)"
            alert.runModal()
            return nil
        }
        let newEntry = BibEntry(type: e.type, key: key, fields: e.fields, raw: fields, inLibrary: true, file: e.file)
        bib = BibIndex(entries: bib.entries + [newEntry])
        reloadBib(force: true)
        return (newEntry, true)
    }

    // MARK: margin notes → search index

    /// Called after the open PDF was saved with new/changed highlights or notes.
    func afterSave(path: String, notes: [MarginNote], summary: String) {
        let now = Date().timeIntervalSince1970
        writeQ.async {
            self.writer.markEdited(path, at: now)              // for Recently Edited (also counts removals)
            self.index([URL(fileURLWithPath: path)])           // so new notes are searchable
        }
        var entry = bib.entry(forPath: path)
        if let e = entry, !e.inLibrary, !notes.isEmpty || !summary.isEmpty { entry = ensureInLibrary(e)?.entry ?? e }
        Marginalia.mirror(pdfPath: path, entry: entry, notes: notes, summary: summary)
    }

    /// File ▸ Write Notes for All Annotated PDFs: a note for every PDF that has highlights or notes.
    func exportAllMarginalia() {
        showFlash("Writing paper notes…")
        writeQ.async {
            let paths = Array(self.writer.knownFiles().keys).sorted()
            DispatchQueue.global(qos: .utility).async {
                var written = 0
                for (i, p) in paths.enumerated() {
                    autoreleasepool {
                        guard let doc = PDFDocument(url: URL(fileURLWithPath: p)), !doc.isLocked else { return }
                        let notes = Marginalia.collect(doc)
                        let summary = Marginalia.summary(doc)
                        guard !notes.isEmpty || !summary.isEmpty else { return }
                        DispatchQueue.main.sync {
                            var entry = self.bib.entry(forPath: p)
                            if let e = entry, !e.inLibrary { entry = self.ensureInLibrary(e)?.entry ?? e }
                            Marginalia.mirror(pdfPath: p, entry: entry, notes: notes, summary: summary)
                        }
                        written += 1
                    }
                    if i % 100 == 0 {
                        let n = i
                        DispatchQueue.main.async { self.showFlash("Writing paper notes… \(n) of \(paths.count) PDFs checked") }
                    }
                }
                let total = written
                DispatchQueue.main.async {
                    self.showFlash(Paths.writeNotes ? "Wrote \(total) paper notes to \(Marginalia.folder.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" : "Paper notes are turned off in Settings")
                }
            }
        }
    }

    /// PDFs/folders opened with the app, and pdfsearch://open?file=…&page=… links.
    func handle(_ urls: [URL]) {
        var files: [URL] = []
        for u in urls {
            if u.scheme == "pdfsearch" {
                let items = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard let file = items.first(where: { $0.name == "file" })?.value else { continue }
                let page = Int(items.first(where: { $0.name == "page" })?.value ?? "") ?? 0
                let path = Paths.absolute(file)
                // SwiftUI and the app delegate can both deliver the same link
                if let last = linkRequest, last.path == path, last.page == page,
                   Date().timeIntervalSince(lastLinkTime) < 1 { continue }
                lastLinkTime = Date()
                linkRequest = LinkRequest(path: path, page: page, n: (linkRequest?.n ?? 0) + 1)
                NSApp.activate(ignoringOtherApps: true)
            } else if u.isFileURL {
                files.append(u)
            }
        }
        if !files.isEmpty { add(files) }
    }

    func showFlash(_ message: String, seconds: Double = 3) {
        flashGen += 1
        let g = flashGen
        flash = message
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { if g == self.flashGen { self.flash = nil } }
    }

    private static func onUnpluggedVolume(_ path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return false }
        let parts = path.split(separator: "/")
        return parts.count >= 2 && !FileManager.default.fileExists(atPath: "/Volumes/" + parts[1])
    }

    // MARK: adding & updating

    /// Add Folder to Search…: index a folder without adding anything to the bibliography.
    func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Search This Folder"
        panel.message = "Choose a folder of PDFs to make searchable"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    /// Add Paper (PDF)…: pick PDFs, then confirm each one's citation details.
    func choosePapers() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "Add"
        panel.message = "Choose PDFs to add to your library"
        if panel.runModal() == .OK { handleDropped(panel.urls) }
    }

    /// Show the Add card for each file in turn (nil = book/chapter without a PDF).
    func requestAdd(_ files: [URL?]) {
        addQueue += files
        if addRequest == nil { nextAdd() }
    }

    /// Add Web Page… (⌘L): the Add card, waiting for an address.
    func requestWebPage() {
        guard addRequest == nil else { return }
        addRequest = AddRequest(file: nil, web: true)
    }

    func nextAdd() {
        guard addRequest == nil, !addQueue.isEmpty else { return }
        let f = addQueue.removeFirst()
        DispatchQueue.main.async { self.addRequest = AddRequest(file: f) }
    }

    /// Dropped onto the window: photos become book pages; folders become searchable; PDFs already in the
    /// bibliography are just indexed; new PDFs get the Add card (or, for many at once, the choice of just
    /// searching them).
    func handleDropped(_ urls: [URL]) {
        var folders: [URL] = [], known: [URL] = [], new: [URL] = [], photos: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                // a folder of photos and no PDFs is a batch of book pages
                let inside = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                let images = inside.filter(Library.isPhoto)
                if !images.isEmpty, Library.findPDFs(in: u).isEmpty { photos += images } else { folders.append(u) }
            }
            else if Library.isPhoto(u) { photos.append(u) }
            else if u.pathExtension.lowercased() == "pdf" {
                if bib.entry(forPath: u.standardizedFileURL.path) != nil { known.append(u) } else { new.append(u) }
            }
        }
        if !folders.isEmpty || !known.isEmpty { add(folders + known) }
        if !photos.isEmpty { addPhotos(photos) }
        // everything imported gets its details: a folder stays where it is, and its PDFs are looked up in the background
        let inFolders = folders.flatMap { Library.findPDFs(in: $0) }
        if !inFolders.isEmpty { lookUpDetails(inFolders, inPlace: true) }
        guard !new.isEmpty else { return }
        if new.count > 3 {
            add(new)        // searchable straight away; filed in Papers/Library as their details are found
            lookUpDetails(new, inPlace: false)
        } else {
            requestAdd(new)
        }
    }

    /// Save a confirmed entry: move/copy the PDF to Library/<key>.pdf and append to library.bib.
    @discardableResult
    func addToLibrary(type: String, key: String, fields: [String: String], file: URL?, move: Bool,
                      inPlace: Bool = false, quiet: Bool = false) -> Bool {
        let fm = FileManager.default
        var dest: String?
        if inPlace, let src = file?.standardizedFileURL {
            dest = src.path
        } else if let src = file?.standardizedFileURL {
            let dir = Paths.libraryFolder
            var d = dir + "/" + key + ".pdf"
            if fm.fileExists(atPath: d) && d != src.path { d = dir + "/" + key + "-2.pdf" }
            do {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if src.path != d {
                    if move { try fm.moveItem(atPath: src.path, toPath: d) } else { try fm.copyItem(atPath: src.path, toPath: d) }
                    // the copy in Papers/Library is the one you search and read; your original is left where it was
                    // but forgotten, so a dropped PDF doesn't show twice (a moved one is dropped by the next refresh)
                    if !move { let original = src.path; writeQ.async { self.writer.exclude(original) } }
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't put the PDF in your Library folder"
                alert.informativeText = error.localizedDescription
                alert.runModal()
                return false
            }
            dest = d
        }
        let text = BibWriter.format(type: type, key: key, fields: fields, file: dest)
        do {
            try BibWriter.append(text, to: URL(fileURLWithPath: Paths.libraryBib))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't add the entry to library.bib"
            alert.informativeText = "\(Paths.libraryBib)\n\n\(error.localizedDescription)"
            alert.runModal()
            return false
        }
        if let e = BibParser.parse(text, inLibrary: true).first { bib = BibIndex(entries: bib.entries + [e]) }
        if quiet { return true }      // a batch reloads and rescans once, at the end
        reloadBib(force: true)
        refresh()   // index the new file and forget its old location
        showFlash("Added @\(key) to your library")
        if let d = dest {
            linkRequest = LinkRequest(path: d, page: 0, n: (linkRequest?.n ?? 0) + 1)
        } else {
            query = key
        }
        return true
    }

    func add(_ urls: [URL]) {
        writeQ.async {
            var pdfs: [URL] = []
            for u in urls {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    self.writer.addFolder(u.standardizedFileURL.path)
                    pdfs += Library.findPDFs(in: u)
                } else if u.pathExtension.lowercased() == "pdf" {
                    self.writer.unexclude(u.standardizedFileURL.path)
                    pdfs.append(u)
                }
            }
            self.index(pdfs)
        }
    }

    /// On launch (and ⌘R): drop deleted files, re-read changed ones, pick up new PDFs in added folders.
    func refresh() {
        writeQ.async {
            let fm = FileManager.default
            // ~/Papers is always part of the library
            if fm.fileExists(atPath: Paths.papers) { self.writer.addFolder(Paths.papers) }
            // forget added folders that no longer exist (moved or deleted), unless they're on an unplugged drive
            for f in self.writer.folders() where !fm.fileExists(atPath: f) && !Library.onUnpluggedVolume(f) {
                self.writer.removeFolder(f)
            }
            self.forgetFiledOriginals()
            var urls: [URL] = []
            for (path, k) in self.writer.knownFiles() {
                if fm.fileExists(atPath: path) {
                    urls.append(URL(fileURLWithPath: path))
                } else if !Library.onUnpluggedVolume(path) {
                    self.writer.removeFile(id: k.id)
                }
            }
            for folder in self.writer.folders() where fm.fileExists(atPath: folder) {
                urls += Library.findPDFs(in: URL(fileURLWithPath: folder, isDirectory: true))
            }
            self.index(urls)
            if self.syncOwnNotes() { DispatchQueue.main.async { self.runSearchNow() } }
        }
    }

    /// Runs on writeQ. A PDF added on its own (not inside a folder you search) whose exact copy is now in
    /// Papers/Library is forgotten, so only the Library copy shows. Before 2.12.1 a batch of dropped PDFs was
    /// indexed where it lay and then copied into Library, leaving both in the list; this tidies those up.
    private func forgetFiledOriginals() {
        let fm = FileManager.default
        let folders = writer.folders()
        let loose = writer.knownFiles().filter { f in
            !folders.contains { f.key == $0 || f.key.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } && fm.fileExists(atPath: f.key)
        }
        guard !loose.isEmpty else { return }
        let dir = Paths.libraryFolder
        var bySize: [Int: [String]] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.lowercased().hasSuffix(".pdf") && !name.hasPrefix(".") {
            let p = dir + "/" + name
            if let n = ((try? fm.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.intValue { bySize[n, default: []].append(p) }
        }
        for (path, _) in loose {
            guard let n = ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue, n > 0,
                  let same = bySize[n] else { continue }
            if same.contains(where: { $0 != path && fm.contentsEqual(atPath: $0, andPath: path) }) { writer.exclude(path) }
        }
    }

    // MARK: the papers your draft cites

    /// From `Writing`: the keys cited in the open draft (empty and nil when none is open).
    func setCited(_ counts: [String: Int], title: String?) {
        guard counts != cited || title != citedTitle else { return }
        let keysChanged = Set(counts.keys) != Set(cited.keys)
        cited = counts
        citedTitle = title
        if scope == Library.citedScope && (keysChanged || counts.isEmpty) { runSearchNow() }
    }

    /// For Search in ▸ Cited in… (main thread): the PDFs to list, and entries with no PDF (with their place in bib.entries).
    private func citedPapers(bib: BibIndex, indexed: Set<String>) -> (paths: Set<String>, entries: [(Int, BibEntry)]) {
        var paths = Set<String>(), entries: [(Int, BibEntry)] = [], stems = Set<String>()
        let lib = Paths.libraryFolder
        for key in cited.keys.map(BibIndex.norm) {
            guard let e = bib.libraryByStem[key] else { stems.insert(key); continue }
            if let f = e.file, indexed.contains(BibIndex.norm(f)) { paths.insert(BibIndex.norm(f)) }
            else if indexed.contains(BibIndex.norm(lib + "/" + key + ".pdf")) { paths.insert(BibIndex.norm(lib + "/" + key + ".pdf")) }
            else if let i = bib.entries.firstIndex(where: { $0.inLibrary && $0.key == key }) { entries.append((i, e)) }
        }
        if !stems.isEmpty {
            // a key that's a PDF's file name (a PDF with no details)
            for p in indexed where stems.contains(((p as NSString).lastPathComponent as NSString).deletingPathExtension)
                && bib.entry(forPath: p)?.inLibrary != true {
                paths.insert(p)
            }
        }
        return (paths, entries)
    }

    func syncOwnNotesSoon() {
        writeQ.async { if self.syncOwnNotes() { DispatchQueue.main.async { self.runSearchNow() } } }
    }

    /// Runs on writeQ. Makes what you write in the paper notes (@key.md, below the automatic section)
    /// searchable. Only files changed since last time are read. Returns true if anything changed.
    private func syncOwnNotes() -> Bool {
        guard Paths.writeNotes else {
            // paper notes are off (2.17): forget paragraphs indexed from them before
            let known = writer.noteFiles()
            for (_, k) in known { writer.removeNoteFile(id: k.id) }
            return !known.isEmpty
        }
        let dir = Paths.notesFolder
        let fm = FileManager.default
        var isDir: ObjCBool = false
        // folder missing (e.g. the USB stick isn't plugged in): leave things as they are
        guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { return false }
        var current: [String: Double] = [:]
        for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.lowercased().hasSuffix(".md") && !f.hasPrefix(".") {
            let p = dir + "/" + f
            current[p] = ((try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
        let known = writer.noteFiles()
        var changed = false
        for (p, k) in known where current[p] == nil {
            writer.removeNoteFile(id: k.id)
            changed = true
        }
        for (p, m) in current {
            if let k = known[p], abs(k.mtime - m) < 0.001 { continue }
            guard let text = try? String(contentsOfFile: p, encoding: .utf8) else { continue }
            let own = OwnNotes.parse(text, fileName: (p as NSString).lastPathComponent)
            // a rewrite of the automatic section alone changes nothing searchable
            let before = known[p].map { writer.ownParagraphs(noteFileID: $0.id) }
            writer.storeNoteFile(path: p, mtime: m, pdf: own.pdf, key: own.key, paragraphs: own.paragraphs)
            if before != own.paragraphs { changed = true }
        }
        return changed
    }

    /// The paper's Markdown note (@key.md), if there is one.
    func paperNotePath(forPDF path: String) -> String? {
        let p = Marginalia.notePath(pdfPath: path, entry: bib.entry(forPath: path))
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    func paperNotePath(for hit: Hit) -> String? {
        if let p = hit.note?.notePath { return p }
        if !hit.path.isEmpty { return paperNotePath(forPDF: hit.path) }
        if let e = hit.entry {
            let p = Marginalia.folder + "/" + Marginalia.noteFileName(key: e.key)
            return FileManager.default.fileExists(atPath: p) ? p : nil
        }
        return nil
    }

    /// Open the paper's Markdown note, creating it first
    /// if there isn't one yet, so there's somewhere to write before you've highlighted anything.
    func openPaperNote(pdf path: String) {
        if let note = ensurePaperNote(pdf: path) { Marginalia.openNote(note) }
    }

    func openPaperNote(entry: BibEntry) {
        if let note = ensurePaperNote(entry: entry) { Marginalia.openNote(note) }
    }

    /// The paper's note, created first if needed. nil if notes are turned off or it couldn't be written.
    @discardableResult
    func ensurePaperNote(pdf path: String) -> String? {
        var entry = bib.entry(forPath: path)
        if let e = entry, !e.inLibrary { entry = ensureInLibrary(e)?.entry ?? e }
        let note = Marginalia.notePath(pdfPath: path, entry: entry)
        if !FileManager.default.fileExists(atPath: note) {
            guard Paths.writeNotes else { showFlash("Paper notes are turned off in Settings (⌘,)"); return nil }
            let doc = PDFDocument(url: URL(fileURLWithPath: path))
            Marginalia.mirror(pdfPath: path, entry: entry, notes: doc.map(Marginalia.collect) ?? [],
                              summary: doc.map(Marginalia.summary) ?? "", create: true)
        }
        return FileManager.default.fileExists(atPath: note) ? note : nil
    }

    /// The same for a book or other entry without a PDF.
    @discardableResult
    func ensurePaperNote(entry e0: BibEntry) -> String? {
        var e = e0
        if !e.inLibrary { e = ensureInLibrary(e)?.entry ?? e }
        let note = Marginalia.folder + "/" + Marginalia.noteFileName(key: e.key)
        if !FileManager.default.fileExists(atPath: note) {
            guard Paths.writeNotes else { showFlash("Paper notes are turned off in Settings (⌘,)"); return nil }
            var t = "---\ncitekey: \(e.key)\ntitle: \(Marginalia.yaml(e.title))\n"
            if !e.people.isEmpty { t += "authors: \(Marginalia.yaml(e.people.joined(separator: "; ")))\n" }
            if !e.year.isEmpty { t += "year: \(e.year)\n" }
            t += "---\n\n# \(e.title.isEmpty ? e.key : e.title)\n\n\(e.shortCite) · `[@\(e.key)]`\n\n## Notes\n\n"
            do {
                try FileManager.default.createDirectory(atPath: Marginalia.folder, withIntermediateDirectories: true)
                try t.write(toFile: note, atomically: true, encoding: .utf8)
            } catch {
                showFlash("Couldn't write the note: \(error.localizedDescription)"); return nil
            }
        }
        return note
    }

    func openPaperNote(for hit: Hit) {
        if let p = hit.note?.notePath { Marginalia.openNote(p) }
        else if !hit.path.isEmpty { openPaperNote(pdf: hit.path) }
        else if let e = hit.entry { openPaperNote(entry: e) }
    }

    /// Every note tagged #tag (a tag chip on a note card).
    func showTag(_ tag: String) {
        scope = Library.myNotesScope
        query = "#" + tag
    }

    /// “quote” [@key, p. 12], and the paper's entry (nil when it has no citation details).
    func quoteWithCitation(_ quote: String, pageLabel: String, entry: BibEntry?, path: String?) -> (text: String, entry: BibEntry?) {
        var e = entry ?? path.flatMap { bib.entry(forPath: $0) }
        if let x = e, !x.inLibrary { e = ensureInLibrary(x)?.entry ?? x }
        let cite = e.map { pageLabel.isEmpty ? " [@\($0.key)]" : " [@\($0.key), p. \(pageLabel)]" } ?? ""
        return ("“\(quote)”" + cite, e)
    }

    /// “quote” [@key, p. 12], ready to paste into a draft.
    func copyQuote(_ quote: String, pageLabel: String, entry: BibEntry?, path: String?) {
        let q = quoteWithCitation(quote, pageLabel: pageLabel, entry: entry, path: path)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(q.text, forType: .string)
        showFlash(q.entry == nil ? "Copied the quote (this paper has no citation details yet)" : "Copied the quote with [@\(q.entry!.key)]")
    }

    /// “quote” [@key, p. 12] put into the note open in Writing, at its cursor.
    func insertQuote(_ quote: String, pageLabel: String, entry: BibEntry? = nil, path: String?) {
        let oneLine = quote.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
        let q = quoteWithCitation(oneLine, pageLabel: pageLabel, entry: entry, path: path)
        guard let title = DraftTarget.shared.title, let pane = Writing.shared.insert(q.text) else {
            showFlash("Open a note in Writing first (⌘2)")
            return
        }
        let into = pane == .lot ? "the parking lot of “\(title)”" : "“\(title)”"
        showFlash(q.entry == nil ? "Added the quote to \(into) (this paper has no citation details yet)"
                                 : "Added the quote with [@\(q.entry!.key)] to \(into)")
    }

    func remove(_ ids: [Int]) {
        let paths = results.filter { ids.contains($0.id) }.map(\.path)
        writeQ.async {
            for p in paths { self.writer.exclude(p) }
            self.publishCount()
            DispatchQueue.main.async { self.runSearchNow() }
        }
    }

    func confirmClear() {
        let alert = NSAlert()
        alert.messageText = "Clear the whole index?"
        alert.informativeText = "Your PDFs aren't touched — PDF Search just forgets them. You can drag them in again any time."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        writeQ.async {
            self.writer.clear()
            self.publishCount()
            DispatchQueue.main.async { self.runSearchNow() }
        }
    }

    /// Runs on writeQ. Extracts text in parallel, writes serially.
    private func index(_ urls: [URL]) {
        let known = writer.knownFiles()
        let excluded = writer.excludedPaths()
        var seen = Set<String>()
        var todo: [(path: String, mtime: Double, size: Int)] = []
        for u in urls {
            let p = u.standardizedFileURL.path
            guard seen.insert(p).inserted, !excluded.contains(p),
                  let a = try? FileManager.default.attributesOfItem(atPath: p) else { continue }
            let m = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let s = (a[.size] as? NSNumber)?.intValue ?? 0
            if let k = known[p], abs(k.mtime - m) < 0.001, k.size == s { continue }
            todo.append((p, m, s))
        }
        publishCount()
        guard !todo.isEmpty else {
            DispatchQueue.main.async { self.progress = nil; self.reloadBib(); self.runSearchNow() }
            return
        }
        let total = todo.count
        DispatchQueue.main.async { self.progress = (0, total) }
        // 2.26: PDFs new to the index, in a folder you search (not one dropped from elsewhere, which is copied
        // into Library first), get their printed page numbers before they're read
        let searched = writer.folders().map { $0.hasSuffix("/") ? $0 : $0 + "/" }

        let ops = OperationQueue()
        ops.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        let lock = NSLock()
        var done = 0
        for item in todo {
            ops.addOperation {
                var item = item
                if known[item.path] == nil, searched.contains(where: { item.path.hasPrefix($0) }), Library.numberNewPDF(item.path),
                   let a = try? FileManager.default.attributesOfItem(atPath: item.path) {
                    item = (item.path, (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? item.mtime, (a[.size] as? NSNumber)?.intValue ?? item.size)
                }
                let ex = autoreleasepool { Library.extract(URL(fileURLWithPath: item.path)) }
                lock.lock()
                self.writer.store(path: item.path, mtime: item.mtime, size: item.size, pages: ex?.pages, notes: ex?.notes ?? [],
                                  edited: ex?.edited)
                done += 1
                let d = done
                lock.unlock()
                if d % 5 == 0 || d == total {
                    DispatchQueue.main.async { self.progress = (d, total) }
                }
                if d % 100 == 0 {
                    let n = d
                    DispatchQueue.main.async { if n > 0 { self.runSearchNow() } }
                }
            }
        }
        ops.waitUntilAllOperationsAreFinished()
        applyBibToIndex(bibForIndex)
        publishCount()
        DispatchQueue.main.async { self.progress = nil; self.reloadBib(); self.runSearchNow() }
    }

    private func publishCount() {
        let n = writer.count(scope: nil)
        let f = writer.folderList()
        let paths = Set(writer.knownFiles().keys.map(BibIndex.norm))
        DispatchQueue.main.async {
            self.docCount = n
            self.folders = f
            self.indexedPaths = paths
            if let s = self.scope, s != Library.myNotesScope, s != Library.recentScope, s != Library.addedScope, s != Library.citedScope,
               s != Library.viewedScope,
               !f.contains(where: { $0.path == s }) { self.scope = nil }
        }
    }

    func renameFolder(_ path: String) {
        let current = folders.first { $0.path == path }?.name ?? ""
        let alert = NSAlert()
        alert.messageText = "Rename folder"
        alert.informativeText = "This only changes the name shown in PDF Search, not the folder itself."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = current
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        writeQ.async {
            self.writer.renameFolder(path, to: name.isEmpty ? nil : name)
            self.publishCount()
        }
    }

    func removeFolder(_ path: String) {
        let name = folders.first { $0.path == path }?.name ?? (path as NSString).lastPathComponent
        let alert = NSAlert()
        alert.messageText = "Remove “\(name)” from PDF Search?"
        alert.informativeText = "Its PDFs stay exactly where they are — PDF Search just stops indexing them. You can drag the folder in again any time."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        writeQ.async {
            self.writer.removeFolder(path)
            self.publishCount()
            DispatchQueue.main.async { self.runSearchNow() }
        }
    }

    static func findPDFs(in dir: URL) -> [URL] {
        guard let en = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        for case let u as URL in en where u.pathExtension.lowercased() == "pdf" { out.append(u) }
        return out
    }

    /// Text of every page, plus your highlights and notes (for My Notes), or nil if the PDF can't be opened.
    static func extract(_ url: URL) -> (pages: [String], notes: [IndexedNote], edited: Double?)? {
        guard let doc = PDFDocument(url: url), !doc.isLocked else { return nil }
        var pages: [String] = []
        pages.reserveCapacity(doc.pageCount)
        var annotated = false
        var edited: Double?      // newest highlight/note date (set by PDF Search when you change one)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { pages.append(""); continue }
            var text = page.string ?? ""
            // your margin notes are part of the page, so searching finds them
            let marks = page.annotations.filter(Marginalia.isMarkup)
            if !marks.isEmpty { annotated = true }
            for m in marks {
                if let d = m.modificationDate?.timeIntervalSince1970, d > (edited ?? 0), d < Date().timeIntervalSince1970 + 86_400 { edited = d }
            }
            let notes = marks.compactMap { $0.contents }.filter { !$0.isEmpty }
            if !notes.isEmpty { text += "\n" + notes.joined(separator: "\n") }
            pages.append(text)
        }
        var notes: [IndexedNote] = []
        if annotated {
            let s = Marginalia.summary(doc)
            if !s.isEmpty { notes.append(IndexedNote(kind: "s", page: 0, label: "", quote: "", comment: s)) }
            for n in Marginalia.collect(doc) where !(n.quote.isEmpty && n.comment.isEmpty) {
                notes.append(IndexedNote(kind: n.level == .essential ? "e" : "h", page: n.pageIndex, label: n.pageLabel,
                                         quote: n.quote, comment: n.comment))
            }
        }
        return (pages, notes, edited)
    }

    // MARK: searching

    private func scheduleSearch() {
        searchGen += 1
        let g = searchGen
        markLive(g)             // a search still running for the earlier words stops now
        searching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if g == self.searchGen { self.runSearchNow() }
        }
    }

    func runSearchNow() {
        searchGen += 1
        let g = searchGen
        markLive(g)
        let q = query
        let shown = q + "\u{0}" + (self.scope ?? "")
        let myNotes = self.scope == Library.myNotesScope
        let added = self.scope == Library.addedScope
        let viewed = self.scope == Library.viewedScope
        let recent = self.scope == Library.recentScope || added || viewed
        let marked = self.scope == Library.citedScope
        let scope = (!myNotes && !recent && !marked) ? self.scope : nil
        let bib = self.bib
        let indexed = self.indexedPaths
        let wanted: (paths: Set<String>, entries: [(Int, BibEntry)]) = marked ? citedPapers(bib: bib, indexed: indexed) : (paths: Set<String>(), entries: [])
        let counts = Dictionary(cited.map { (BibIndex.norm($0.key), $0.value) }, uniquingKeysWith: +)
        readQ.async {
            // overtaken while waiting its turn (more typing): don't run it; overtaken while running: SQLite stops it
            guard self.isLive(g) else { return }
            self.reader.stopWhen { !self.isLive(g) }
            defer { self.reader.stopWhen(nil) }
            let (fts, terms0, parts0) = Library.parse(q)
            let empty = q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // near misses ("Blaser" → also "Blasser"), and what the details of each paper must hold
            let wide = Library.widen(parts: parts0, terms: terms0, vocab: Library.detailWords(bib))
            let parts = wide.parts, terms = wide.terms, groups = wide.groups
            let together = Library.togetherPhrase(q).map { self.reader.fileIDs(matching: $0, scope: nil) } ?? []
            // what was typed first; papers found only through a near miss after them
            func found(_ scope: String?) -> [Hit] {
                let exact = self.reader.search(all: parts0, scope: scope)
                guard parts != parts0 else { return exact }
                let have = Set(exact.map { $0.id })
                return exact + self.reader.search(all: parts, scope: scope).filter { !have.contains($0.id) }
            }
            // a paper whose details match but whose text doesn't (a scan without text, a name only on the cover)
            func detailHits(_ have: [Hit], allowed: (Int) -> Bool, scope: String?) -> [Hit] {
                guard !groups.isEmpty else { return [] }
                let listed = Set(have.map { BibIndex.norm($0.path) })
                var byPath: [String: Int]? = nil
                var out: [Hit] = []
                for (i, e) in bib.entries.enumerated() where i < bib.searchBlobs.count {
                    guard let f = e.file, Library.detailsMatch(bib.searchBlobs[i], groups) else { continue }
                    let p = BibIndex.norm(f)
                    guard indexed.contains(p), !listed.contains(p) else { continue }
                    if byPath == nil {
                        byPath = Dictionary(self.reader.allFiles(scope: scope).map { (BibIndex.norm($0.path), $0.id) },
                                            uniquingKeysWith: { a, _ in a })
                    }
                    guard let id = byPath?[p], allowed(id), !out.contains(where: { $0.id == id }) else { continue }
                    out.append(Hit(id: id, path: f, page: 0, badge: "in details", snippet: nil, entry: e))
                }
                return out
            }
            if marked {
                // the papers the draft cites, most cited first; typing searches just those
                var hits: [Hit]
                if empty {
                    hits = self.reader.allFiles(scope: nil).filter { wanted.paths.contains(BibIndex.norm($0.path)) }
                } else if fts.isEmpty {
                    hits = []
                } else {
                    hits = found(nil).filter { wanted.paths.contains(BibIndex.norm($0.path)) }
                    self.attachNotes(&hits, fts: fts, scope: nil, bib: bib, indexed: indexed)
                }
                for i in hits.indices where hits[i].entry == nil { hits[i].entry = bib.entry(forPath: hits[i].path) }
                if !empty {
                    hits += detailHits(hits, allowed: { _ in true }, scope: nil).filter { wanted.paths.contains(BibIndex.norm($0.path)) }
                    hits = Library.rank(hits, groups: groups, together: together, bib: bib)
                }
                for (i, e) in wanted.entries where empty || (!fts.isEmpty && Library.detailsMatch(bib.searchBlobs[i], groups)) {
                    hits.append(Hit(id: -(i + 1), path: "", page: 0, badge: e.kindLabel + " · no PDF", snippet: nil, entry: e))
                }
                if empty {
                    func n(_ h: Hit) -> Int {
                        let k = h.entry?.key ?? ((h.path as NSString).lastPathComponent as NSString).deletingPathExtension
                        return counts[BibIndex.norm(k)] ?? 0
                    }
                    hits.sort { n($0) != n($1) ? n($0) > n($1) : $0.sortKey.localizedStandardCompare($1.sortKey) == .orderedAscending }
                }
                DispatchQueue.main.async {
                    guard g == self.searchGen else { return }
                    self.publish(hits, for: shown)
                    self.scopedCount = hits.count
                    if self.terms != terms { self.terms = terms }
                }
                return
            }
            if recent {
                // papers you've worked on (or added, or looked at), newest first; typing searches just those
                let looked = viewed ? self.reader.viewedFiles() : []
                let rec: [(id: Int, path: String, time: Double)] = viewed ? looked.map { (id: $0.id, path: $0.path, time: $0.time) }
                                 : (added ? self.reader.addedFiles() : self.reader.recentFiles())
                let times = Dictionary(rec.map { ($0.id, $0.time) }, uniquingKeysWith: { a, b in max(a, b) })
                // Recently Viewed opens each paper at the page you were on
                let pages = Dictionary(looked.map { ($0.id, $0.page) }, uniquingKeysWith: { a, _ in a })
                var hits: [Hit]
                if empty {
                    hits = rec.map { Hit(id: $0.id, path: $0.path, page: pages[$0.id] ?? 0, badge: Library.when($0.time), snippet: nil) }
                } else if fts.isEmpty {
                    hits = []
                } else {
                    // typing: best match first (only among these papers)
                    hits = found(nil)
                        .compactMap { h -> Hit? in
                            guard let t = times[h.id] else { return nil }
                            return Hit(id: h.id, path: h.path, page: h.page, badge: Library.when(t), snippet: h.snippet)
                        }
                }
                for i in hits.indices { hits[i].entry = bib.entry(forPath: hits[i].path) }
                if !empty {
                    hits += detailHits(hits, allowed: { times[$0] != nil }, scope: nil).map { h in
                        Hit(id: h.id, path: h.path, page: 0, badge: Library.when(times[h.id] ?? 0), snippet: nil, entry: h.entry)
                    }
                    hits = Library.rank(hits, groups: groups, together: together, bib: bib)
                }
                DispatchQueue.main.async {
                    guard g == self.searchGen else { return }
                    self.publish(hits, for: shown)
                    self.scopedCount = hits.count
                    if self.terms != terms { self.terms = terms }
                }
                return
            }
            if myNotes {
                let hits = empty ? self.notedPapers(bib: bib, indexed: indexed)
                                 : (fts.isEmpty ? [] : self.noteHits(fts, tags: Marginalia.tags(in: q), bib: bib, indexed: indexed))
                DispatchQueue.main.async {
                    guard g == self.searchGen else { return }
                    self.publish(hits, for: shown)
                    self.scopedCount = hits.count
                    if self.terms != terms { self.terms = terms }
                }
                return
            }
            var hits: [Hit]
            if empty {
                hits = self.reader.allFiles(scope: scope)
            } else if fts.isEmpty {
                hits = []
            } else {
                hits = found(scope)
                self.attachNotes(&hits, fts: fts, scope: scope, bib: bib, indexed: indexed)
            }
            for i in hits.indices where hits[i].entry == nil { hits[i].entry = bib.entry(forPath: hits[i].path) }
            // library entries without an indexed PDF (books etc.) belong to the Library folder
            let lib = Paths.libraryFolder
            if scope == nil || scope == lib || lib.hasPrefix(scope! + "/") {
                let listed = Set(hits.compactMap { $0.path.isEmpty ? $0.entry?.key : nil })
                for (i, e) in bib.entries.enumerated() where e.inLibrary {
                    if listed.contains(e.key) { continue }
                    if let f = e.file, indexed.contains(BibIndex.norm(f)) { continue }
                    if indexed.contains(BibIndex.norm(lib + "/" + e.key + ".pdf")) { continue }
                    if !empty && !Library.detailsMatch(bib.searchBlobs[i], groups) { continue }
                    hits.append(Hit(id: -(i + 1), path: "", page: 0, badge: e.kindLabel + " · no PDF", snippet: nil, entry: e))
                }
            }
            if empty {
                hits.sort { $0.sortKey.localizedStandardCompare($1.sortKey) == .orderedAscending }
            } else {
                hits += detailHits(hits, allowed: { _ in true }, scope: scope)
                hits = Library.rank(hits, groups: groups, together: together, bib: bib)
            }
            let n = self.reader.count(scope: scope)
            DispatchQueue.main.async {
                guard g == self.searchGen else { return }
                self.publish(hits, for: shown)
                self.scopedCount = n
                if self.terms != terms { self.terms = terms }
            }
        }
    }

    /// New results on screen; back to the top of the list when they're for other words or another Search in.
    private func publish(_ hits: [Hit], for key: String) {
        results = hits
        searching = false
        if key != shownFor { shownFor = key; freshResults += 1 }
    }

    /// Separate words must all be in the PDF, anywhere in it, in any order; the last letters of a word may be
    /// missing ("access" finds "accessible"). "Quoted text" is an exact phrase. Capitals and accents are ignored.
    /// Commas and semicolons separate words like spaces do. A #tag is a term of its own.
    /// `fts` asks for every term in one row, which is how notes are matched; `parts` is each term alone.
    static func parse(_ q: String) -> (fts: String, terms: [String], parts: [String]) {
        var parts: [String] = []
        var terms: [String] = []
        let ns = q as NSString
        let re = try! NSRegularExpression(pattern: "\"([^\"]*)\"")
        let full = NSRange(location: 0, length: ns.length)
        for m in re.matches(in: q, range: full) {
            let phrase = ns.substring(with: m.range(at: 1))
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if hasWordChars(phrase) { parts.append("\"\(phrase)\""); terms.append(phrase) }
        }
        let rest = re.stringByReplacingMatches(in: q, range: full, withTemplate: " ")
            .replacingOccurrences(of: "\"", with: " ")
        var little: [String] = []
        for w in rest.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let word = String(w)
            guard hasWordChars(word) else { continue }
            if word.hasPrefix("#") {
                // a #tag is its own term (My Notes keeps only notes really tagged with it)
                let tag = String(word.drop(while: { $0 == "#" }))
                if hasWordChars(tag) { parts.append("\"\(tag)\""); terms.append(tag) }
            } else if stopWords.contains(word.lowercased()) {
                little.append(word)                // "the", "at": left out, unless they're all there is
            } else {
                parts.append("\"\(word)\"*")      // FTS5: * means the word may go on
                terms.append(word)
            }
        }
        if parts.isEmpty {
            for word in little { parts.append("\"\(word)\"*"); terms.append(word) }
        }
        return (parts.joined(separator: " "), terms, parts)
    }

    /// Little words a search leaves out (unless they're in "quotes" or all there is): nearly every paper has them.
    static let stopWords: Set<String> = ["a", "an", "the", "and", "or", "of", "at", "in", "on", "to", "for", "by", "with",
                                         "from", "as", "is", "are", "was", "were", "be", "it", "its", "this", "that",
                                         "into", "about", "but", "not", "no"]

    /// How many single-letter changes (a letter added, dropped, changed, or two swapped) turn one word into another.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var d = [[Int]](repeating: [Int](repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in 0...x.count { d[i][0] = i }
        for j in 0...y.count { d[0][j] = j }
        for i in 1...x.count {
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[x.count][y.count]
    }

    /// Words in your library's details (names, titles, keys) that a rare typed word is probably a misspelling of:
    /// one letter off (two for long words), same first letter. Common words aren't stretched ("music" stays "music").
    static func nearMisses(_ word: String, in vocab: [String: Int]) -> [String] {
        let w = BibIndex.fold(word)
        guard w.count >= 5, !w.contains(" "), let first = w.first, (vocab[w] ?? 0) <= 2 else { return [] }
        let most = w.count >= 9 ? 2 : 1
        var out: [(String, Int)] = []
        for (v, n) in vocab where v.first == first && abs(v.count - w.count) <= most && v != w && !v.hasPrefix(w) {
            let d = editDistance(w, v)
            if d <= most { out.append((v, n)) }
        }
        return out.sorted { $0.1 > $1.1 }.prefix(3).map { $0.0 }
    }

    /// The words in the details of everything in your .bib files, and in how many entries each is.
    private static var vocabCache: (count: Int, words: [String: Int])?
    static func detailWords(_ bib: BibIndex) -> [String: Int] {
        if let c = vocabCache, c.count == bib.entries.count { return c.words }
        var words: [String: Int] = [:]
        for blob in bib.searchBlobs {
            for w in Set(blob.split(separator: " ")) where w.count >= 3 { words[String(w), default: 0] += 1 }
        }
        vocabCache = (bib.entries.count, words)
        return words
    }

    /// Search terms with near misses added: each plain word may also match a likely correct spelling
    /// ("Blaser" also finds "Blasser"). `groups`: each term's spellings, folded, for matching a paper's details.
    static func widen(parts: [String], terms: [String], vocab: [String: Int])
        -> (parts: [String], terms: [String], groups: [[String]], also: [String]) {
        var outParts: [String] = [], outTerms = terms, groups: [[String]] = [], also: [String] = []
        for (p, t) in zip(parts, terms) {
            let folded = BibIndex.fold(t)
            if p.hasSuffix("*") {
                let near = nearMisses(t, in: vocab)
                if near.isEmpty { outParts.append(p) }
                else {
                    outParts.append("(" + ([p] + near.map { "\"\($0)\"*" }).joined(separator: " OR ") + ")")
                    outTerms += near
                    also += near
                }
                groups.append([folded] + near)
            } else {
                outParts.append(p)
                groups.append([folded])
            }
        }
        return (outParts, outTerms, groups, also)
    }

    /// Does a paper's details (title, authors, key, year, journal) hold every term (any of its spellings)?
    static func detailsMatch(_ blob: String, _ groups: [[String]]) -> Bool {
        !groups.isEmpty && groups.allSatisfy { g in g.contains { !$0.isEmpty && entryMatches(blob, [$0]) } }
    }

    /// Best matches first: papers whose details hold every term as typed, then with a near-miss spelling, then papers
    /// with the typed words together on a page, then papers whose details hold some of them, then the rest, each in
    /// the index's order (what was typed before near misses, best page first).
    static func rank(_ hits: [Hit], groups: [[String]], together: Set<Int>, bib: BibIndex) -> [Hit] {
        let typed = groups.map { Array($0.prefix(1)) }
        let blobs = Dictionary(zip(bib.entries.map { $0.id }, bib.searchBlobs), uniquingKeysWith: { a, _ in a })
        func tier(_ h: Hit) -> Int {
            let blob = h.entry.flatMap { blobs[$0.id] } ?? BibIndex.fold(h.entry?.searchText ?? h.name)
            if detailsMatch(blob, typed) { return 0 }
            if detailsMatch(blob, groups) { return 1 }
            if together.contains(h.id) { return 2 }
            if groups.contains(where: { g in g.contains { !$0.isEmpty && entryMatches(blob, [$0]) } }) { return 3 }
            return 4
        }
        var ranked: [(i: Int, t: Int, h: Hit)] = []
        for (i, h) in hits.enumerated() { ranked.append((i: i, t: tier(h), h: h)) }
        ranked.sort { a, b in
            if a.t != b.t { return a.t < b.t }
            return a.i < b.i
        }
        return ranked.map { $0.h }
    }

    /// The typed words, in order, as one phrase (quotes taken out), for "the words together": nil for one word.
    static func togetherPhrase(_ q: String) -> String? {
        let words = q.replacingOccurrences(of: "\"", with: " ")
            .split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" })
            .map(String.init).filter { hasWordChars($0) && !$0.hasPrefix("#") }
        guard words.count >= 2 else { return nil }
        return "\"" + words.joined(separator: " ") + "\""
    }

    /// Every term must match: a phrase anywhere, a word at the start of a word.
    static func entryMatches(_ blob: String, _ terms: [String]) -> Bool {
        for t in terms {
            if t.contains(" ") {
                if !blob.contains(t) { return false }
            } else if !(blob.hasPrefix(t) || blob.contains(" " + t)) {
                return false
            }
        }
        return true
    }

    private static func hasWordChars(_ s: String) -> Bool {
        s.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    /// "today 2:14 pm", "yesterday", "Tuesday", "Oct 28", "Oct 28, 2025"
    static func when(_ t: Double) -> String {
        let d = Date(timeIntervalSince1970: t)
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale.current
        if cal.isDateInToday(d) {
            f.dateFormat = "h:mm a"
            return "today " + f.string(from: d).lowercased()
        }
        if cal.isDateInYesterday(d) { return "yesterday" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 6 {
            f.dateFormat = "EEEE"
            return f.string(from: d)
        }
        f.dateFormat = cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return f.string(from: d)
    }

    // MARK: My Notes (runs on readQ)

    /// The PDF and bibliography entry a note belongs to. Notes in a PDF know their file; a paper
    /// note (.md) says which PDF in its frontmatter, or is found by its key.
    private func resolve(_ r: NoteRow, bib: BibIndex, indexed: Set<String>) -> (path: String, entry: BibEntry?) {
        if r.kind != "o" { return (r.filePath, bib.entry(forPath: r.filePath)) }
        var path = r.pdf.isEmpty ? "" : Paths.absolute(r.pdf)
        let byKey = bib.libraryByStem[r.key]
        if path.isEmpty, let f = byKey?.file { path = f }
        if !path.isEmpty && !indexed.contains(BibIndex.norm(path)) && !FileManager.default.fileExists(atPath: path) { path = "" }
        return (path, path.isEmpty ? byKey : (bib.entry(forPath: path) ?? byKey))
    }

    private static func info(_ r: NoteRow) -> NoteInfo {
        NoteInfo(kind: r.kind,
                 quote: r.quote.isEmpty ? nil : DB.highlight(r.quoteHL),
                 comment: r.comment.isEmpty ? nil : DB.highlight(r.commentHL),
                 quoteText: r.quote, commentText: r.comment,
                 pageIndex: r.page, pageLabel: r.label,
                 notePath: r.kind == "o" ? r.notePath : nil)
    }

    /// One line for a normal search result: the note that matched.
    private static func snippetLine(_ r: NoteRow) -> AttributedString {
        let label: String, body: String
        switch r.kind {
        case "s": label = "About this paper: "; body = r.commentHL
        case "o": label = "Your paper note: "; body = r.commentHL
        default:
            let star = r.kind == "e" ? "★ Essential · " : ""
            if r.quote.isEmpty || r.commentHL.contains("\u{2}") { label = star + "Your note: "; body = r.commentHL }
            else { label = star.isEmpty ? "You highlighted: " : star; body = "“" + r.quoteHL + "”" }
        }
        var a = AttributedString(label)
        a.font = Font.callout.weight(.semibold)
        a += DB.highlight(body)
        return a
    }

    /// Search in ▸ My Notes, with words typed: one result per note.
    private func noteHits(_ fts: String, tags: [String] = [], bib: BibIndex, indexed: Set<String>) -> [Hit] {
        // Essential passages first, otherwise best match first; "#tag" in the query keeps only notes tagged with it
        let rows = reader.searchNotes(fts)
            .filter { r in tags.allSatisfy { Marginalia.hasTag(r.comment + "\n" + r.quote, $0) } }
            .enumerated()
            .sorted { a, b in (a.element.kind == "e") != (b.element.kind == "e") ? a.element.kind == "e" : a.offset < b.offset }
            .map { $0.element }
        return rows.compactMap { (r: NoteRow) -> Hit? in
            let (path, entry) = resolve(r, bib: bib, indexed: indexed)
            if path.isEmpty && entry == nil { return nil }
            let badge: String
            switch r.kind {
            case "s": badge = "about this paper"
            case "o": badge = "paper note"
            default: badge = (r.kind == "e" ? "★ " : "") + (r.label.isEmpty ? "web page" : "p. " + r.label)
            }
            var h = Hit(id: r.rowid, path: path, page: r.kind == "o" ? 0 : r.page + 1, badge: badge, snippet: nil, entry: entry)
            h.note = Library.info(r)
            return h
        }
    }

    /// Search in ▸ My Notes, nothing typed: every paper you've written notes on.
    private func notedPapers(bib: BibIndex, indexed: Set<String>) -> [Hit] {
        var papers: [String: Hit] = [:]
        var counts: [String: Int] = [:]
        for f in reader.notedFiles() {
            let k = BibIndex.norm(f.path)
            papers[k] = Hit(id: f.id, path: f.path, page: 0, badge: "", snippet: nil, entry: bib.entry(forPath: f.path))
            counts[k] = f.count
        }
        for f in reader.ownNoteFiles() {
            let row = NoteRow(rowid: 0, filePath: "", notePath: f.path, pdf: f.pdf, key: f.key, kind: "o", page: 0, label: "",
                              quote: "", comment: "", quoteHL: "", commentHL: "", score: 0)
            let (path, entry) = resolve(row, bib: bib, indexed: indexed)
            if path.isEmpty && entry == nil { continue }
            let k = path.isEmpty ? "key:" + (entry?.key ?? f.key) : BibIndex.norm(path)
            if papers[k] == nil {
                papers[k] = Hit(id: -(f.id * NOTE_SLOTS), path: path, page: 0, badge: "", snippet: nil, entry: entry)
            }
            counts[k, default: 0] += f.count
        }
        return papers.map { (pair: (key: String, value: Hit)) -> Hit in
            let n = counts[pair.key] ?? 0
            let h = pair.value
            return Hit(id: h.id, path: h.path, page: 0, badge: n == 1 ? "1 note" : "\(n) notes", snippet: nil, entry: h.entry)
        }.sorted { $0.sortKey.localizedStandardCompare($1.sortKey) == .orderedAscending }
    }

    /// A normal search: show under each result the note of yours that matched, and add papers
    /// that only matched in your paper notes.
    private func attachNotes(_ hits: inout [Hit], fts: String, scope: String?, bib: BibIndex, indexed: Set<String>) {
        let rows = reader.searchNotes(fts)
        guard !rows.isEmpty else { return }
        var groups: [String: [NoteRow]] = [:]
        var where_: [String: (path: String, entry: BibEntry?)] = [:]
        var order: [String] = []
        for r in rows {
            let (path, entry) = resolve(r, bib: bib, indexed: indexed)
            if path.isEmpty {
                guard scope == nil, let e = entry else { continue }
                let k = "key:" + e.key
                if groups[k] == nil { order.append(k); where_[k] = (path, entry) }
                groups[k, default: []].append(r)
            } else {
                if let s = scope, !path.hasPrefix(s + "/") { continue }
                let k = BibIndex.norm(path)
                if groups[k] == nil { order.append(k); where_[k] = (path, entry) }
                groups[k, default: []].append(r)
            }
        }
        var at: [String: Int] = [:]
        for (i, h) in hits.enumerated() where !h.path.isEmpty { at[BibIndex.norm(h.path)] = i }
        for k in order {
            guard let rs = groups[k], let w = where_[k], let first = rs.first(where: { $0.kind == "e" }) ?? rs.first else { continue }
            if let i = at[k] {
                hits[i].noteSnippet = Library.snippetLine(first)
                hits[i].noteCount = rs.count
            } else {
                let id = first.kind == "o" ? first.rowid : first.rowid / NOTE_SLOTS
                var h = Hit(id: id, path: w.path, page: first.kind == "o" ? 0 : first.page + 1,
                            badge: "in your notes", snippet: nil, entry: w.entry)
                h.noteSnippet = Library.snippetLine(first)
                h.noteCount = rs.count
                hits.append(h)
            }
        }
    }
}

// MARK: - Bibliography (library.bib + reference .bib files)

/// One BibTeX entry. `fields` holds display-ready text (LaTeX decoded); `raw` holds values as written.
struct BibEntry: Identifiable {
    let type: String
    let key: String
    let fields: [String: String]
    let raw: [String: String]
    let inLibrary: Bool          // true = from library.bib (citable as is); false = a reference collection (e.g. a conference archive)
    let file: String?            // absolute path to the PDF, if any
    var id: String { (inLibrary ? "L:" : "R:") + key }

    var title: String { fields["title"] ?? "" }
    var year: String {
        let y = fields["year"] ?? fields["date"] ?? ""
        if let r = y.range(of: "[0-9]{4}", options: .regularExpression) { return String(y[r]) }
        return ""
    }
    /// Authors, or editors when there are no authors.
    var people: [String] {
        let s = fields["author"] ?? fields["editor"] ?? ""
        return s.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    static func lastName(_ person: String) -> String {
        if let comma = person.firstIndex(of: ",") { return String(person[..<comma]).trimmingCharacters(in: .whitespaces) }
        return person.split(separator: " ").last.map(String.init) ?? person
    }
    /// Organisations written in double braces in the .bib (`{{National Science Foundation}}`): shown whole,
    /// never cut down to a "surname".
    var organisations: Set<String> {
        let r = raw["author"] ?? raw["editor"] ?? ""
        var out: Set<String> = []
        for part in r.components(separatedBy: " and ") {
            let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.hasPrefix("{") && p.hasSuffix("}") { out.insert(BibParser.decodeLaTeX(p)) }
        }
        return out
    }
    /// "Cascone (2000)", "Fasciani & Goode (2021)", "Smith et al. (2019)", "National Science Foundation (2022)"
    var shortCite: String {
        let orgs = organisations
        let names = people.map { orgs.contains($0) ? $0 : BibEntry.lastName($0) }
        let who: String
        switch names.count {
        case 0: who = "Anon."
        case 1: who = names[0]
        case 2: who = "\(names[0]) & \(names[1])"
        default: who = "\(names[0]) et al."
        }
        return year.isEmpty ? who : "\(who) (\(year))"
    }
    var container: String {
        fields["journal"] ?? fields["journaltitle"] ?? fields["booktitle"] ?? fields["publisher"] ?? ""
    }
    /// Text that makes the entry findable by author, title, year and key.
    var searchText: String {
        ([key, title, fields["author"] ?? "", fields["editor"] ?? "", year, container]).joined(separator: "\n")
    }
    var kindLabel: String {
        switch type {
        case "book": return "Book"
        case "incollection", "inbook": return "Chapter"
        case "article": return "Article"
        case "inproceedings", "conference": return "Paper"
        case "phdthesis", "mastersthesis", "thesis": return "Thesis"
        case "online": return "Web page"
        default: return type.capitalized
        }
    }
}

/// Everything loaded from the .bib files, looked up by PDF path or file name.
struct BibIndex {
    var entries: [BibEntry] = []
    var byPath: [String: BibEntry] = [:]          // NFC path → entry
    var libraryByStem: [String: BibEntry] = [:]   // "cascone2000aesthetics" → entry (PDFs named by key)
    var libraryKeys: Set<String> = []
    var searchBlobs: [String] = []                 // folded search text, parallel to `entries`

    static func norm(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }

    /// lowercase ASCII words separated by single spaces (for matching typed words against entries)
    static func fold(_ s: String) -> String {
        CiteKey.ascii(s).components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    func entry(forPath path: String) -> BibEntry? {
        if let e = byPath[BibIndex.norm(path)] { return e }
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return libraryByStem[stem]
    }

    init() {}
    init(entries: [BibEntry]) {
        self.entries = entries
        searchBlobs = entries.map { BibIndex.fold($0.searchText) }
        for e in entries {
            if let f = e.file {
                let k = BibIndex.norm(f)
                // library entries win over reference ones for the same PDF
                if byPath[k] == nil || e.inLibrary { byPath[k] = e }
            }
            if e.inLibrary {
                libraryKeys.insert(e.key)
                libraryByStem[e.key] = e
            }
        }
    }
}

enum BibParser {
    static func parse(_ text: String, inLibrary: Bool) -> [BibEntry] {
        let b = Array(text.utf8)
        let n = b.count
        var i = 0
        var out: [BibEntry] = []
        func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }
        func skipSpace() { while i < n && isSpace(b[i]) { i += 1 } }
        func str(_ from: Int, _ to: Int) -> String { String(decoding: b[from..<to], as: UTF8.self) }
        /// i points at an opening brace; returns the content and leaves i after the matching brace
        func braced() -> String {
            var depth = 0
            let start = i + 1
            while i < n {
                if b[i] == UInt8(ascii: "{") { depth += 1 }
                else if b[i] == UInt8(ascii: "}") { depth -= 1; if depth == 0 { i += 1; return str(start, i - 1) } }
                else if b[i] == UInt8(ascii: "\\") { i += 1 }
                i += 1
            }
            return str(start, n)
        }
        func quoted() -> String {
            let start = i + 1
            i += 1
            var depth = 0
            while i < n {
                let c = b[i]
                if c == UInt8(ascii: "{") { depth += 1 }
                else if c == UInt8(ascii: "}") { depth -= 1 }
                else if c == UInt8(ascii: "\\") { i += 1 }
                else if c == UInt8(ascii: "\"") && depth <= 0 { i += 1; return str(start, i - 1) }
                i += 1
            }
            return str(start, n)
        }

        while i < n {
            while i < n && b[i] != UInt8(ascii: "@") { i += 1 }
            guard i < n else { break }
            i += 1
            let ts = i
            while i < n && (isalpha(Int32(b[i])) != 0) { i += 1 }
            let type = str(ts, i).lowercased()
            skipSpace()
            guard i < n, b[i] == UInt8(ascii: "{") || b[i] == UInt8(ascii: "(") else { continue }
            if type == "comment" || type == "preamble" || type == "string" {
                if b[i] == UInt8(ascii: "{") { _ = braced() }
                continue
            }
            i += 1
            skipSpace()
            let ks = i
            while i < n && b[i] != UInt8(ascii: ",") && b[i] != UInt8(ascii: "}") && !isSpace(b[i]) { i += 1 }
            let key = str(ks, i)
            var raw: [String: String] = [:]
            // fields
            while i < n {
                while i < n && (isSpace(b[i]) || b[i] == UInt8(ascii: ",")) { i += 1 }
                guard i < n else { break }
                if b[i] == UInt8(ascii: "}") || b[i] == UInt8(ascii: ")") { i += 1; break }
                let ns = i
                while i < n && b[i] != UInt8(ascii: "=") && b[i] != UInt8(ascii: ",") && b[i] != UInt8(ascii: "}") && !isSpace(b[i]) { i += 1 }
                let name = str(ns, i).lowercased()
                skipSpace()
                guard i < n, b[i] == UInt8(ascii: "=") else { continue }
                i += 1
                var value = ""
                while true {
                    skipSpace()
                    guard i < n else { break }
                    if b[i] == UInt8(ascii: "{") { value += braced() }
                    else if b[i] == UInt8(ascii: "\"") { value += quoted() }
                    else {
                        let vs = i
                        while i < n && b[i] != UInt8(ascii: ",") && b[i] != UInt8(ascii: "}") && b[i] != UInt8(ascii: "#") && !isSpace(b[i]) { i += 1 }
                        value += str(vs, i)
                    }
                    skipSpace()
                    if i < n && b[i] == UInt8(ascii: "#") { i += 1; continue }
                    break
                }
                if !name.isEmpty { raw[name] = value }
            }
            guard !key.isEmpty else { continue }
            var fields: [String: String] = [:]
            for (k, v) in raw { fields[k] = (k == "url" || k == "doi" || k == "file") ? v.trimmingCharacters(in: .whitespacesAndNewlines) : decodeLaTeX(v) }
            out.append(BibEntry(type: type, key: key, fields: fields, raw: raw, inLibrary: inLibrary,
                                file: filePath(fields["file"])))
        }
        return out
    }

    /// Accepts "Library/x.pdf" (relative to the Papers folder), "/path/x.pdf", "~/x.pdf",
    /// or JabRef/Zotero style ":/path/x.pdf:PDF;…".
    static func filePath(_ value: String?) -> String? {
        guard let v = value, !v.isEmpty else { return nil }
        for part in v.components(separatedBy: ";") {
            var p = part.trimmingCharacters(in: .whitespaces)
            if let r = p.range(of: ".pdf", options: [.caseInsensitive, .backwards]) { p = String(p[..<r.upperBound]) }
            if p.hasPrefix(":") || p.contains(":/") || p.contains(":~") {   // "description:path:type"
                if let s = p.firstIndex(where: { $0 == "/" || $0 == "~" }) { p = String(p[s...]) }
            }
            guard p.lowercased().hasSuffix(".pdf") else { continue }
            return URL(fileURLWithPath: Paths.absolute(p)).standardizedFileURL.path
        }
        return nil
    }

    private static let accentMarks: [Character: String] = [
        "'": "\u{301}", "`": "\u{300}", "^": "\u{302}", "\"": "\u{308}", "~": "\u{303}", "=": "\u{304}",
        ".": "\u{307}", "u": "\u{306}", "v": "\u{30C}", "H": "\u{30B}", "c": "\u{327}", "k": "\u{328}", "r": "\u{30A}"]
    private static let specials: [String: String] = [
        "ss": "ß", "o": "ø", "O": "Ø", "aa": "å", "AA": "Å", "ae": "æ", "AE": "Æ", "oe": "œ", "OE": "Œ",
        "l": "ł", "L": "Ł", "i": "ı", "j": "ȷ"]

    /// Light LaTeX → text: accents, escaped symbols, dashes, braces.
    static func decodeLaTeX(_ s: String) -> String {
        guard s.contains("\\") || s.contains("{") || s.contains("--") || s.contains("~") else {
            return s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        let c = Array(s)
        var out = ""
        var i = 0
        /// the letter an accent applies to, starting at index j: "e", "{e}", " e", "{\\i}"; returns (letter, next index)
        func accentTarget(_ start: Int) -> (Character, Int)? {
            var j = start
            while j < c.count && c[j] == " " { j += 1 }
            guard j < c.count else { return nil }
            if c[j] == "{" {
                var k = j + 1
                if k < c.count && c[k] == "\\" { k += 1 }
                guard k < c.count, c[k].isLetter else { return nil }
                let letter = c[k]
                var e = k + 1
                while e < c.count && c[e] != "}" { e += 1 }
                return (letter, min(e + 1, c.count))
            }
            return c[j].isLetter ? (c[j], j + 1) : nil
        }
        while i < c.count {
            let ch = c[i]
            if ch == "\\" && i + 1 < c.count {
                let nx = c[i + 1]
                let symbolAccent = "'`^\"~=.".contains(nx)
                let letterAccent = "uvHckr".contains(nx) && i + 2 < c.count && (c[i + 2] == "{" || c[i + 2] == " ")
                if symbolAccent || letterAccent, let mark = accentMarks[nx], let target = accentTarget(i + 2) {
                    out += String(target.0) + mark
                    i = target.1
                    continue
                }
                var k = i + 1
                while k < c.count && c[k].isLetter { k += 1 }
                let word = String(c[(i + 1)..<k])
                if let sp = specials[word] {
                    out += sp
                    i = k
                    if i < c.count && c[i] == " " { i += 1 }   // "\\ss " eats one space
                    continue
                }
                if !word.isEmpty { i = k; continue }   // unknown command (\\textit…): drop it, keep the argument
                out.append(nx)                          // \\& \\% \\_ \\# \\$ \\{ \\}
                i += 2
                continue
            }
            if ch == "{" || ch == "}" { i += 1; continue }
            out.append(ch == "~" ? " " : ch)
            i += 1
        }
        out = out.replacingOccurrences(of: "---", with: "—").replacingOccurrences(of: "--", with: "–")
        return out.precomposedStringWithCanonicalMapping
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// Citation keys: last name + year + first meaningful title word, all lowercase ASCII.
/// e.g. Cascone (2000) "The Aesthetics of Failure" → cascone2000aesthetics.
/// The same rule is used by the one-time Zotero import script; keep them in sync.
enum CiteKey {
    static let stopwords: Set<String> = [
        "a", "an", "the", "on", "of", "in", "for", "and", "to", "toward", "towards", "with", "from", "at", "by",
        "into", "about", "via", "is", "are", "as", "what", "how", "why", "when", "do", "does", "can", "some",
        "its", "it", "this", "that", "these", "those", "or", "vs", "versus", "le", "la", "les", "el", "los",
        "las", "der", "die", "das", "den", "ein", "eine", "und", "von", "zu", "im", "di", "da", "de", "du", "des"]

    static func ascii(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "æ", with: "ae")
            .replacingOccurrences(of: "Æ", with: "ae").replacingOccurrences(of: "œ", with: "oe")
            .replacingOccurrences(of: "ø", with: "o").replacingOccurrences(of: "Ø", with: "o")
            .replacingOccurrences(of: "ł", with: "l").replacingOccurrences(of: "Ł", with: "l")
            .replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "þ", with: "th")
        t = t.applyingTransform(.stripDiacritics, reverse: false) ?? t
        return t.lowercased()
    }

    static func make(lastName: String, year: String, title: String, existing: Set<String>) -> String {
        let name = String(ascii(lastName).unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }.map { Character($0) })
        let y = year.range(of: "[0-9]{4}", options: .regularExpression).map { String(year[$0]) } ?? "nd"
        let words = ascii(title).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let word = words.first { !stopwords.contains($0) } ?? ""
        let base = (name.isEmpty ? "anon" : name) + y + word
        if !existing.contains(base) { return base }
        for suffix in "bcdefghijklmnopqrstuvwxyz" where !existing.contains(base + String(suffix)) {
            return base + String(suffix)
        }
        return base + String(Int.random(in: 100...999))
    }

    static func make(for e: BibEntry, existing: Set<String>) -> String {
        make(lastName: e.people.first.map(BibEntry.lastName) ?? "", year: e.year, title: e.title, existing: existing)
    }
}

enum BibWriter {
    static let order = ["author", "editor", "title", "booktitle", "journal", "journaltitle", "chapter", "edition",
                        "volume", "number", "series", "pages", "publisher", "school", "institution", "organization", "address",
                        "year", "month", "date", "doi", "isbn", "issn", "url", "urldate", "note"]

    /// Escape characters LaTeX would choke on (not for url/doi/file).
    static func escape(_ v: String) -> String {
        var s = ""
        var prev: Character = " "
        for ch in v {
            if "&%#_".contains(ch) && prev != "\\" { s.append("\\") }
            s.append(ch)
            prev = ch
        }
        return s.replacingOccurrences(of: "–", with: "--").replacingOccurrences(of: "—", with: "---")
    }

    static func format(type: String, key: String, fields: [String: String], file: String?) -> String {
        var lines: [String] = []
        let verbatim: Set<String> = ["url", "doi", "file"]
        var keys = order.filter { fields[$0] != nil }
        keys += fields.keys.filter { !order.contains($0) && $0 != "file" }.sorted()
        for k in keys {
            guard let v = fields[k], !v.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            lines.append("  \(k) = {\(verbatim.contains(k) ? v : escape(v))}")
        }
        if let f = file { lines.append("  file = {\(Paths.relative(f))}") }
        return "@\(type){\(key),\n" + lines.joined(separator: ",\n") + "\n}\n"
    }

    struct EditError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Where an entry (found by its key) is in a .bib file's text: from its @ to its closing brace.
    static func entryRange(key: String, in text: String) -> NSRange? {
        let ns = text as NSString
        guard let re = try? NSRegularExpression(pattern: "@[A-Za-z]+\\s*\\{\\s*" + NSRegularExpression.escapedPattern(for: key) + "\\s*,"),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var j = m.range.location
        while j < ns.length && ns.character(at: j) != 123 { j += 1 }    // the { after @type
        var depth = 0
        while j < ns.length {
            let c = ns.character(at: j)
            if c == 92 { j += 2; continue }                              // \{ and \} inside a value don't count
            if c == 123 { depth += 1 }
            if c == 125 { depth -= 1; if depth == 0 { return NSRange(location: m.range.location, length: j - m.range.location + 1) } }
            j += 1
        }
        return nil
    }

    /// Replaces one entry in a .bib file with new text; the rest of the file stays exactly as it was.
    static func replace(key: String, with entry: String, in url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let r = entryRange(key: key, in: text) else { throw EditError(message: "@\(key) wasn't found in \(url.lastPathComponent).") }
        let out = (text as NSString).replacingCharacters(in: r, with: entry.trimmingCharacters(in: .whitespacesAndNewlines))
        // check before writing: still the same number of entries, and this one reads back
        let before = BibParser.parse(text, inLibrary: true).count, after = BibParser.parse(out, inLibrary: true)
        guard after.count == before, after.contains(where: { $0.key == key }) else {
            throw EditError(message: "The new details for @\(key) didn't read back properly, so nothing was changed.")
        }
        try out.write(to: url, atomically: true, encoding: .utf8)
    }

    /// An entry's text with some fields changed: changed ones written as typed (escaped for LaTeX), the rest as they were.
    static func edited(_ e: BibEntry, type: String, changes: [String: String]) -> String {
        var values = e.raw
        for (k, v) in changes {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t != (e.fields[k] ?? "") else { continue }
            values[k] = t.isEmpty ? nil : ((k == "url" || k == "doi") ? t : escape(t))
        }
        var keys = order.filter { values[$0] != nil }
        keys += values.keys.filter { !order.contains($0) && $0 != "file" }.sorted()
        if values["file"] != nil { keys.append("file") }
        let lines = keys.compactMap { k in values[k].map { "  \(k) = {\($0)}" } }
        return "@\(type){\(e.key),\n" + lines.joined(separator: ",\n") + "\n}"
    }

    /// Appends an entry to the end of library.bib (creating it if needed).
    static func append(_ text: String, to url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try ("% library.bib: written by PDF Search. One entry per item; keys never change.\n\n" + text)
                .write(to: url, atomically: true, encoding: .utf8)
            return
        }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: ("\n" + text).data(using: .utf8)!)
    }
}

/// `PDFSearch --selftest` (run by build.sh): exercises the bibliography code and prints results to the build log.
enum SelfTest {
    static func run() {
        let sample = """
        @article{x, author = {M{\\"u}ller, J{\\'e}r{\\^o}me and O'Brien, Pat}, title = {The {Aesthetics} of Failure: Post-Digital Tendencies},
          journal = {Computer Music Journal}, year = 2000, pages = {12--18}}
        @comment{ignore me}
        @book{y, editor = "Collins, Nicolas", title = "Handmade Electronic Music \\& More", year = {2006},
          publisher = {Routledge}, file = {:/Users/x/Papers/Library/y.pdf:PDF}}
        @incollection{z, author = {Fasciani, Stefano and Goode, Jackson and Third, A.}, title = {20 {Years} of Interfaces}, booktitle = {Proc. ICMC}, year = {2021}}
        @misc{w, author = {\\v{S}iška, Martin and Ø{\\ss}e, K}, title = {On the {\\textit{Glitch}}}, date = {2019-04-01}}
        """
        let es = BibParser.parse(sample, inLibrary: true)
        print("SELFTEST parsed \(es.count) entries (expect 4)")
        var keys = Set<String>()
        for e in es {
            let k = CiteKey.make(for: e, existing: keys)
            keys.insert(k)
            print("SELFTEST \(e.type) \(e.key) | title=\(e.title) | people=\(e.people) | cite=\(e.shortCite) | newkey=\(k) | file=\(e.file ?? "-")")
        }
        print("SELFTEST clash: " + CiteKey.make(lastName: "Cascone", year: "2000", title: "The Aesthetics of Failure", existing: ["cascone2000aesthetics"]))
        print("SELFTEST fold: " + BibIndex.fold("Müller, Jérôme (2000) The Aesthetics"))
        print("SELFTEST write:\n" + BibWriter.format(type: "book", key: "k", fields: ["title": "A & B – C", "author": "Smith, J", "url": "http://x.org/a_b"], file: "/p/k.pdf"))
        let round = BibParser.parse(BibWriter.format(type: "book", key: "k", fields: ["title": "A & B – C"], file: "/p/k.pdf"), inLibrary: true)
        print("SELFTEST roundtrip: \(round.first?.title ?? "FAIL") file=\(round.first?.file ?? "-")")
        print("SELFTEST ids: doi=\(Lookup.doi(in: "https://doi.org/10.1162/014892600559489.") ?? "-") arxiv=\(Lookup.arxiv(in: "arXiv:2103.01234v2 [cs.SD]") ?? "-") isbn=\(Lookup.isbn(in: "ISBN 978-0-415-99873-4") ?? "-") isbnText=\(Lookup.isbnInText("Printed in UK. ISBN-13: 978-0-415-99873-4 (pbk)") ?? "-") notIsbn=\(Lookup.isbn(in: "The Aesthetics of Failure") ?? "-") name=\(Lookup.lastFirst("Kim Cascone")) kind=\(Lookup.kind("journal-article").rawValue)")
        let inPapers = Paths.papers + "/Library/smith2019glitch.pdf"
        print("SELFTEST relative: \(Paths.relative(inPapers)) | back: \(Paths.absolute(Paths.relative(inPapers)) == inPapers) | outside stays: \(Paths.relative("/tmp/x.pdf")) | bib field: \(BibParser.filePath("Library/smith2019glitch.pdf") == inPapers) | jabref: \(BibParser.filePath(":/Users/x/a b.pdf:PDF") ?? "-")")
        let md = "---\ncitekey: smith2019glitch\ntitle: \"A: \\\"B\\\"\"\npdf: \"Library/smith 2019.pdf\"\n---\n\n# A\n\nheader line\n\n"
            + Marginalia.startMarker + "\n## Marginalia\n\n> “quote” (p. 2)\n\n" + Marginalia.endMarker
            + "\n\n## Notes\n\nFirst thought about\nglitch.\n\n- a list\n- of two\n\n### Heading\n\n"
        let own = OwnNotes.parse(md, fileName: "@smith2019glitch.md")
        print("SELFTEST own notes: pdf=\(own.pdf) key=\(own.key) paragraphs=\(own.paragraphs) (expect 2)")
        let plain = OwnNotes.parse("# My own note\n\nOnly text.\n", fileName: "@jones2020x.md")
        print("SELFTEST own notes (no frontmatter): key=\(plain.key) paragraphs=\(plain.paragraphs)")
        let cols: [(String, NSColor)] = [("ours", HighlightLevel.interesting.nsColor), ("zotero", NSColor(srgbRed: 1, green: 0.831, blue: 0, alpha: 1)),
                                         ("essential", HighlightLevel.essential.nsColor), ("green", NSColor(srgbRed: 0.37, green: 0.7, blue: 0.21, alpha: 1)),
                                         ("orange", NSColor(srgbRed: 1, green: 0.55, blue: 0, alpha: 1)), ("grey", NSColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1))]
        print("SELFTEST yellow? " + cols.map { "\($0.0)=\(HighlightLevel.isYellow($0.1))" }.joined(separator: " ") + " (expect true true false false false false)")
        print("SELFTEST thumbnails: isbn=\(Thumbnails.isbn("978-0-262-01234-5; 0262012340") ?? "-") none=\(Thumbnails.isbn("n/a") ?? "-") hash=\(Thumbnails.hash("pdf|/x.pdf|1|2"))")
        // build.sh runs the self-test from the source folder, next to test-pdfs/
        let pdf = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("test-pdfs")
        if let first = (try? FileManager.default.contentsOfDirectory(atPath: pdf.path))?.first(where: { $0.hasSuffix(".pdf") }) {
            let d = Thumbnails.render(pdf.appendingPathComponent(first).path)
            print("SELFTEST thumbnail of \(first): \(d.map { "\($0.count) bytes, " + (NSImage(data: $0).map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "unreadable") } ?? "FAILED")")
        }
        let now = Date().timeIntervalSince1970
        print("SELFTEST recent labels: \(Library.when(now - 60)) | \(Library.when(now - 86_400)) | \(Library.when(now - 3 * 86_400)) | \(Library.when(now - 40 * 86_400)) | \(Library.when(now - 400 * 86_400))")
        print("SELFTEST tags: \(Marginalia.tags(in: "key idea #improvisation and #Ecology/sound, #improvisation again; not C# or page#3 or #1 or &#39;")) (expect [improvisation, Ecology/sound]) | has: \(Marginalia.hasTag("see #Ecology/sound here", "ecology")) \(Marginalia.hasTag("#improvisational", "improvisation")) (expect true false)")
        print("SELFTEST phrase search: \(Library.parse("Accessible instrument des").fts) | \(Library.parse("accessible, design").fts) | \(Library.parse("#improvisation listening body").fts) | terms \(Library.parse("accessible instrument design").terms)")
        let orgBib = "@misc{nsf2022advancing,\n  author = {{National Science Foundation}},\n  title = {AISL},\n  year = {2022}\n}\n@book{x,\n  author = {Ito, Mizuko and boyd, danah and {Make Noise}},\n  year = {2010}\n}\n"
        print("SELFTEST organisations: \(BibParser.parse(orgBib, inLibrary: true).map { $0.shortCite }) (expect [National Science Foundation (2022), Ito et al. (2010)])")
        let fts = Library.parse("glitch \"post digital\"").fts
        print("SELFTEST notes query: \(fts) | note file: \(Marginalia.noteFileName(key: "a/b:c"))")
        let link = Marginalia.link(path: "/Users/x/Papers/Proceedings 2021/smith & jones (draft) #2.pdf", page: 3)
        let back = URLComponents(string: link)?.queryItems?.first(where: { $0.name == "file" })?.value ?? "FAIL"
        print("SELFTEST link: \(link)\nSELFTEST link decodes to: \(back)")
        for p in [Paths.libraryBib] {
            guard let t = try? String(contentsOfFile: p, encoding: .utf8) else { print("SELFTEST (no file) \(p)"); continue }
            let fs = BibParser.parse(t, inLibrary: true)
            let withFile = fs.filter { $0.file != nil }
            let present = withFile.filter { FileManager.default.fileExists(atPath: $0.file!) }
            print("SELFTEST file \(p): \(fs.count) entries, \(withFile.count) with a PDF path, \(present.count) of those exist; first: \(fs.first.map { $0.shortCite + " " + $0.title } ?? "-")")
        }
        photoBook()
    }

    /// Book pages from photos, end to end, with made-up photos: reading, page numbers, the hidden markers, saving.
    static func photoBook() {
        let r = BookPages.self
        func line(_ t: String, _ y: CGFloat) -> OCRLine { OCRLine(text: t, box: CGRect(x: 0.1, y: y, width: 0.8, height: 0.02), words: []) }
        print("SELFTEST page numbers: \(r.printedNumber([line("143", 0.05)], cropped: true) ?? "-") \(r.printedNumber([line("42 THE BOOK TITLE", 0.95)], cropped: true) ?? "-") \(r.printedNumber([line("CONTRIBUTORS vii", 0.95)], cropped: true) ?? "-") \(r.printedNumber([line("12 Ibid., 46.", 0.05)], cropped: true) ?? "none") \(r.fillGaps(["142", nil, "144"]).map { $0 ?? "?" }) (expect 143 42 vii none [142, 143, 144])")
        // what Claude says a photo is, and where that puts it: a cover anywhere goes first, a back cover last
        let told = [ClaudeReading.parse(#"{"turn": 180, "kind": "cover", "page": "3", "terms": [], "passages": []}"#),
                    ClaudeReading.parse(#"Here: {"turn": -90, "kind": "Page", "page": 12}"#),
                    ClaudeReading.parse(#"{"turn": "270", "kind": "spine", "page": null}"#)]
        print("SELFTEST claude page: \(told.map { p in p.map { "\($0.turn) \($0.kind ?? "-") \($0.number ?? "-")" } ?? "nil" }) (expect [180 cover -, 270 page 12, 270 - -])")
        let kinded = r.labels(numbers: ["12", "13", nil, nil, "14"], isbnPage: [false, false, false, false, false], characters: [900, 900, 50, 80, 900],
                              hasCover: false, kinds: ["page", "page", "cover", "back", "page"])
        let plain = r.labels(numbers: [nil, "12", nil, "14"], isbnPage: [false, false, true, false], characters: [50, 900, 300, 900], hasCover: false)
        print("SELFTEST page kinds: \(kinded) \(plain) ranks=\(["cover", "back", "14"].map { r.rank($0) ?? -99 }) (expect [12, 13, cover, back, 14] [cover, 12, 13, 14] ranks=[-3.0, 1000000.0, 14.0])")
        print("SELFTEST photo isbn: \(r.isbns(in: "ISBN 978-0-415-99873-4 (pbk)")) bad=\(r.isbns(in: "ISBN 978-0-415-99873-5")) ten=\(r.isbn13("0-415-99873-5") ?? "-") (expect [9780415998734] [] 9780415998734)")
        print("SELFTEST search words: \(Library.parse("Peters Taylor").parts) | \(Library.parse("\"exact phrase\" other").parts) | \(Library.parse("one, two").parts) (expect each word apart, the quoted phrase whole)")
        print("SELFTEST key terms: \(BookMarks.tag(["a", "process", "of", "adoption)"])?.tag ?? "-") \(BookMarks.tag(["of", "the"])?.tag ?? "none") (expect process-of-adoption none)")
        print("SELFTEST title check: \(r.titleAppears("The Aesthetics of Failure", in: "Aesthetics of Failure, by Kim Cascone")) \(r.titleAppears("Protein Folding Models", in: "The aesthetics of failure")) (expect true false)")
        print("SELFTEST head match: \(r.headMatches("THE POETICS OF SPACE", title: "The Poetics of Space: A Study")) \(r.headMatches("Introduction", title: "The Poetics of Space")) (expect true false)")

        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pdfsearch-selftest-" + UUID().uuidString)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        // a white page, slightly turned, on a dark table
        func fakePhoto(_ name: String, head: String?, body: [String], number: String?, marks: Bool = false) -> URL? {
            let w = 1800, h = 2400
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            c.setFillColor(CGColor(red: 0.13, green: 0.12, blue: 0.11, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.translateBy(x: 900, y: 1200)
            c.rotate(by: 0.03)
            c.setFillColor(CGColor(red: 1, green: 1, blue: 0.98, alpha: 1))
            let page = CGRect(x: -650, y: -950, width: 1300, height: 1900)
            c.fill(page)
            let font = CTFontCreateWithName("Times New Roman" as CFString, 46, nil)
            func draw(_ s: String, _ x: CGFloat, _ y: CGFloat) {
                let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1)]
                c.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs) as CFAttributedString), c)
            }
            if let t = head { draw(t, -420, 860) }
            for (i, t) in body.enumerated() { draw(t, -540, 740 - CGFloat(i) * 72) }
            if let n = number { draw(n, -20, -880) }
            if marks {      // lines 3 to 5: a yellow streak in the margin, and a pen line under each
                c.setFillColor(CGColor(red: 0.97, green: 0.93, blue: 0.2, alpha: 1))
                c.fill(CGRect(x: -620, y: 740 - 4 * 72 - 10, width: 50, height: 3 * 72 + 30))
                c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
                for i in 2...4 { c.fill(CGRect(x: -540, y: 740 - CGFloat(i) * 72 - 14, width: 860, height: 4)) }
            }
            guard let image = c.makeImage() else { return nil }
            let url = dir.appendingPathComponent(name)
            guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(out, image, nil)
            return CGImageDestinationFinalize(out) ? url : nil
        }
        let words = ["the imaginary is what enables practices", "through making sense of them together", "people imagine their social existence",
                     "how things go on between them and others", "the expectations that are normally met", "and the deeper images underlying these"]
        func page(_ name: String, _ n: String) -> PagePhoto? {
            guard let u = fakePhoto(name, head: "MODERN SOCIAL IMAGINARIES", body: words + words + words, number: n) else { return nil }
            return BookPhotos.read(u, style: .mine).first
        }
        guard let p42 = page("a.jpg", "42"), let p41 = page("b.jpg", "41") else { print("SELFTEST photo book: FAILED to read a photo"); return }
        let found = BookPages.printedNumber(p42.lines, cropped: p42.cropped) ?? "-"
        print("SELFTEST photo read: \(p42.lines.count) lines, \(p42.text.count) characters, cropped=\(p42.cropped), number=\(found), heads=\(BookPages.runningHeads(p42.lines, cropped: p42.cropped)), \(p42.jpeg.count / 1024) KB (expect about 20 lines, cropped=true, number=42, head MODERN SOCIAL IMAGINARIES)")
        if let u = fakePhoto("isbn.jpg", head: nil, body: ["Copyright 2004 Duke University Press", "ISBN 978-0-415-99873-4 (pbk)"], number: nil) {
            print("SELFTEST photo ISBN read: \(BookPhotos.read(u, style: .mine).first?.isbns ?? []) (expect [9780415998734])")
        }
        let book = dir.appendingPathComponent("book.pdf")
        let a = BookPhotos.add([(photo: p42, label: "42")], to: book)
        let b = BookPhotos.add([(photo: p41, label: "41"), (photo: p42, label: "cover")], to: book)
        let c = BookPhotos.add([(photo: p42, label: "42")], to: book)      // a second photo of p. 42 replaces the first
        guard let doc = PDFDocument(url: book) else { print("SELFTEST photo book: FAILED to open the PDF (\(String(describing: a)) \(String(describing: b)) \(String(describing: c)))"); return }
        let labels = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.enumerated().map { PageLabels.label(of: $1, index: $0) }
        print("SELFTEST photo book labels: \(labels) (expect [cover, 41, 42])")
        print("SELFTEST photo book: \(doc.findString("imaginary", withOptions: .caseInsensitive).count) matches for a word in the picture, text=\((doc.page(at: 2)?.string ?? "").prefix(50).replacingOccurrences(of: "\n", with: " / "))…, \((try? fm.attributesOfItem(atPath: book.path))?[.size] as? Int ?? 0) bytes")
        print("SELFTEST photo thumbnail page: \(doc.page(at: 0).map { PageLabels.marked($0) ?? "-" } ?? "-"), photo book=\(BookPhotos.isPhotoBook(book)), cover=\(BookPhotos.hasCover(book)) (expect cover true true)")
        // a highlight on a photo page, through a save: the marker survives and the citation uses the printed number
        if let target = doc.page(at: 2), let sel = doc.findString("imaginary", withOptions: .caseInsensitive).first(where: { $0.pages.first === target }) {
            let box = sel.bounds(for: target)
            let h = PDFAnnotation(bounds: box, forType: .highlight, withProperties: nil)
            h.quadrilateralPoints = [NSPoint(x: 0, y: box.height), NSPoint(x: box.width, y: box.height), NSPoint(x: 0, y: 0), NSPoint(x: box.width, y: 0)].map { NSValue(point: $0) }
            h.contents = "a note"
            target.addAnnotation(h)
            let saved = dir.appendingPathComponent("saved.pdf")
            let ok = doc.write(to: saved)
            if let again = PDFDocument(url: saved) {
                let n = Marginalia.collect(again).first
                let marks = again.page(at: 2)?.annotations.filter(Marginalia.isMarkup).count ?? -1
                let hidden = again.page(at: 2)?.annotations.first(where: PageLabels.isMarker)?.shouldDisplay
                print("SELFTEST photo highlight: saved=\(ok) page=\(n?.pageLabel ?? "-") quote=\(n?.quote ?? "-") markup=\(marks) markerShown=\(hidden.map(String.init(describing:)) ?? "-") (expect true 42 imaginary 1 false)")
            }
        } else { print("SELFTEST photo highlight: FAILED, the word wasn't found on page 42") }
        // a yellow streak beside underlined lines becomes one Interesting highlight
        if let u = fakePhoto("marked.jpg", head: "MODERN SOCIAL IMAGINARIES", body: words + words + words, number: "43", marks: true),
           let marked = BookPhotos.read(u, style: .mine).first {
            let file = dir.appendingPathComponent("marked.pdf")
            _ = BookPhotos.add([(photo: marked, label: "43")], to: file)
            let n = PDFDocument(url: file).map(Marginalia.collect)?.first
            print("SELFTEST photo marks: \(marked.passages.count) passage, \(marked.passages.first?.boxes.count ?? 0) lines, level=\(n?.level?.name ?? "-"), page=\(n?.pageLabel ?? "-"), quote=\((n?.quote ?? "-").prefix(40))…, note=[\(n?.comment ?? "-")] (expect 1 passage, 3 lines, Interesting, 43, people imagine…, empty note)")
            if let doc3 = PDFDocument(url: file), let a = Marginalia.collect(doc3).first?.annotation {
                a.contents = BookMarks.joinContents(note: "my note", quote: "the corrected words")
                let saved = dir.appendingPathComponent("edited.pdf")
                _ = doc3.write(to: saved)
                let e = PDFDocument(url: saved).map(Marginalia.collect)?.first
                print("SELFTEST photo edited quote: quote=\(e?.quote ?? "-") note=\(e?.comment ?? "-") (expect the corrected words, my note)")
            }
        }
        // words narrower or wider than the font's own shape must still come back whole
        let squeezed = OCRLine(text: "pharmakon hypomnemata", box: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.03),
                               words: [OCRWord(text: "pharmakon", box: CGRect(x: 0.1, y: 0.5, width: 0.1, height: 0.03)),
                                       OCRWord(text: "hypomnemata", box: CGRect(x: 0.25, y: 0.5, width: 0.4, height: 0.03))])
        let tight = PagePhoto(source: dir, jpeg: p41.jpeg, original: p41.jpeg, lines: [squeezed], cropped: true, isbns: [])
        let tightText = BookPhotos.pageData(tight).flatMap { PDFDocument(data: $0)?.page(at: 0)?.string } ?? ""
        print("SELFTEST photo word spacing: \(tightText.trimmingCharacters(in: .whitespacesAndNewlines)) (expect pharmakon hypomnemata)")
        // the inbox: a photo moved to Done never replaces one already there
        let shot = dir.appendingPathComponent("IMG_1.jpg"), done = dir.appendingPathComponent("Done").path
        fm.createFile(atPath: shot.path, contents: Data("one".utf8))
        let m1 = BookPhotos.move(shot, into: done)
        fm.createFile(atPath: shot.path, contents: Data("two".utf8))
        let m2 = BookPhotos.move(shot, into: done)
        print("SELFTEST photo inbox: moved \(m1) \(m2), Done holds \(((try? fm.contentsOfDirectory(atPath: done)) ?? []).sorted()), left behind=\(fm.fileExists(atPath: shot.path)) (expect true true [IMG_1 2.jpg, IMG_1.jpg] false)")
        do {
            // two columns of ink with a speck in the gap, and a 1-pixel rule
            var dark = [Int](repeating: 0, count: 300)
            for x in 20..<130 { dark[x] = 40 }
            dark[140] = 1
            for x in 150..<280 { dark[x] = 40 }
            let cols = ColumnGuard.columns(dark: dark, rows: 200, minGap: 8, minWidth: 60)
            // a joined line: left column's words (running too wide, to 175), then the right column's, then the next left line
            let words: [(minX: CGFloat, maxX: CGFloat, y: CGFloat, h: CGFloat)] =
                [(20, 60, 500, 10), (66, 120, 500, 10), (126, 175, 500, 10),
                 (152, 170, 500, 10), (176, 230, 500, 10), (20, 70, 488, 10), (76, 110, 488, 10)]
            let col: (CGFloat) -> Int = { x in cols.lastIndex { CGFloat($0.lowerBound) <= x + 3 } ?? 0 }
            let k = ColumnGuard.keep(words, column: col, keepColumn: 0).map { $0 ? 1 : 0 }
            print("SELFTEST columns: \(cols) \(k) (expect [20...129, 150...279] [1, 1, 1, 0, 0, 1, 1])")
            // words read off a page: a drop cap T beside "hey", two lines; drag from "hey" to after "lesson."
            let found: [(text: String, box: CGRect)] = [
                ("T", CGRect(x: 69, y: 630, width: 14, height: 26)),
                ("hey", CGRect(x: 84, y: 640, width: 16, height: 9)), ("began", CGRect(x: 103, y: 640, width: 25, height: 9)),
                ("tests.", CGRect(x: 32, y: 628, width: 24, height: 9)), ("the", CGRect(x: 60, y: 628, width: 14, height: 9)),
                ("day's", CGRect(x: 32, y: 616, width: 22, height: 9)), ("lesson.", CGRect(x: 58, y: 616, width: 30, height: 9)),
                ("Why", CGRect(x: 32, y: 604, width: 18, height: 9))]
            print("SELFTEST columns passage: \(ColumnGuard.passage(found, from: NSPoint(x: 85, y: 644), to: NSPoint(x: 90, y: 620)) ?? "-") (expect They began tests. the day's lesson.)")
        }
        do {
            // an ordinary PDF (made here, with real text): its pages are never taken over
            let made = NSMutableData()
            var mb = CGRect(x: 0, y: 0, width: 300, height: 200)
            if let consumer = CGDataConsumer(data: made as CFMutableData), let c = CGContext(consumer: consumer, mediaBox: &mb, nil) {
                c.beginPDFPage(nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: "An ordinary line of text set in a real font, for checking.",
                                                                               attributes: [.font: NSFont.systemFont(ofSize: 9)]))
                c.textPosition = CGPoint(x: 20, y: 150)
                CTLineDraw(line, c)
                c.endPDFPage()
                c.closePDF()
            }
            let plainPage = PDFDocument(data: made as Data)?.page(at: 0)
            let maybe = plainPage.map { ScanText.mayBeScanned($0) } ?? true
            let readPlain = plainPage.flatMap { ScanText.read($0) } == nil ? "nil" : "something"
            print("SELFTEST scan ordinary page: maybeScanned=\(maybe) read=\(readPlain) (expect maybeScanned=false read=nil)")
        }
        do {
            let tv = NoteNSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
            tv.string = "see @ghaz"
            tv.setSelectedRange(NSRange(location: 9, length: 0))
            let word = tv.atWord.map { (tv.string as NSString).substring(with: $0) } ?? "-"
            tv.string = "mail a@b"
            tv.setSelectedRange(NSRange(location: 8, length: 0))
            let mail = tv.atWord == nil
            let blue = NoteTextView.blueRanges("x #tag and [[@smith2020a]] and #two [@lee2021c]").count
            print("SELFTEST note box: \(word) \(mail) \(blue) (expect @ghaz true 5)")
            print("SELFTEST links: \(Marginalia.linkKeys(in: "see [@e2022f, p. 3] and [[@a2020b]] and [[@c2021d]], again [@a2020b]")) (expect [e2022f, a2020b, c2021d])")
        }
        do {
            // quick save: marks go into a fresh copy of the file; links and the page count stay
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 300, height: 400)
            if let consumer = CGDataConsumer(data: data as CFMutableData), let c = CGContext(consumer: consumer, mediaBox: &box, nil) {
                for _ in 0..<2 { c.beginPDFPage(nil); c.endPDFPage() }
                c.closePDF()
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("pdfsearch-quicksave-\(UUID().uuidString).pdf")
            var report = "no PDF"
            if let made = PDFDocument(data: data as Data), let p0 = made.page(at: 0) {
                let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .link, withProperties: nil)
                link.url = URL(string: "https://example.org")
                p0.addAnnotation(link)
                _ = made.write(to: url)
            }
            if let doc = PDFDocument(url: url), let p0 = doc.page(at: 0), let p1 = doc.page(at: 1) {
                func highlight(_ y: CGFloat, _ text: String) -> PDFAnnotation {
                    let a = PDFAnnotation(bounds: CGRect(x: 20, y: y, width: 200, height: 12), forType: .highlight, withProperties: nil)
                    a.color = HighlightLevel.essential.nsColor
                    a.contents = text
                    a.quadrilateralPoints = [NSPoint(x: 0, y: 12), NSPoint(x: 200, y: 12), NSPoint(x: 0, y: 0), NSPoint(x: 200, y: 0)].map { NSValue(point: $0) }
                    return a
                }
                p0.addAnnotation(highlight(300, "first"))
                p1.addAnnotation(highlight(200, BookMarks.joinContents(note: "my note", quote: "the words")))
                PageLabels.set("12", on: p1, photo: false)
                let ok = SavedMarks.write(SavedMarks.snapshot(doc), onto: url)
                if let back = PDFDocument(url: url), let b0 = back.page(at: 0), let b1 = back.page(at: 1) {
                    let k0 = b0.annotations.map(SavedMarks.kind).sorted(), k1 = b1.annotations.map(SavedMarks.kind).sorted()
                    let level = b1.annotations.first { SavedMarks.kind($0) == "Highlight" }.flatMap { HighlightLevel.of($0) }?.rawValue ?? "-"
                    let note = b1.annotations.first { SavedMarks.kind($0) == "Highlight" }.map { BookMarks.splitContents($0.contents ?? "").note } ?? "-"
                    report = "\(ok) \(back.pageCount) \(k0) \(k1) \(level) \(note) \(PageLabels.label(of: b1, index: 1))"
                }
            }
            try? FileManager.default.removeItem(at: url)
            print("SELFTEST quick save: \(report) (expect true 2 [Highlight, Link] [Highlight, Square] essential my note 12)")
        }
        do {
            let text = "## Method\nAs [see @smith2020a, p. 97; @jones2019b] said, [[Agential Cut]] and [[@lee2021c]]."
            let m = WritingMarkup.markup(text)
            let links = m.links.map { l -> String in
                switch l.target { case .paper(let k, let p): return p.isEmpty ? k : "\(k) p\(p)" }
            }
            let tv = WritingTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
            tv.citeMode = true
            tv.string = "see [@smi"
            tv.setSelectedRange(NSRange(location: 9, length: 0))
            let cite = tv.atWord.map { (tv.string as NSString).substring(with: $0) } ?? "-"
            let note = NoteNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40)).citeMode ? "[@k]" : "[[@k]]"
            let em = WritingMarkup.emphasis("a *b c* and **d** e_f_g _h_").map { "\($0.marker)" }.joined()
            let on = WritingMarkup.toggle("say word now", selection: NSRange(location: 4, length: 5), marker: "*")
            let off = WritingMarkup.toggle("say *word* now", selection: NSRange(location: 5, length: 4), marker: "*")
            let refText = "[@b2020x] and [see @a2019y, p. 2; @b2020x] then @b2020x and [[@c2021z]], [@a2019y]"
            var refCounts: [String: Int] = [:]
            for l in WritingMarkup.markup(refText).links { if case .paper(let k, _) = l.target { refCounts[k, default: 0] += 1 } }
            print("SELFTEST writing references: \(refCounts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { "\($0.key) \($0.value)" }) (expect [b2020x 3, a2019y 2, c2021z 1])")
            print("SELFTEST writing format: \(em) \(on.with) \(off.range.location),\(off.range.length) \(off.with) (expect 121 *word* 4,6 word)")
            let marker = WritingMarkup.parkingMarker
            let both = "Intro text [@a2020].\n\n\n" + marker + "\n\n- idea [@b2021] and [@a2020]\n"
            let halves = WritingMarkup.split(both)
            let rejoined = WritingMarkup.join(paper: halves.paper, lot: halves.lot) == "Intro text [@a2020].\n\n" + marker + "\n\n- idea [@b2021] and [@a2020]\n"
            let back = WritingMarkup.split(WritingMarkup.join(paper: "P1\n\nP2", lot: "n1\n\nn2"))
            let plain = WritingMarkup.split("no marker\n").paper == "no marker\n" && WritingMarkup.split("x\n<!--PARKING LOT-->\ny").lot == "y"
            let paperKeys = Writing.citations(halves.paper).counts
            let toUse = Writing.citations(halves.lot).order.filter { paperKeys[$0] == nil }
            let qs = WritingMarkup.quotes("a\n> quoted line\n>x\n   > y\nno > here").map { "\($0.marker)" }.joined(separator: ",")
            let q1 = WritingMarkup.toggleQuote("one\ntwo", selection: NSRange(location: 1, length: 0))
            let q2 = WritingMarkup.toggleQuote("> one\ntwo", selection: NSRange(location: 3, length: 0))
            let q3 = WritingMarkup.toggleQuote("\tPara text", selection: NSRange(location: 5, length: 0))
            let conts = ["- item", "3. x", "> quoted", "- ", "plain"].map { l -> String in
                switch WritingMarkup.continuation(l) {
                case .none: return "none"
                case .carryOn(let m): return m
                case .end(let n): return "end\(n)"
                }
            }
            let curl = WritingMarkup.curly("He said \"it's 'fine'\" (\"ok\")")
            print("SELFTEST markdown: \(qs) \(q1.with)|\(q1.select.location) \(q2.with)|\(q2.select.location) \(q3.with)|\(q3.select.location) \(conts) \(curl) (expect 2,1,5 > one|3 one|1 > Para text|6 [\"- \", \"4. \", \"> \", \"end2\", \"none\"] He said “it’s ‘fine’” (“ok”))")
            let refusal = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
            let tall = NSImage(size: NSSize(width: 20, height: 40))
            tall.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 20, height: 40).fill(); tall.unlockFocus()
            let side = BookPhotos.turned(tall, by: 90)
            print("SELFTEST photo fixes: \(ClaudeReader.explain(401, refusal).contains("didn't accept the API key (401: “invalid x-api-key”)")) \(Int(side.size.width))x\(Int(side.size.height)) \(BookPhotos.littlePrint) (expect true 40x20 300)")
            print("SELFTEST writing font: \(WritingStyle.fontChoice) → \(WritingStyle.font(size: 15).familyName ?? "-"), heading \(WritingStyle.headingFont(1).fontName) (expect serif → a New York family, not the system font, unless another font was chosen)")
            print("SELFTEST parking lot: \(WritingMarkup.wordCount(halves.paper)) \(WritingMarkup.wordCount(halves.lot)) \(rejoined) \(back.paper == "P1\n\nP2" && back.lot == "n1\n\nn2") \(plain) \(WritingMarkup.join(paper: "x", lot: "  \n")) \(toUse) (expect 3 4 true true true x [\"b2021\"])")
            print("SELFTEST writing: \(m.headings.count) \(links) \(WritingMarkup.wordCount(text)) \(cite) \(note) \(WritingMarkup.citation("k", in: "a @sm", at: 2)) \(WritingMarkup.fileName("On: Barad/Cut")) (expect 1 [smith2020a p97, jones2019b, lee2021c] 12 @smi [@k] [@k] On- Barad-Cut)")
        }
        do {
            let paper = "# A Title & More\n\n# Abstract\nShort *abstract*.\n\n# Keywords\nglitch, CMOS, \n\n# Introduction\n\tFirst 50% [@smith2020a, p. 97].\n- one\n## Detail\nText @lee2021c.\n"
            let parts = PaperTeX.parts(paper)
            print("SELFTEST preview tex: \(parts.title) | \(parts.abstract) | \(parts.keywords) | \(parts.cites) | \(parts.body.replacingOccurrences(of: "\n", with: " / ")) (expect A Title \\& More | Short \\emph{abstract}. | glitch, CMOS | true | \\section{Introduction} / First 50\\% \\citep[p.~97]{smith2020a}. /  / \\begin{itemize} / \\item{} one / \\end{itemize} / \\subsection{Detail} / Text \\citet{lee2021c}.)")
            let pre = PaperTeX.preamble("%\\documentclass[sigconf,anonymous,review]{nimeart}\n\\documentclass[sigconf]{nimeart}\n\\begin{document}\n\\bibliographystyle{ACM-Reference-Format}")
            print("SELFTEST preview template: \(pre.preamble.split(separator: "\n").last ?? "") \(pre.bibStyle) (expect \\documentclass[sigconf,anonymous]{nimeart} ACM-Reference-Format)")
            // a picture's settings: {.wide .bottom width=70%}, read, written back, and as LaTeX
            let lay = PaperTeX.pictures(in: "![C](Figures/a.png){.wide .bottom width=70% oops}")[0]
            let rel = PaperTeX.relayout(lay) { $0.wide = false; $0.place = .here }
            let cleared = PaperTeX.relayout(lay) { $0 = PaperTeX.Layout() }
            let layTex = PaperTeX.document(paper: "# T\n\n![Wide](Figures/a.png){.wide .bottom}\n![Here](Figures/b.png){.here width=50%}\n", template: "\\documentclass{article}\n\\begin{document}\n")
            print("SELFTEST figure layout: \(lay.layout.wide) \(lay.layout.place.rawValue) \(lay.layout.width ?? 0) \(lay.layout.unknown) \(lay.layout.placement) | \(rel.with) | \(cleared.with.isEmpty) \(cleared.range.length) | \(layTex.contains("\\begin{figure*}[!b]")) \(layTex.contains("\\usepackage{stfloats}")) \(layTex.contains("\\begin{figure}[H]")) \(layTex.contains("width=0.50\\columnwidth")) (expect true bottom 70 [\"oops\"] !b | {.here width=70% oops} | true 30 | true true true true)")
            // {.banner}: the template's teaser figure, before \maketitle; numbered first
            let ban = PaperTeX.pictures(in: "![B](Figures/a.png){.banner width=80%}")[0]
            let banTex = PaperTeX.document(paper: "# T\n\n# Intro\nText.\n![One](Figures/b.png)\n![Top](Figures/a.png){.banner}\n", template: "\\documentclass{article}\n\\begin{document}\n")
            let banAt = banTex.range(of: "\\begin{teaserfigure}\n\\centering"), titleAt = banTex.range(of: "\\maketitle")
            let banOne = PaperTeX.relayout(ban, FigureMenu.oneColumn).with
            let banNums = FigureShelf.numbers(in: "![x](Figures/b.png)\n![y](Figures/a.png){.banner}").sorted { $0.value < $1.value }.map { "\($0.key) \($0.value)" }
            print("SELFTEST banner: \(ban.layout.place.rawValue) \(ban.layout.wide) \(ban.layout.settings) \(PaperTeX.pictures(in: "![x](a.png){.teaser}")[0].layout.place.rawValue) \(banOne) | \(banAt != nil && titleAt != nil && banAt!.lowerBound < titleAt!.lowerBound) \(banTex.contains("\\@ifundefined{teaserfigure}")) \(banTex.components(separatedBy: "\\begin{figure}[tbp]").count - 1) | \(banNums) (expect banner true {.banner width=80%} banner {width=80%} | true true 1 | [\"a.png 1\", \"b.png 2\"])")
            // 2.28: Cite This Page, and what it looks like once it's in the parking lot
            let pc = WritingMarkup.pageCitation(key: "blasser2015stores", label: "66")
            let pcLinks = WritingMarkup.markup("A thought " + pc).links.map { l -> String in if case .paper(let k, let pg) = l.target { return k + " " + pg }; return "" }
            print("SELFTEST cite this page: \(pc) \(WritingMarkup.pageCitation(key: "w", label: "")) \(WritingMarkup.pageCitation(key: "p", label: "?")) \(pcLinks) (expect [@blasser2015stores, p. 66] [@w] [@p] [\"blasser2015stores 66\"])")
            // the README's example paper, as Open This Example as a Paper writes it
            let guide = PaperTeX.parts(WritingMarkup.split(WritingGuide.text).paper)
            let guideTex = PaperTeX.document(paper: WritingMarkup.split(WritingGuide.text).paper, template: "\\documentclass{article}\n\\begin{document}\n")
            print("SELFTEST writing guide: \(guide.title) | \(guide.keywords) | \(guide.figures) \(guideTex.contains("\\begin{figure*}[!t]")) \(guide.body.contains("\\footnote{")) \(guide.body.contains("check the parts")) (expect Clicks from a Shift Register | CMOS, rhythm, youth programs | 2 true true false)")
            // 2.29: pictures dropped into the paper: copied into Figures under a clean name (a number if taken);
            // one already in Figures isn't copied again; then placed as figure lines
            do {
                let fm = FileManager.default
                let d = NSTemporaryDirectory() + "pdfsearch-drop-selftest-" + UUID().uuidString
                try? fm.createDirectory(atPath: d + "/Figures", withIntermediateDirectories: true)
                try? Data([137, 80, 78, 71]).write(to: URL(fileURLWithPath: d + "/My Picture!.png"))
                try? Data([137, 80, 78, 71]).write(to: URL(fileURLWithPath: d + "/Figures/old.jpg"))
                let src = URL(fileURLWithPath: d + "/My Picture!.png")
                let first = FigureShelf.shared.add([src], into: d + "/Figures")
                let again = FigureShelf.shared.add([src, URL(fileURLWithPath: d + "/Figures/old.jpg")], into: d + "/Figures")
                let lines = (first + again).map(Writing.figureMarkdown).joined(separator: " ")
                print("SELFTEST figure drop: \(first) \(again) \(lines) (expect [\"My-Picture-.png\"] [\"My-Picture--2.png\", \"old.jpg\"] ![Caption](Figures/My-Picture-.png) ![Caption](Figures/My-Picture--2.png) ![Caption](Figures/old.jpg))")
                try? fm.removeItem(atPath: d)
            }
            // 2.32: figure references: names from labels or file names (a name used twice gets -2), numbered banners first;
            // @fig: and [@fig:a; @fig:b] in the text as \ref, \label after each caption; @fig: isn't a citation
            do {
                let refPaper = "# T\n\n![Banner.](Figures/top.jpg){.banner}\n\nSee @fig:chips and [@fig:top; @fig:mine], not @fig:nope.\n\n![Chips.](Figures/Chips.png)\n\n![Mine.](<Figures/My Pic!.png>){#fig:mine .wide}\n\n![Again.](Figures/chips.jpg)\n\n<!-- ![Gone.](Figures/gone.png) -->\n"
                let list = PaperTeX.figureList(refPaper).map { "\($0.name) \($0.number)" }
                let rp = PaperTeX.parts(refPaper)
                let sentence = rp.body.contains("See Figure~\\ref{fig:chips} and Figures~\\ref{fig:top} and~\\ref{fig:mine}, not Figure~\\ref{fig:nope}.")
                let labels = rp.body.contains("\\caption{Chips.}\\label{fig:chips}") && rp.body.contains("\\label{fig:chips-2}") && rp.banners.first?.contains("\\label{fig:top}") == true
                let refs = WritingMarkup.markup("A @fig:chips, [@smith2020a] @Fig:X.").figureRefs.map { $0.name }
                print("SELFTEST figure refs: \(list) | \(sentence) \(labels) \(PaperTeX.cleanFigureName("My Pic!")) | \(refs) \(Writing.citations("A @fig:chips and @smith2020a.").order) (expect [\"top 1\", \"chips 2\", \"mine 3\", \"chips-2 4\"] | true true my-pic | [\"chips\", \"x\"] [\"smith2020a\"])")
            }
            // 2.33: {.previous} {.next}: the settings; marked paragraphs and where shifted figures are written; paper.aux read;
            // 2.35: the page each is pinned to (a page before or after), and in the second typesetting they're pinned, numbers kept
            do {
                let lay = PaperTeX.Layout(settings: "{.wide .previous}"), lay2 = PaperTeX.Layout(settings: "{width=50% .next}")
                let mp = "# T\n\nOne.\n\n![A.](Figures/a.png){.next}\n\nTwo.\n\nThree.\n\n![B.](Figures/b.png){.wide .previous}\n\nFour.\n\n![C.](Figures/c.png){.previous}\n"
                let pp = PaperTeX.parts(mp, marks: PaperTeX.Marks())
                let shifts = pp.shifted.map { "\($0.name) \($0.shift) \($0.wide) \($0.spot)" }
                let aux = "\\relax\n\\pdfsearchblock{0}{1}\n\\pdfsearchblock{1}{1}\n\\pdfsearchblock{2}{2}\n\\pdfsearchblock{3}{3}\n\\newlabel{fig:a}{{1}{1}{A.}{figure.caption.1}{}}\n\\newlabel{fig:b}{{2}{4}{B.}{figure.caption.2}{}}\n\\newlabel{fig:c}{{3}{1}{C.}{figure.caption.3}{}}\n"
                let rep = PaperTeX.pageReport(aux: aux)
                let plan = PaperTeX.moves(pp.shifted, report: rep)
                let pp2 = PaperTeX.parts(mp, marks: PaperTeX.Marks(pins: plan.moves))
                let placed = pp2.pinned.count == 2 && pp2.pinned[0].contains("\\begin{pdfsearchpinned}{2}{t}{left}{a}")
                    && pp2.pinned[1].contains("\\begin{pdfsearchpinned}{3}{t}{wide}{b}") && !pp2.body.contains("Figures/a.png")
                    && pp2.body.components(separatedBy: "\\begin{figure}").count - 1 == 1
                print("SELFTEST figure pages: \(lay.shift) \(lay.settings) \(lay2.settings) | \(pp.paragraphs) \(shifts) | \(rep.paragraphs.count) \(rep.figures["b"].map { "\($0.number) \($0.page)" } ?? "-") | \(plan.moves.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }) \(plan.notes) | \(placed) \(pp2.pinned.joined().contains("\\setcounter{figure}{1}\\caption{B.}")) (expect -1 {.wide .previous} {.next width=50%} | 4 [\"a 1 false 1\", \"b -1 true 3\", \"c -1 false 4\"] | 4 2 4 | [\"a 2\", \"b 3\"] [\"Figure 3 is already on page 1\"] | true true)")
            }
            // 2.35: {page=N}: the settings; pinned figures right after \maketitle, held by the preamble's LaTeX, numbers as
            // written; notes for one not on its page, and one pinned past the end
            do {
                let pl = PaperTeX.Layout(settings: "{page=4 .bottom .right width=50%}"), bad = PaperTeX.Layout(settings: "{page=0 .wide page=x}")
                let pinPaper = "# T\n\nOne.\n\n![A.](Figures/a.png)\n\nTwo.\n\n![B.](Figures/b.png){.wide page=3}\n\n![C.](Figures/c.png){page=2 .right .bottom}\n"
                let doc = PaperTeX.document(paper: pinPaper, template: "\\documentclass{article}\n\\begin{document}\n")
                let pp = PaperTeX.parts(pinPaper)
                let title = doc.range(of: "\\maketitle"), pinAt = doc.range(of: "\\begin{pdfsearchpinned}{3}{t}{wide}{b}"), one = doc.range(of: "One.")
                let order = title != nil && pinAt != nil && one != nil && title!.lowerBound < pinAt!.lowerBound && pinAt!.lowerBound < one!.lowerBound
                    && doc.contains("\\begin{pdfsearchpinned}{2}{b}{right}{c}")
                let rep = PaperTeX.pageReport(aux: "\\newlabel{fig:b}{{2}{3}{B.}{x}{}}\n\\newlabel{fig:c}{{3}{4}{C.}{x}{}}\n")
                let notes = PaperTeX.pinNotes(pp.pins, report: rep, pages: 5)
                let far = PaperTeX.pinNotes([PaperTeX.Pin(name: "c", number: 3, page: 9, wide: false, asked: true)], report: rep, pages: 5)
                print("SELFTEST figure pins: \(pl.page ?? 0) \(pl.right) \(pl.place.rawValue) \(pl.settings) \(bad.unknown) | \(pp.pins.map { "\($0.name) \($0.page) \($0.number ?? 0)" }) \(order) \(doc.contains("\\AddToHook{shipout/after}")) \(doc.contains("\\setcounter{figure}{0}\\caption{A.}")) | \(notes.joined(separator: " / ")) | \(far.joined(separator: " / ")) (expect 4 true bottom {.bottom page=4 .right width=50%} [\"page=0\", \"page=x\"] | [\"b 3 2\", \"c 2 3\"] true true true | Figure 3 is pinned to page 2 but is on page 4: there wasn't room for it there | Figure 3 is pinned to page 9, but the paper has 5 pages: it's at the end, on page 4)")
            }
            // 2.35.1: figures numbered in the order they print: wide at the top, left column, right column, wide at the bottom,
            // page by page; banners first; the editor's list takes those numbers only when they cover all its figures
            do {
                let aux = "\\pdfsearchmid{20000000}{26000000}\n\\pdfsearchfig{a}{c}{5}{5000000}{40000000}\n\\pdfsearchfig{b}{c}{5}{30000000}{45000000}\n\\pdfsearchfig{c}{w}{5}{5000000}{48000000}\n\\pdfsearchfig{d}{w}{5}{5000000}{9000000}\n\\pdfsearchfig{e}{c}{4}{30000000}{10000000}\n\\pdfsearchfig{f}{c}{5}{5000000}{20000000}\n"
                let order = PaperTeX.printNumbers(PaperTeX.pageReport(aux: aux), banners: 1).sorted { $0.value < $1.value }.map { "\($0.key)\($0.value)" }
                let paper = "# T\n\n![Top.](Figures/top.png){.banner}\n\nOne.\n\n![A.](Figures/a.png)\n\n![B.](Figures/b.png)\n"
                let used = PaperTeX.figureList(paper, printed: ["top": 1, "a": 3, "b": 2]).map { "\($0.name)\($0.number)" }
                let stale = PaperTeX.figureList(paper, printed: ["top": 1, "a": 3]).map { "\($0.name)\($0.number)" }
                let tex = PaperTeX.parts(paper, marks: PaperTeX.Marks(numbers: ["a": 3, "b": 2])).body
                let flat = PaperTeX.printNumbers(PaperTeX.pageReport(aux: "\\pdfsearchfig{x}{c}{3}{0}{0}\n\\pdfsearchfig{y}{c}{2}{0}{0}\n\\pdfsearchfig{z}{c}{3}{0}{0}\n\\newlabel{fig:x}{{2}{3}{X.}{a}{}}\n\\newlabel{fig:y}{{3}{2}{Y.}{a}{}}\n\\newlabel{fig:z}{{1}{3}{Z.}{a}{}}\n"), banners: 0).sorted { $0.value < $1.value }.map { "\($0.key)\($0.value)" }
                print("SELFTEST figure order: \(order) \(flat) | \(used) \(stale) | \(tex.contains("\\pdfsearchwhere{a}{c}")) \(tex.contains("\\setcounter{figure}{2}\\caption{A.}")) (expect [\"e2\", \"c3\", \"a4\", \"f5\", \"b6\", \"d7\"] [\"y1\", \"z2\", \"x3\"] | [\"top1\", \"b2\", \"a3\"] [\"top1\", \"a2\", \"b3\"] | true true)")
            }
            // 2.31: Duplicate Paper: a paper in its own folder is copied with its folder, its file renamed; the original stays;
            // a name that's taken copies nothing; a loose note is copied beside itself
            do {
                let fm = FileManager.default
                let d = NSTemporaryDirectory() + "pdfsearch-duplicate-selftest-" + UUID().uuidString
                try? fm.createDirectory(atPath: d + "/My Paper/Figures", withIntermediateDirectories: true)
                let body = "# A Title\n\nText.\n"
                try? body.write(toFile: d + "/My Paper/My Paper.md", atomically: true, encoding: .utf8)
                try? Data([137, 80, 78, 71]).write(to: URL(fileURLWithPath: d + "/My Paper/Figures/a.png"))
                try? "loose".write(toFile: d + "/Loose.md", atomically: true, encoding: .utf8)
                var dup = "", same = false, fig = false, noOld = false, taken = false, loose = ""
                if let c = try? PaperCopy.copy(d + "/My Paper/My Paper.md", as: "My Paper (long)", inFolder: true) {
                    dup = (c as NSString).deletingPathExtension.replacingOccurrences(of: d + "/", with: "")
                    same = (try? String(contentsOfFile: c, encoding: .utf8)) == body
                    fig = fm.fileExists(atPath: d + "/My Paper (long)/Figures/a.png")
                    noOld = !fm.fileExists(atPath: d + "/My Paper (long)/My Paper.md")
                }
                let kept = (try? String(contentsOfFile: d + "/My Paper/My Paper.md", encoding: .utf8)) == body
                    && fm.fileExists(atPath: d + "/My Paper/Figures/a.png")
                do { _ = try PaperCopy.copy(d + "/My Paper/My Paper.md", as: "My Paper (long)", inFolder: true) } catch is PaperCopy.Taken { taken = true } catch {}
                if let c = try? PaperCopy.copy(d + "/Loose.md", as: "Loose 2", inFolder: false) { loose = (c as NSString).lastPathComponent }
                var day = DateComponents()
                day.year = 2026; day.month = 12; day.day = 17; day.hour = 12
                let when = Calendar(identifier: .gregorian).date(from: day) ?? Date()
                print("SELFTEST duplicate: \(dup) \(same) \(fig) \(noOld) \(kept) | taken=\(taken) | \(loose) | \(PaperCopy.suggestedName("My Paper", on: when)) (expect My Paper (long)/My Paper (long) true true true true | taken=true | Loose 2.md | My Paper (17 Dec 2026))")
                try? fm.removeItem(atPath: d)
            }
            // the real route: the template in Writing/Templates, typeset with the Mac's typesetter (Tectonic fetches its files the first time)
            let tpls = PaperPreview.findTemplates()
            if let t = tpls.first {
                let started = Date()
                // a paper folder with a picture in Figures, placed as a figure
                let dir = NSTemporaryDirectory() + "pdfsearch-preview-selftest-paper"
                try? FileManager.default.createDirectory(atPath: dir + "/Figures", withIntermediateDirectories: true)
                if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4,
                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir + "/Figures/test picture.png"))
                }
                let withFigure = paper + "![A test *figure*](<Figures/test picture.png>)\n![Across both columns](<Figures/test picture.png>){.wide .bottom}\n"
                let r = PaperPreview.typeset(paper: withFigure, template: t, paperDir: dir, in: NSTemporaryDirectory() + "pdfsearch-preview-selftest")
                let tex = (try? String(contentsOfFile: NSTemporaryDirectory() + "pdfsearch-preview-selftest/paper.tex", encoding: .utf8)) ?? ""
                print("SELFTEST figures: \(tex.contains("\\includegraphics[width=\\columnwidth,height=0.4\\textheight,keepaspectratio]{pictures/Figures-test-picture.png}")) \(tex.contains("\\caption{A test \\emph{figure}}")) \(FigureShelf.numbers(in: "a\n![x](Figures/b.png) ![y](Figures/a.png)\n![](Figures/b.png)")) \(Writing.figureMarkdown("my pic.png")) (expect true true [\"b.png\": 1, \"a.png\": 2] in any order, ![Caption](<Figures/my pic.png>))")
                // 2.33: {.next} for real: the figure lands a page later than without it
                let fill = (1...16).map { "Paragraph \($0). " + String(repeating: "Words that fill the page so that the paper runs to several pages. ", count: 10) }
                func moving(_ setting: String) -> String {
                    "# Moving\n\n" + fill[0...1].joined(separator: "\n\n") + "\n\n![Moves on](<Figures/test picture.png>)" + setting + "\n\n" + fill[2...].joined(separator: "\n\n") + "\n"
                }
                let pw = NSTemporaryDirectory() + "pdfsearch-preview-selftest-pages"
                func landed() -> Int {
                    PaperTeX.pageReport(aux: (try? String(contentsOfFile: pw + "/paper.aux", encoding: .utf8)) ?? "").figures["test-picture"]?.page ?? 0
                }
                let still = PaperPreview.typeset(paper: moving(""), template: t, paperDir: dir, in: pw)
                let was = landed()
                let later = PaperPreview.typeset(paper: moving("{.next}"), template: t, paperDir: dir, in: pw)
                let now = landed()
                print("SELFTEST preview pages: \(was) -> \(now) note=\(later.note ?? "none") problems=\(still.problem ?? "none") \(later.problem ?? "none") (expect N -> N+1 note=none problems=none none)")
                // 2.35: {page=2} for real: written at the very end, printed on page 2
                let pinnedLate = "# Pinned\n\n" + fill.joined(separator: "\n\n") + "\n\n![Pinned](<Figures/test picture.png>){page=2}\n"
                let pinR = PaperPreview.typeset(paper: pinnedLate, template: t, paperDir: dir, in: pw)
                print("SELFTEST preview pins: \(landed()) note=\(pinR.note ?? "none") problem=\(pinR.problem ?? "none") (expect 2 note=none problem=none)")
                let pages = r.pdf.flatMap { PDFDocument(data: $0) }?.pageCount ?? 0
                print("SELFTEST preview typeset: engine=\(PaperPreview.Engine.find()?.name ?? "none") templates=\(tpls.map { $0.name }) pages=\(pages) seconds=\(Int(Date().timeIntervalSince(started))) problem=\(r.problem ?? "none") (expect tectonic or latexmk, [NIME], 1 or 2 pages, problem=none)")
            } else {
                print("SELFTEST preview typeset: no template in \(PaperPreview.folder) (expect [NIME])")
            }
        }
        do {
            let p = Library.parse("stores at the mall")
            let widened = Library.widen(parts: Library.parse("Blaser").parts, terms: ["Blaser"], vocab: ["blasser": 1, "blaser": 1, "music": 200])
            print("SELFTEST search little words: \(p.terms) | near: \(widened.parts) \(Library.nearMisses("music", in: ["musik": 1, "music": 200])) (expect [stores, mall] | (\"Blaser\"* OR \"blasser\"*) [])")
            let bibText = "@book{a, title = {A}, year = {2000}}\n\n@phdthesis{blasser2015stores,\n  author = {Blaser, Peter},\n  title = {Stores at the Mall \\{x\\}},\n  year = {2015}\n}\n\n@misc{c, title = {C}}\n"
            let e = BibParser.parse(bibText, inLibrary: true)[1]
            let newText = BibWriter.edited(e, type: "mastersthesis", changes: ["author": "Blasser, Peter", "title": e.fields["title"] ?? ""])
            let r = BibWriter.entryRange(key: "blasser2015stores", in: bibText)
            let out = r.map { (bibText as NSString).replacingCharacters(in: $0, with: newText) } ?? "-"
            let back = BibParser.parse(out, inLibrary: true)
            let second = back.count > 1 ? "\(back[1].type) \(back[1].fields["author"] ?? "-")" : "-"
            print("SELFTEST edit details: \(back.count) \(back.map { $0.key }) \(second) (expect 3 [a, blasser2015stores, c] mastersthesis Blasser, Peter)")
        }
        do {
            // 2.25: Back / Forward, and the Recently Viewed table, on a scratch index
            var h = ViewHistory()
            func at(_ p: String, _ n: Int) -> ViewHistory.Place { ViewHistory.Place(path: p, page: n) }
            h.opened(leaving: at("A", 3))                 // read A to p. 3, opened B
            h.opened(leaving: nil)                        // passed through C without reading it
            h.opened(leaving: at("D", 7))                 // read D to p. 7, opened E
            let b1 = h.goBack(from: at("E", 2))           // → D p. 7
            let b2 = h.goBack(from: at("D", 8))           // → A p. 3
            let f1 = h.goForward(from: at("A", 4))        // → D p. 8
            let fwdBefore = h.canGoForward(from: "D")
            h.opened(leaving: at("D", 9))                 // opening another paper clears Forward
            func str(_ p: ViewHistory.Place?) -> String { p.map { $0.path + String($0.page) } ?? "-" }
            let line1 = [str(b1), str(b2), str(f1), String(fwdBefore), String(h.canGoForward(from: "F")), "\(h.back.map { str($0) })"].joined(separator: " ")
            let file = NSTemporaryDirectory() + "pdfsearch-selftest-viewed.sqlite"
            for x in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file + x) }
            let d = DB(path: file)
            _ = d.setup()
            d.store(path: "/x/one.pdf", mtime: 0, size: 1, pages: ["one"])
            d.store(path: "/x/two.pdf", mtime: 0, size: 1, pages: ["two"])
            d.store(path: "/x/three.pdf", mtime: 0, size: 1, pages: ["three"])
            d.markViewed("/x/one.pdf", at: 100, page: 1)
            d.markViewed("/x/two.pdf", at: 200, page: 2)
            d.markViewed("/x/one.pdf", at: 300, page: 1)   // opened again: first in the list
            d.viewedPage("/x/one.pdf", page: 12)          // left it on p. 12
            let rows = d.viewedFiles().map { "\(($0.path as NSString).lastPathComponent) \($0.page)" }
            print("SELFTEST viewed: \(line1) | \(rows) (expect D7 A3 D8 true false [\"A4\", \"D9\"] | [\"one.pdf 12\", \"two.pdf 2\"])")
        }
        // the marker on an ordinary PDF (how page numbers get fixed on existing papers)
        if let doc2 = PDFDocument(data: BookPhotos.pageData(p41) ?? Data()), let only = doc2.page(at: 0) {
            PageLabels.set("177", on: only, photo: false)
            PageLabels.set("178", on: only, photo: false)
            let file = dir.appendingPathComponent("plain.pdf")
            _ = doc2.write(to: file)
            let back = PDFDocument(url: file)?.page(at: 0)
            print("SELFTEST page marker: \(back.map { PageLabels.label(of: $0, index: 0) } ?? "-"), markers=\(back?.annotations.filter(PageLabels.isMarker).count ?? -1) (expect 178, 1)")
        }
        webPage()
        printedPages()
    }

    /// 2.26: printed page numbers for ordinary PDFs. Reading a page's number, planning the numbers for a whole PDF
    /// (front matter, a misread footnote number, plates between two runs, a contents page's numbers), then a real
    /// PDF made here: title and contents pages unnumbered, then printed 1–6 at the foot, with a highlight on p. 3.
    static func printedPages() {
        let f = [BookPages.folio(top: ["Informatics 2018 , 5 , 8 2 of 26", "Abstract: A set"], bottom: []),
                 BookPages.folio(top: ["458 Dylan van der Schyff", "is life?"], bottom: []),
                 BookPages.folio(top: [], bottom: ["12 Ibid., 46.", "the end of a sentence"]),
                 BookPages.folio(top: [], bottom: ["66", "gesture mappers linking"]),
                 BookPages.folio(top: ["CHAPTER ONE 23"], bottom: []),
                 BookPages.folio(top: ["Page 7"], bottom: [])].map { $0 ?? "-" }
        print("SELFTEST printed folio: \(f.joined(separator: " ")) (expect 2 458 - 66 23 7)")
        var b: [String?] = [nil, nil, "191"] + (1...12).map { String($0) }
        b[9] = "16"
        let plans = [b, ["1", "2", "3", "4", nil, nil, "5", "6", "7"],
                     [nil, nil, "248", "249", "250", "251", "252", nil, "x", "xi", "xii", nil, "2", "3", "4", "5", "6", "7", "8", "9"],
                     [nil, "3", nil, "17", nil, nil, nil, nil]].map { PrintedPages.plan($0)?.map { $0.isEmpty ? "_" : $0 }.joined(separator: ",") ?? "none" }
        print("SELFTEST printed plan: \(plans.joined(separator: " | ")) (expect _,_,_,1,2,3,4,5,6,7,8,9,10,11,12 | 1,2,3,4,?,?,5,6,7 | ii,iii,iv,v,vi,vii,viii,ix,x,xi,xii,1,2,3,4,5,6,7,8,9 | none)")

        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pdfsearch-printed-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("thesis.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { print("SELFTEST printed pdf: couldn't make a PDF"); return }
        let font = NSFont(name: "Times-Roman", size: 12) ?? NSFont.systemFont(ofSize: 12)
        func draw(_ s: String, _ x: CGFloat, _ y: CGFloat) {
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font]) as CFAttributedString), ctx)
        }
        for i in 0..<8 {
            ctx.beginPDFPage(nil)
            let body = i == 0 ? "Stores at the Mall, a thesis" : i == 1 ? "Table of Contents" : "Chapter text on this page, with words enough to read."
            for k in 0..<5 { draw(body, 72, 560 - CGFloat(k) * 18) }
            if i >= 2 { draw(String(i - 1), 300, 40) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        if let doc = PDFDocument(url: url), let p = doc.page(at: 4) {
            let h = PDFAnnotation(bounds: CGRect(x: 72, y: 550, width: 200, height: 14), forType: .highlight, withProperties: nil)
            h.contents = "kept"
            p.addAnnotation(h)
            _ = doc.write(to: url)
        }
        let backup = dir.appendingPathComponent("backup")
        let first = PrintedPages.fix(url, backup: backup)
        let back = PDFDocument(url: url)
        let labels = back.map { d in (0..<d.pageCount).map { i in d.page(at: i).map { PageLabels.label(of: $0, index: i) } ?? "-" } } ?? []
        let kept = back?.page(at: 4)?.annotations.filter { $0.contents == "kept" }.count ?? 0
        let notes = back.map { Marginalia.collect($0).map { $0.pageLabel } } ?? []
        let again = PrintedPages.fix(url, backup: backup)
        let saved = FileManager.default.fileExists(atPath: backup.appendingPathComponent("Elsewhere" + url.path).path)
        print("SELFTEST printed pdf: \(first) \(labels.map { $0.isEmpty ? "_" : $0 }.joined(separator: ",")) kept=\(kept) notes=\(notes) again=\(again) backup=\(saved) (expect set(pdfPage: 3, label: \"1\") _,_,1,2,3,4,5,6 kept=1 notes=[\"3\"] again=skipped backup=true)")
    }

    private static var webLine: String?

    /// Saves a made-up article the way Add Web Page… does (no internet needed), and checks the PDF.
    static func webPage() {
        print("SELFTEST web address: \(WebPage.webURL("https://example.org/a b") == nil) \(WebPage.webURL("www.example.org/x")?.absoluteString ?? "-") \(WebPage.shouldCapture("https://doi.org/10.1162/0148926", webCard: true)) \(WebPage.shouldCapture("https://example.org/doi/10.1177/03063127", webCard: true)) \(WebPage.shouldCapture("https://example.org/doi/10.1177/03063127", webCard: false)) (expect true https://www.example.org/x false true false)")
        _ = NSApplication.shared
        let paras = (1...40).map { "<p>Paragraph \($0): the glitch is a wonderful interruption that shifts an object away from its ordinary form and discourse, towards the ruins of destroyed meaning.</p>" }.joined()
        let html = """
        <html><head><title>Noise and Failure | Test Site</title>
        <meta name="citation_author" content="Cascone, Kim"><meta name="citation_publication_date" content="2000/12/01">
        <meta property="og:site_name" content="Test Site"></head>
        <body><nav><a href="/">Home</a> <a href="/menu">Menu item</a></nav>
        <article><h1>Noise and Failure</h1>\(paras)</article><footer>Cookie settings</footer></body></html>
        """
        // a watchdog, so a stuck page can't stop the build
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
            if SelfTest.webLine == nil { print("SELFTEST web page: timed out"); exit(0) }
        }
        let url = URL(string: "https://example.org/articles/noise?utm_source=x#top")!
        Task { @MainActor in
            do {
                let c = try await WebCapture.capture(url, html: html) { _ in }
                let doc = PDFDocument(url: c.pdf)
                let text = (0..<(doc?.pageCount ?? 0)).compactMap { doc?.page(at: $0)?.string }.joined(separator: " ")
                // what a save in the viewer does: the mark must survive it
                let again = c.pdf.deletingLastPathComponent().appendingPathComponent("again-" + c.pdf.lastPathComponent)
                _ = doc?.write(to: again)
                let back = PDFDocument(url: again)
                let label = back?.page(at: 0).map { PageLabels.label(of: $0, index: 0) } ?? "-"
                SelfTest.webLine = "pages=\(c.pages) paged=\(c.paged) title=\(c.details.title) authors=\(c.details.authors) year=\(c.details.year) site=\(c.details.site) url=\(c.details.url) article=\(text.contains("Paragraph 40")) menu=\(text.contains("Menu item")) marked=\(WebCapture.isCapture(back)) label=[\(label)] (expect 2 or more pages, paged=true, Noise and Failure, [\"Cascone, Kim\"], 2000, Test Site, https://example.org/articles/noise, true false true [])"
                try? FileManager.default.removeItem(at: c.pdf)
                try? FileManager.default.removeItem(at: again)
            } catch {
                SelfTest.webLine = "FAILED: \(error.localizedDescription)"
            }
        }
        let end = Date().addingTimeInterval(110)
        while SelfTest.webLine == nil && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
        print("SELFTEST web page: \(SelfTest.webLine ?? "timed out")")
    }
}

// MARK: - Marginalia: highlights + notes in the PDF

struct MarginNote: Identifiable {
    let annotation: PDFAnnotation
    let pageIndex: Int
    let pageLabel: String       // the printed page number when the PDF has one
    let quote: String
    let comment: String
    let color: NSColor
    /// Essential / Interesting for highlights; nil for sticky notes
    var level: HighlightLevel? { HighlightLevel.of(annotation) }
    var id: ObjectIdentifier { ObjectIdentifier(annotation) }
}

enum Marginalia {
    static let markupTypes: Set<String> = ["Highlight", "Underline", "StrikeOut", "Squiggly", "Text", "FreeText"]
    static func isMarkup(_ a: PDFAnnotation) -> Bool {
        markupTypes.contains((a.type ?? "").replacingOccurrences(of: "/", with: ""))
    }
    /// folder for paper notes (no longer written, 2.17)
    static var folder: String { Paths.notesFolder }
    static let summaryHeading = "Summary"
    static func isSummary(_ a: PDFAnnotation) -> Bool {
        let t = (a.type ?? "").replacingOccurrences(of: "/", with: "")
        let c = a.contents ?? ""
        return t == "Text" && (c == summaryHeading || c.hasPrefix(summaryHeading + "\n") || c.hasPrefix(summaryHeading + "\r"))
    }
    static func summaryAnnotation(_ doc: PDFDocument) -> PDFAnnotation? {
        doc.page(at: 0)?.annotations.first(where: isSummary)
    }
    /// the "About this paper" text (without its "Summary" first line)
    static func summary(_ doc: PDFDocument) -> String {
        guard let c = summaryAnnotation(doc)?.contents else { return "" }
        return String(c.dropFirst(summaryHeading.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static let tagPattern = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}_&/#])#([\\p{L}_][\\p{L}\\p{N}_\\-/]*)")

    /// #tags in a note, in order, without repeats (Obsidian's rules: starts with a letter; letters, digits, _ - /)
    static func tags(in text: String) -> [String] {
        let ns = text as NSString
        var seen = Set<String>()
        var out: [String] = []
        for m in tagPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var t = ns.substring(with: m.range(at: 1))
            while t.hasSuffix("/") || t.hasSuffix("-") { t.removeLast() }
            if !t.isEmpty, seen.insert(t.lowercased()).inserted { out.append(t) }
        }
        return out
    }

    /// the papers cited in a note ([@key], @key, or the old [[@key]]), in order, without repeats
    static func linkKeys(in text: String) -> [String] {
        var seen = Set<String>()
        return WritingMarkup.markup(text).links.compactMap { l -> String? in
            if case .paper(let k, _) = l.target, seen.insert(k).inserted { return k }
            return nil
        }
    }

    /// where the #tags are in a text (shown in blue in the note boxes)
    static func tagRanges(in text: String) -> [NSRange] {
        tagPattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map { $0.range }
    }

    /// does this text carry #tag (or a nested #tag/sub)?
    static func hasTag(_ text: String, _ tag: String) -> Bool {
        let esc = NSRegularExpression.escapedPattern(for: tag)
        guard let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_&/#])#" + esc + "(?![\\p{L}\\p{N}_\\-])",
                                                options: [.caseInsensitive]) else { return false }
        return re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    static let startMarker = "<!-- marginalia:start -->"
    static let endMarker = "<!-- marginalia:end -->"

    /// All highlights and notes in a PDF, in reading order.
    static func collect(_ doc: PDFDocument) -> [MarginNote] {
        var out: [MarginNote] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let label = PageLabels.label(of: page, index: i)
            let anns = page.annotations.filter { isMarkup($0) && !isSummary($0) }.sorted { a, b in
                if abs(a.bounds.maxY - b.bounds.maxY) > 3 { return a.bounds.maxY > b.bounds.maxY }
                return a.bounds.minX < b.bounds.minX
            }
            for a in anns {
                out.append(MarginNote(annotation: a, pageIndex: i, pageLabel: label, quote: quote(a, page),
                                      comment: BookMarks.splitContents(a.contents ?? "").note.trimmingCharacters(in: .whitespacesAndNewlines),
                                      color: a.color))
            }
        }
        return out
    }

    /// The text under a highlight, line by line.
    /// A highlight's line boxes in page coordinates.
    static func lineRects(_ a: PDFAnnotation) -> [CGRect] {
        guard let q = a.quadrilateralPoints, q.count >= 4 else { return [a.bounds] }
        var out: [CGRect] = []
        for k in stride(from: 0, to: q.count - 3, by: 4) {
            let pts = q[k..<(k + 4)].map { $0.pointValue }
            let xs = pts.map { $0.x }, ys = pts.map { $0.y }
            if let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() {
                out.append(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            }
        }
        // PDFKit keeps these relative to the annotation; some files use page coordinates
        let shifted = out.map { $0.offsetBy(dx: a.bounds.minX, dy: a.bounds.minY) }
        return shifted.allSatisfy { a.bounds.insetBy(dx: -2, dy: -2).contains($0) } ? shifted : out
    }

    static func quote(_ a: PDFAnnotation, _ page: PDFPage) -> String {
        if let edited = BookMarks.splitContents(a.contents ?? "").quote { return edited }
        let t = (a.type ?? "").replacingOccurrences(of: "/", with: "")
        if t == "Text" || t == "FreeText" { return "" }
        var rects: [CGRect] = []
        if let q = a.quadrilateralPoints, q.count >= 4 {
            for k in stride(from: 0, to: q.count - 3, by: 4) {
                let pts = q[k..<(k + 4)].map { $0.pointValue }
                let xs = pts.map { $0.x }, ys = pts.map { $0.y }
                if let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() {
                    rects.append(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
                }
            }
        }
        func text(_ rs: [CGRect]) -> String {
            rs.compactMap { r in page.selection(for: r.insetBy(dx: 0, dy: r.height * 0.25))?.string }.joined(separator: " ")
        }
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var s = ""
        if !rects.isEmpty {
            s = text(rects.map { $0.offsetBy(dx: a.bounds.minX, dy: a.bounds.minY) })   // PDFKit: relative to the annotation
            if blank(s) { s = text(rects) }                                               // some files: page coordinates
        }
        if blank(s) { s = page.selection(for: a.bounds)?.string ?? "" }
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // re-join words hyphenated across lines ("compo- sition")
        if let re = try? NSRegularExpression(pattern: "([a-z])- ([a-z])") {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1$2")
        }
        return s
    }

    /// pdfsearch://open?file=…&page=… (opens PDF Search at that page)
    static func link(path: String, page: Int) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        let rel = Paths.relative(path)
        let f = rel.addingPercentEncoding(withAllowedCharacters: allowed) ?? rel
        return "pdfsearch://open?file=\(f)&page=\(page)"
    }

    static func yaml(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func header(pdfPath: String, entry: BibEntry?, key: String) -> String {
        let stem = ((pdfPath as NSString).lastPathComponent as NSString).deletingPathExtension
        var h = "---\n"
        if let e = entry {
            h += "citekey: \(e.key)\n"
            h += "title: \(yaml(e.title))\n"
            if !e.people.isEmpty { h += "authors: \(yaml(e.people.joined(separator: "; ")))\n" }
            if !e.year.isEmpty { h += "year: \(e.year)\n" }
        }
        h += "pdf: \(yaml(Paths.relative(pdfPath)))\n---\n\n"
        let title = (entry?.title).flatMap { $0.isEmpty ? nil : $0 } ?? stem
        h += "# \(title)\n\n"
        var bits: [String] = []
        if let e = entry { bits.append(e.shortCite); bits.append("`[@\(e.key)]`") }
        bits.append("[Open in PDF Search](\(link(path: pdfPath, page: 1)))")
        if let e = entry, e.type == "online", let u = e.fields["url"], !u.isEmpty {
            bits.append(u.contains(where: { $0 == "(" || $0 == ")" || $0 == " " }) ? "[Original page](<\(u)>)" : "[Original page](\(u))")
        }
        return h + bits.joined(separator: " · ") + "\n\n"
    }

    static func block(pdfPath: String, entry: BibEntry?, notes: [MarginNote], summary: String) -> String {
        var b = startMarker + "\n"
        b += "*This section is updated automatically from the PDF (its summary and highlights). Write them in PDF Search; write your own notes below this section — they're never touched.*\n\n"
        if !summary.isEmpty { b += "## Summary\n\n" + summary + "\n\n" }
        func entryText(_ n: MarginNote) -> String {
            // a saved web page has no page numbers: its link just opens the passage, and the citation has no page
            let pageLink = "[\(n.pageLabel.isEmpty ? "open" : "p. " + n.pageLabel)](\(link(path: pdfPath, page: n.pageIndex + 1)))"
            let cite = entry.map { n.pageLabel.isEmpty ? " [@\($0.key)]" : " [@\($0.key), p. \(n.pageLabel)]" } ?? ""
            var t = n.quote.isEmpty ? "**\(pageLink)**\(cite)\n\n" : "> “\(n.quote)” (\(pageLink))\(cite)\n\n"
            if !n.comment.isEmpty { t += n.comment + "\n\n" }
            return t
        }
        // Essential passages first, then everything else, each in page order
        let essential = notes.filter { $0.level == .essential }
        let rest = notes.filter { $0.level != .essential }
        if !essential.isEmpty {
            b += "## Essential\n\n"
            for n in essential { b += entryText(n) }
        }
        if !rest.isEmpty || notes.isEmpty {
            b += essential.isEmpty ? "## Marginalia\n\n" : "## Interesting\n\n"
            if notes.isEmpty { b += "*(no highlights yet)*\n\n" }
            for n in rest { b += entryText(n) }
        }
        return b + endMarker
    }

    /// "@key.md"
    static func noteFileName(key: String) -> String {
        "@" + key.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".md"
    }

    /// <notes folder>/@key.md for a PDF (named after the PDF when it has no citation details)
    static func notePath(pdfPath: String, entry: BibEntry?) -> String {
        let stem = ((pdfPath as NSString).lastPathComponent as NSString).deletingPathExtension
        return folder + "/" + noteFileName(key: entry?.key ?? stem)
    }

    /// Open a Markdown file in the default app for it.
    static func openNote(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Create or update <notes folder>/@key.md. Only the marginalia block is rewritten.
    static func mirror(pdfPath: String, entry: BibEntry?, notes: [MarginNote], summary: String, create: Bool = false) {
        let stem = ((pdfPath as NSString).lastPathComponent as NSString).deletingPathExtension
        let key = entry?.key ?? stem
        let name = noteFileName(key: key)
        let fm = FileManager.default
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
        let exists = fm.fileExists(atPath: url.path)
        guard Paths.writeNotes, exists || create || !notes.isEmpty || !summary.isEmpty else { return }
        do {
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let newBlock = block(pdfPath: pdfPath, entry: entry, notes: notes, summary: summary)
            var text = exists ? ((try? String(contentsOf: url, encoding: .utf8)) ?? "") : ""
            if text.isEmpty {
                text = header(pdfPath: pdfPath, entry: entry, key: key) + newBlock + "\n\n## Notes\n\n"
            } else if let s = text.range(of: startMarker),
                      let e = text.range(of: endMarker, range: s.upperBound..<text.endIndex) {
                text.replaceSubrange(s.lowerBound..<e.upperBound, with: newBlock)
            } else {
                text += "\n\n" + newBlock + "\n"
            }
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Library.shared.showFlash("Couldn't write the paper note: \(error.localizedDescription)")
        }
    }
}

/// The notes column beside the PDF: every highlight with its note, in page order.
/// 2.28: the parking lot of the paper open in Writing, under the PDF in Reading (⌘4), with a bar above it that you
/// drag to share the height between them: notes for your paper while you read, beside your highlights.
/// The same text as the parking lot under the paper in Writing. Cite This Page (⌥⌘C, or the button on the bar)
/// puts [@key, p. N] for the page on screen at its cursor.
struct ReadingParkingLot: View {
    @ObservedObject var viewer: Viewer
    @ObservedObject private var w = Writing.shared
    @ObservedObject private var lib = Library.shared

    var body: some View {
        Group {
            if let p = w.current {
                WritingEditor(path: p, pane: .lot, compact: true)
                    .overlay {
                        if w.lotEmpty {
                            Text(verbatim: "The parking lot of “\(w.currentTitle ?? "")”: notes for your paper while you read. Press ⌥⌘C to cite the page you’re on.")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.tertiary)
                                .padding(20)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                Text("Open a paper in Writing (⌘2): its parking lot shows here, for notes while you read.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .onAppear {
            lib.readingLotShown = true
            w.lastPane = .lot
            focus()
        }
        .onDisappear { lib.readingLotShown = false }
        .onChange(of: lib.focusLotRequest) { _ in focus() }
    }

    /// The cursor into the parking lot (where it was), once it's on screen.
    private func focus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard let tv = Writing.shared.lotEditor, let win = tv.window else { return }
            win.makeFirstResponder(tv)
            tv.scrollRangeToVisible(tv.selectedRange())
        }
    }
}

/// The bar between the PDF and the parking lot in Reading: the paper's name, Cite This Page, and a handle you drag.
struct ReadingLotBar: View {
    @ObservedObject var viewer: Viewer
    @Binding var split: Double
    let room: Double
    @ObservedObject private var w = Writing.shared
    @ObservedObject private var lib = Library.shared
    @State private var dragFrom: Double?
    @State private var hovering = false
    static let height: CGFloat = 26

    var body: some View {
        HStack(spacing: 6) {
            Text("Parking Lot").fontWeight(.semibold)
            if let t = w.currentTitle { Text(verbatim: "· " + t).lineLimit(1).truncationMode(.middle) }
            Spacer()
            Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 36, height: 4)
            Spacer()
            Button(viewer.pageLabel.isEmpty ? "Cite This Paper" : "Cite p. \(viewer.pageLabel)") { lib.citeThisPage() }
                .buttonStyle(.link)
                .disabled(viewer.path == nil || w.current == nil)
                .help("Put [@key, p. \(viewer.pageLabel.isEmpty ? "N" : viewer.pageLabel)] for the page you're reading into the parking lot, at the cursor (⌥⌘C)")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: ReadingLotBar.height)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside != hovering else { return }
            hovering = inside
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let from = dragFrom ?? split
                    if dragFrom == nil { dragFrom = from }
                    split = max(0.1, min(0.9, from + Double(v.translation.height) / room))
                }
                .onEnded { _ in dragFrom = nil }
        )
        .help("The PDF above, the parking lot of the paper you're writing below. Drag to move the divider; ⌘4 hides it.")
    }
}

struct MarginColumn: View {
    @ObservedObject var viewer: Viewer
    /// the Links panel instead of the notes
    @State private var showLinks = false
    var body: some View {
        VStack(spacing: 0) {
            // header: title, and the switch between notes and links
            HStack(spacing: 6) {
                Text(showLinks ? "Links" : "Highlights & Notes").font(.headline)
                Spacer()
                Picker("", selection: $showLinks) {
                    Text("Notes").tag(false)
                    Text("Links").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Notes: your highlights and notes. Links: papers your notes link to with @, and notes elsewhere that link here.")
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 4)

            if showLinks {
                Divider()
                LinksPanel(viewer: viewer)
            } else {

            // legend: the two kinds of highlight
            HStack(spacing: 14) {
                ForEach([HighlightLevel.essential, .interesting]) { level in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(nsColor: level.nsColor.withAlphaComponent(0.9)))
                            .frame(width: 14, height: 10)
                        Text(level.name).font(.caption.weight(.medium))
                    }
                    .help(level == .essential ? "Essential: the few passages that matter most. Tick Essential on a card."
                                              : "Interesting: worth remembering. Every new highlight starts here.")
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // the one action, shown whenever text is selected
            if viewer.hasSelection {
                Button { viewer.highlightAndComment() } label: {
                    HStack {
                        Image(systemName: "highlighter")
                        Text("Highlight selected text")
                        Spacer()
                        Text("H").font(.callout.monospaced().weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.25)))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            Divider()
            SummaryBox(viewer: viewer)
                .id(viewer.docGen)
                .padding(10)
            Divider()

            if viewer.notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No highlights yet").font(.callout.weight(.medium))
                    Text("Select a passage in the PDF, then press H.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(viewer.notes) { n in
                                NoteCard(note: n, viewer: viewer).id(n.id)
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: viewer.focusNoteID) { id in
                        if let id = id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                    }
                    .onChange(of: viewer.spotlightNoteID) { id in
                        if let id = id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                    }
                    .onAppear {
                        if let id = viewer.spotlightNoteID {
                            DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Label("Select text, then press H to highlight it", systemImage: "highlighter")
                Label("Tick Essential for the passages that matter most", systemImage: "checkmark.square")
                Label("Type #tags in a note; click one to see them all", systemImage: "number")
                Label("Type @ and a name in a note to link another paper", systemImage: "link")
                Label("Type a note under a highlight. It saves itself", systemImage: "square.and.pencil")
                Label("Click a card to see its passage in the PDF", systemImage: "arrow.turn.down.right")
                Label("Trash button removes a highlight and its note", systemImage: "trash")
                Label("“About this paper” is for notes on the whole paper", systemImage: "doc.text")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // a new highlight's note to type in: back to the notes
        .onChange(of: viewer.focusNoteID) { id in if id != nil { showLinks = false } }
    }
}

/// Links between papers, made by typing @ in a note: the papers this paper's notes link to, and the notes in other
/// papers that link to this one. Click one to open that paper (at the note, for links in).
struct LinksPanel: View {
    @ObservedObject var viewer: Viewer
    @State private var incoming: [NoteRow] = []
    @State private var loading = false

    struct Out: Identifiable {
        let id: String           // key + the note's position
        let key: String
        let note: MarginNote?    // nil: the link is in "About this paper"
        let text: String
    }

    private var thisKey: String? { viewer.path.flatMap { Library.shared.bib.entry(forPath: $0)?.key } }

    /// papers cited ([@key]) in this paper's notes (read from the PDF as it is now)
    private var outgoing: [Out] {
        var out: [Out] = []
        for (k, key) in Marginalia.linkKeys(in: viewer.summary).enumerated() {
            out.append(Out(id: "s\(k)-\(key)", key: key, note: nil, text: viewer.summary))
        }
        for (i, n) in viewer.notes.enumerated() {
            let text = BookMarks.splitContents(n.annotation.contents ?? "").note
            for key in Marginalia.linkKeys(in: text) { out.append(Out(id: "\(i)-\(key)", key: key, note: n, text: text)) }
        }
        return out
    }

    private func entry(_ key: String) -> BibEntry? {
        Library.shared.bib.entries.first { $0.inLibrary && $0.key == key } ?? Library.shared.bib.entries.first { $0.key == key }
    }

    private func short(_ text: String) -> String {
        let one = text.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        return one.count > 140 ? String(one.prefix(137)) + "…" : one
    }

    private func load() {
        guard let key = thisKey else { incoming = []; return }
        loading = true
        let here = viewer.path
        Library.shared.notesLinking(to: key) { rows in
            incoming = rows.filter { $0.filePath != here }
            loading = false
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("This paper links to").font(.subheadline.weight(.semibold))
                let outs = outgoing
                if outs.isEmpty {
                    Text("No links yet. In a note, type @ and a few letters of an author, title or key, then press Return.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(outs) { o in
                    let e = entry(o.key)
                    VStack(alignment: .leading, spacing: 3) {
                        Button {
                            if let f = e?.file { Library.shared.openLinked(path: f, page: 0) }
                            else { Library.shared.showFlash("No PDF for @\(o.key)") }
                        } label: {
                            Text(e.map { "\($0.shortCite) \($0.title)" } ?? "@\(o.key)")
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.link)
                        .help(e?.file == nil ? "@\(o.key) has no PDF in your library" : "Open this paper")
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if let n = o.note {
                                Button(n.pageLabel.isEmpty ? "Your note" : "Your note, p. \(n.pageLabel)") { viewer.reveal(n) }
                                    .buttonStyle(.link)
                                    .help("Show this note's passage here")
                            } else {
                                Text("About this paper")
                            }
                            Text("· " + short(o.text)).foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                }

                Divider()
                Text("Linked from").font(.subheadline.weight(.semibold))
                if thisKey == nil {
                    Text("This PDF has no citation key, so nothing can link to it yet.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if incoming.isEmpty {
                    Text(loading ? "Looking…" : "No notes in other papers link here yet.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(incoming, id: \.rowid) { r in
                    let e = Library.shared.bib.entry(forPath: r.filePath)
                    VStack(alignment: .leading, spacing: 3) {
                        Button {
                            Library.shared.openLinked(path: r.filePath, page: r.page + 1)
                        } label: {
                            Text(e.map { "\($0.shortCite) \($0.title)" } ?? (r.filePath as NSString).lastPathComponent)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.link)
                        .help("Open that paper at this note")
                        Text((r.label.isEmpty ? "" : "p. \(r.label) · ") + short(r.comment))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .onAppear { load() }
        .onChange(of: viewer.path) { _ in load() }
        .onChange(of: viewer.docGen) { _ in load() }
    }
}

extension Library {
    /// Notes in the search index that cite a paper with [@key] (or the old [[@key]]) (highlights' notes and "About this paper").
    func notesLinking(to key: String, done: @escaping ([NoteRow]) -> Void) {
        let query = "\"" + key.replacingOccurrences(of: "\"", with: "") + "\""
        readQ.async {
            let rows = self.reader.searchNotes(query).filter {
                !$0.filePath.isEmpty && Marginalia.linkKeys(in: $0.comment).contains(key)
            }
            DispatchQueue.main.async { done(rows) }
        }
    }

    /// Saves corrected details (author, title, year…) of a paper in library.bib. The key never changes.
    @discardableResult
    func saveDetails(_ e: BibEntry, type: String, changes: [String: String]) -> Bool {
        let text = BibWriter.edited(e, type: type, changes: changes)
        do {
            try BibWriter.replace(key: e.key, with: text, in: URL(fileURLWithPath: Paths.libraryBib))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't save the details of @\(e.key)"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return false
        }
        reloadBib(force: true)
        showFlash("Saved the details of @\(e.key)")
        return true
    }

    /// Opens a paper at a page (1-based; 0 = where it opens normally), as a pdfsearch:// link would.
    func openLinked(path: String, page: Int) {
        linkRequest = LinkRequest(path: path, page: page, n: (linkRequest?.n ?? 0) + 1)
    }

    // MARK: papers you've looked at (2.25)

    /// View ▸ Back (⌘[) / Forward (⌘])
    func goInHistory(back: Bool) {
        historyRequest = HistoryRequest(back: back, n: (historyRequest?.n ?? 0) + 1)
    }

    func setHistory(back: Bool, forward: Bool) {
        if canGoBack != back { canGoBack = back }
        if canGoForward != forward { canGoForward = forward }
    }

    /// Edit ▸ Show Recently Viewed (⇧⌘R): the list, read afresh even when it's already showing
    func showRecentlyViewed() {
        if scope == Library.viewedScope { searching = true; runSearchNow() } else { scope = Library.viewedScope }
    }

    /// A paper has been open long enough to count as looked at (`Viewer.dwellSeconds`).
    func markViewed(_ path: String, page: Int) {
        let now = Date().timeIntervalSince1970
        writeQ.async { self.writer.markViewed(path, at: now, page: page) }
    }

    /// The page you were on when you left a paper you'd looked at. `wait`: written before returning (the app quitting).
    func viewedPage(_ path: String, page: Int, wait: Bool = false) {
        if wait {
            // quitting: a connection of its own, so it doesn't wait behind indexing queued on writeQ
            DB(path: indexFile).viewedPage(path, page: page)
        } else {
            writeQ.async { self.writer.viewedPage(path, page: page) }
        }
    }
}

/// Edit Details…: correct a paper's author, title, year and where it was published, in library.bib.
struct EditDetailsView: View {
    let entry: BibEntry
    var done: () -> Void
    @State private var type: String
    @State private var values: [String: String]

    static let types = ["article", "inproceedings", "book", "incollection", "phdthesis", "mastersthesis", "online", "misc"]
    static func typeName(_ t: String) -> String {
        switch t {
        case "article": return "Journal article"
        case "inproceedings": return "Conference paper"
        case "book": return "Book"
        case "incollection": return "Book chapter"
        case "phdthesis": return "PhD thesis"
        case "mastersthesis": return "Master's thesis"
        case "online": return "Web page"
        case "misc": return "Other"
        default: return t
        }
    }
    /// the field for where it was published, by type
    private var container: (key: String, label: String) {
        switch type {
        case "article": return ("journal", "Journal")
        case "inproceedings", "incollection": return ("booktitle", type == "inproceedings" ? "Proceedings" : "Book title")
        case "phdthesis", "mastersthesis": return ("school", "University")
        case "online": return ("organization", "Website")
        default: return ("publisher", "Publisher")
        }
    }

    init(entry: BibEntry, done: @escaping () -> Void) {
        self.entry = entry
        self.done = done
        _type = State(initialValue: entry.type)
        var v: [String: String] = [:]
        for k in ["author", "editor", "title", "year", "journal", "booktitle", "school", "organization", "publisher", "doi", "url"] {
            v[k] = entry.fields[k] ?? ""
        }
        _values = State(initialValue: v)
    }

    private func field(_ label: String, _ key: String, prompt: String = "") -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).frame(width: 90, alignment: .trailing).foregroundStyle(.secondary)
            TextField(prompt, text: Binding(get: { values[key] ?? "" }, set: { values[key] = $0 }))
                .textFieldStyle(.roundedBorder)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Edit Details").font(.title2.weight(.semibold))
                Spacer()
                Text("@" + entry.key).font(.callout.monospaced()).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("Kind").frame(width: 90, alignment: .trailing).foregroundStyle(.secondary)
                Picker("", selection: $type) {
                    ForEach(Self.types.contains(entry.type) ? Self.types : Self.types + [entry.type], id: \.self) {
                        Text(Self.typeName($0)).tag($0)
                    }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            field("Authors", "author", prompt: "Last, First and Last, First")
            if !(values["editor"] ?? "").isEmpty || entry.type == "book" { field("Editors", "editor", prompt: "Last, First and Last, First") }
            field("Title", "title")
            field("Year", "year")
            field(container.label, container.key)
            if container.key != "publisher" { field("Publisher", "publisher") }
            field("DOI", "doi")
            field("Web address", "url")
            Text("Several people: Last, First and Last, First. The key stays the same, so links and citations keep working.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { done() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if Library.shared.saveDetails(entry, type: type, changes: values) { done() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

/// "About this paper": free notes on the whole paper, saved in the PDF and in its Markdown note.
struct SummaryBox: View {
    @ObservedObject var viewer: Viewer
    @State private var text = ""
    @State private var loaded = false
    @State private var focused = false

    private var boxHeight: CGFloat {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { max(1, Int(ceil(Double($0.count) / 36.0))) }
            .reduce(0, +)
        return min(220, max(64, CGFloat(lines) * 17 + 20))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("About this paper", systemImage: "doc.text")
                .font(.subheadline.weight(.semibold))
            ZStack(alignment: .topLeading) {
                NoteTextView(text: $text, focused: $focused)
                    .padding(4)
                if text.isEmpty {
                    Text("Summary, main argument, how you might use it…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: boxHeight)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke(focused ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: focused ? 2 : 1))
        }
        .onAppear {
            if !loaded { text = viewer.summary; loaded = true }
        }
        .onChange(of: text) { t in if loaded { viewer.updateSummary(t) } }
    }
}

/// One highlight: page, passage, a note box that's always ready to type in, and a Remove button.
struct NoteCard: View {
    let note: MarginNote
    @ObservedObject var viewer: Viewer
    @State private var text = ""
    @State private var loaded = false
    @State private var editingQuote = false
    @State private var quoteText = ""
    @State private var focused = false
    @ObservedObject private var draft = DraftTarget.shared

    /// a highlight on a photographed page: its text was read from the picture, so it can be corrected
    private var fromPhoto: Bool { note.annotation.page.map(PageLabels.isPhotoPage) ?? false }

    /// rough height for the note box: grows with the text, never huge
    private var boxHeight: CGFloat {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { max(1, Int(ceil(Double($0.count) / 34.0))) }
            .reduce(0, +)
        return min(240, max(52, CGFloat(lines) * 17 + 18))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if let level = note.level {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(nsColor: level.nsColor.withAlphaComponent(0.9)))
                        .frame(width: 12, height: 12)
                        .help(level.name)
                } else {
                    Image(systemName: "note.text").foregroundStyle(.secondary)
                }
                Button(note.pageLabel.isEmpty ? "Go to passage" : "Page \(note.pageLabel)") { viewer.reveal(note) }
                    .buttonStyle(.link)
                    .help("Go to this passage")
                Spacer()
                if let t = draft.title, !note.quote.isEmpty {
                    Button {
                        Library.shared.insertQuote(note.quote, pageLabel: note.pageLabel, path: viewer.path)
                    } label: {
                        Label("Insert", systemImage: "text.insert")
                    }
                    .buttonStyle(.borderless)
                    .help("Put this quote, with its citation, into “\(t)” at the cursor (the paper or its parking lot, whichever you last wrote in)")
                }
                if fromPhoto && !note.quote.isEmpty {
                    Button {
                        quoteText = note.quote
                        editingQuote.toggle()
                    } label: {
                        Label(editingQuote ? "Done" : "Edit", systemImage: editingQuote ? "checkmark" : "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("Correct the text read from the photo. It saves as you type.")
                }
                Button(role: .destructive) { viewer.removeHighlight(note.annotation) } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(.borderless)
                .help("Remove this highlight and its note")
            }
            if editingQuote {
                TextEditor(text: $quoteText)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: min(260, max(70, CGFloat(quoteText.count / 34 + 2) * 16)))
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 1))
                    .onChange(of: quoteText) { t in viewer.updateQuote(note, t) }
            } else if !note.quote.isEmpty {
                Text(note.quote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(fromPhoto ? nil : 5)
                    .textSelection(.enabled)
            }
            ZStack(alignment: .topLeading) {
                NoteTextView(text: $text, focused: $focused)
                    .padding(4)
                if text.isEmpty {
                    Text("Write a note…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: boxHeight)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke(focused ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: focused ? 2 : 1))
            if note.level != nil {
                // Essential or not: changes the highlight's colour (red-pink / yellow)
                Toggle(isOn: Binding(
                    get: { note.level == .essential },
                    set: { viewer.setLevel(note.annotation, $0 ? .essential : .interesting) })) {
                    Text("Essential").font(.callout.weight(note.level == .essential ? .semibold : .regular))
                }
                .toggleStyle(.checkbox)
                .help("Tick for the passages that matter most (red-pink). Unticked = Interesting (yellow).")
            }
            let tags = Marginalia.tags(in: text)
            if !tags.isEmpty {
                FlowLayout(spacing: 4) {
                    ForEach(tags, id: \.self) { t in TagChip(tag: t) }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(viewer.spotlightNoteID == note.id ? Color.primary.opacity(0.55) : Color.secondary.opacity(0.15),
                    lineWidth: viewer.spotlightNoteID == note.id ? 1.5 : 1))
        .contentShape(Rectangle())
        // a click anywhere on the card (the note box too) shows its highlight in the PDF
        .simultaneousGesture(TapGesture().onEnded { viewer.reveal(note) })
        .onAppear {
            if !loaded { text = note.comment; loaded = true }
            if viewer.focusNoteID == note.id { DispatchQueue.main.async { focused = true; viewer.focusNoteID = nil } }
        }
        .onChange(of: text) { t in if loaded { viewer.updateComment(note, t) } }
        .onChange(of: viewer.focusNoteID) { id in
            if id == note.id { DispatchQueue.main.async { focused = true; viewer.focusNoteID = nil } }
        }
    }
}


// MARK: - Preview: the paper as it will print, in a conference template (Writing ▸ Preview, ⌘3)

/// A conference template: a folder in Writing/Templates holding a .tex (with \documentclass) and its class files.
struct PaperTemplate: Identifiable, Equatable {
    let name: String        // the folder's name in Templates: "NIME"
    let tex: String         // the template's .tex
    var dir: String { (tex as NSString).deletingLastPathComponent }
    var id: String { tex }
}

/// Typesets the open paper in its template, in the background, each time it's saved; keeps the last good PDF.
final class PaperPreview: ObservableObject {
    static let shared = PaperPreview()
    /// Writing/Templates: one folder per template (a .zip put here is unpacked into one)
    static var folder: String { Paths.writing + "/Templates" }
    static var shown: Bool { UserDefaults.standard.bool(forKey: "showPreview") }

    /// the last good PDF, and the note it's of
    @Published private(set) var pdf: Data?
    @Published private(set) var pdfPath: String?
    @Published private(set) var pages = 0
    @Published private(set) var busy = false
    /// why the last try didn't work (the PDF showing, if any, is the one before)
    @Published private(set) var problem: String?
    /// 2.33: a figure that couldn't go a page earlier or later, said plainly
    @Published private(set) var note: String?
    /// 2.35.1: each captioned figure's number as printed in the PDF showing (name → number); the editor shows these
    @Published private(set) var printed: [String: Int] = [:]
    @Published private(set) var templates: [PaperTemplate] = []
    @Published private(set) var templateName = ""
    @Published var chosen = UserDefaults.standard.string(forKey: "previewTemplate") ?? "" {
        didSet {
            guard chosen != oldValue else { return }
            UserDefaults.standard.set(chosen, forKey: "previewTemplate")
            last = nil
            update()
        }
    }

    private let queue = DispatchQueue(label: "local.pdfsearch.preview", qos: .userInitiated)
    private var running = false
    private var waiting: (paper: String, path: String)?
    /// what the PDF showing was made from, so an unchanged paper isn't typeset again
    private var last: String?
    /// where the preview was when it last went away
    var place: PreviewPlace?

    /// The paper was opened, saved or shown: typeset it again (after the one being typeset, if any).
    func update() {
        guard PaperPreview.shown, Library.shared.page == .writing, let path = Writing.shared.current else { return }
        let paper = Writing.shared.paperText
        if running { waiting = (paper, path); return }
        start(paper, path)
    }

    private func start(_ paper: String, _ path: String) {
        running = true
        let wanted = chosen
        let bibDate = (try? FileManager.default.attributesOfItem(atPath: Paths.libraryBib))?[.modificationDate] as? Date
        let dir = (path as NSString).deletingLastPathComponent
        let stamp = path + "\u{1F}" + wanted + "\u{1F}" + "\(bibDate?.timeIntervalSince1970 ?? 0)" + "\u{1F}" + PaperPreview.picturesStamp(dir) + "\u{1F}" + paper
        if stamp == last, pdfPath == path, problem == nil { finish(); return }
        busy = true
        queue.async {
            let list = PaperPreview.findTemplates()
            let t = list.first { $0.name == wanted } ?? list.first
            let r = t.map { PaperPreview.typeset(paper: paper, template: $0, paperDir: dir) }
                ?? (nil, "No template yet. Put a conference template (a folder or .zip with its .tex and .cls files) in \(PaperPreview.folder.replacingOccurrences(of: NSHomeDirectory(), with: "~")).", nil, [:])
            let doc = r.pdf.flatMap { PDFDocument(data: $0) }
            DispatchQueue.main.async {
                if list != self.templates { self.templates = list }
                self.templateName = t?.name ?? ""
                if let d = r.pdf, let doc = doc {
                    self.pdf = d
                    self.pdfPath = path
                    self.pages = doc.pageCount
                    self.problem = nil
                    self.note = r.note
                    if self.printed != r.numbers {
                        self.printed = r.numbers
                        Writing.shared.paperEditor?.needsDisplay = true
                    }
                    self.last = stamp
                } else {
                    if self.pdfPath != path { self.pdf = nil; self.pdfPath = path; self.pages = 0; self.printed = [:] }
                    self.problem = r.problem ?? "Couldn't typeset the paper."
                    self.last = nil
                }
                self.finish()
            }
        }
    }

    /// The Figures folder's pictures and their dates, so a changed picture is typeset again.
    static func picturesStamp(_ dir: String) -> String {
        let f = dir + "/Figures"
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: f)) ?? []).sorted().map { n -> String in
            let d = (try? fm.attributesOfItem(atPath: f + "/" + n))?[.modificationDate] as? Date
            return n + "@" + String(d?.timeIntervalSince1970 ?? 0)
        }.joined(separator: "|")
    }

    private func finish() {
        running = false
        busy = false
        if let w = waiting {
            waiting = nil
            busy = true
            start(w.paper, w.path)
        }
    }

    // MARK: templates

    /// The templates in Writing/Templates (any .zip there is unpacked into a folder first, then put in the Trash).
    static func findTemplates() -> [PaperTemplate] {
        let fm = FileManager.default
        let root = folder
        guard let names = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        for n in names where n.lowercased().hasSuffix(".zip") {
            let zip = root + "/" + n
            let into = root + "/" + (n as NSString).deletingPathExtension
            guard !fm.fileExists(atPath: into) else { continue }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip, into]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                p.waitUntilExit()
                if p.terminationStatus == 0 { try? fm.trashItem(at: URL(fileURLWithPath: zip), resultingItemURL: nil) }
            }
        }
        var out: [PaperTemplate] = []
        for n in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted() where !n.hasPrefix(".") {
            let dir = root + "/" + n
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue, let tex = mainTeX(in: dir) else { continue }
            out.append(PaperTemplate(name: n, tex: tex))
        }
        return out
    }

    /// The template's own .tex in a folder (or a folder inside it, from a zip): one with \documentclass,
    /// a "paper" one first (NIME's zip also has music and alt.nime ones), then a "template" one, then the shallowest.
    static func mainTeX(in dir: String) -> String? {
        let fm = FileManager.default
        guard let en = fm.enumerator(atPath: dir) else { return nil }
        var found: [String] = []
        while let rel = en.nextObject() as? String {
            if rel.split(separator: "/").count > 3 || rel.hasPrefix("__MACOSX") { continue }
            guard rel.lowercased().hasSuffix(".tex") else { continue }
            let path = dir + "/" + rel
            guard let s = (try? String(contentsOfFile: path, encoding: .utf8)) ?? (try? String(contentsOfFile: path, encoding: .isoLatin1)),
                  s.hasPrefix("\\documentclass") || s.contains("\n\\documentclass") else { continue }
            found.append(rel)
        }
        func rank(_ r: String) -> (Int, Int, String) {
            let n = (r as NSString).lastPathComponent.lowercased()
            return (n.contains("paper") ? 0 : n.contains("template") ? 1 : 2, r.split(separator: "/").count, r)
        }
        return found.min { rank($0) < rank($1) }.map { dir + "/" + $0 }
    }

    // MARK: typesetting

    /// What typesets: MacTeX's latexmk if it's installed, otherwise Tectonic (from Homebrew).
    enum Engine: Equatable {
        case latexmk(String), tectonic(String)
        static func find() -> Engine? {
            let fm = FileManager.default
            if fm.isExecutableFile(atPath: "/Library/TeX/texbin/latexmk") { return .latexmk("/Library/TeX/texbin/latexmk") }
            for p in ["/opt/homebrew/bin/tectonic", "/usr/local/bin/tectonic", NSHomeDirectory() + "/.cargo/bin/tectonic"]
            where fm.isExecutableFile(atPath: p) { return .tectonic(p) }
            return nil
        }
        var name: String { if case .latexmk = self { return "latexmk" } else { return "tectonic" } }
    }

    /// ~/Library/Caches/PDF Search/Preview: where the paper is typeset
    static var workFolder: String {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PDF Search/Preview", isDirectory: true).path
    }

    /// The paper typeset in the template: the PDF, or why not. Runs the typesetter; call it off the main thread.
    /// `paperDir` is the paper's folder, where its pictures' paths start (Figures/…).
    /// 2.33: typesets with each paragraph's page reported; when a figure has {.previous} or {.next}, typesets again with
    /// that figure put before the paragraph on the page it should go on. `note` says which couldn't move.
    /// 2.35.1: `numbers`: each captioned figure's number as printed (name → number), figures numbered in the order they print.
    static func typeset(paper: String, template: PaperTemplate, paperDir: String?, in work: String = workFolder) -> (pdf: Data?, problem: String?, note: String?, numbers: [String: Int]) {
        guard let engine = Engine.find() else {
            return (nil, "To show the paper as it will print, PDF Search needs a typesetter. In Terminal, run “brew install tectonic”.", nil, [:])
        }
        let fm = FileManager.default
        do { try fm.createDirectory(atPath: work, withIntermediateDirectories: true) } catch {
            return (nil, "Couldn't make the folder \(work): \(error.localizedDescription)", nil, [:])
        }
        guard let tpl = (try? String(contentsOfFile: template.tex, encoding: .utf8)) ?? (try? String(contentsOfFile: template.tex, encoding: .isoLatin1)) else {
            return (nil, "Couldn't read the template \(template.tex)", nil, [:])
        }
        // the template's own files (its .cls, .bst, .sty …), then library.bib
        let skip: Set<String> = ["tex", "pdf", "docx", "doc", "md", "txt", "zip", "log", "aux"]
        for f in (try? fm.contentsOfDirectory(atPath: template.dir)) ?? [] where !f.hasPrefix(".") {
            let from = template.dir + "/" + f
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: from, isDirectory: &isDir), !isDir.boolValue,
                  !skip.contains((f as NSString).pathExtension.lowercased()) else { continue }
            copyIfChanged(from, to: work + "/" + f)
        }
        copyIfChanged(Paths.libraryBib, to: work + "/library.bib")
        let figure: (String) -> String? = { picture($0, paperDir: paperDir, work: work) }
        func aux() -> PaperTeX.PageReport {
            func read(_ f: String) -> String {
                (try? String(contentsOfFile: work + "/" + f, encoding: .utf8)) ?? (try? String(contentsOfFile: work + "/" + f, encoding: .isoLatin1)) ?? ""
            }
            // 2.35.2: where figures printed is in paper.pos
            return PaperTeX.pageReport(aux: read("paper.aux") + "\n" + read("paper.pos"))
        }
        var marks = PaperTeX.Marks()
        var first = run(PaperTeX.document(paper: paper, template: tpl, bib: "library", marks: marks, figure: figure), engine: engine, work: work)
        var placeNote: String?
        if first.pdf == nil {
            // 2.35.2: an old paper.aux can stop it: again without it; then, if noting where figures print is what stops it,
            // without that (figures numbered as written)
            try? FileManager.default.removeItem(atPath: work + "/paper.aux")
            let again = run(PaperTeX.document(paper: paper, template: tpl, bib: "library", marks: marks, figure: figure), engine: engine, work: work)
            if again.pdf != nil {
                first = again
            } else {
                marks.places = false
                try? FileManager.default.removeItem(atPath: work + "/paper.aux")
                let plain = run(PaperTeX.document(paper: paper, template: tpl, bib: "library", marks: marks, figure: figure), engine: engine, work: work)
                guard plain.pdf != nil else { return (nil, first.problem, nil, [:]) }
                placeNote = "Figures are numbered in the order they're written: PDF Search couldn't see where they printed (" + (first.problem ?? "the typesetter stopped") + ")"
                first = plain
            }
        }
        func pageCount(_ d: Data?) -> Int { d.flatMap { PDFDocument(data: $0) }?.pageCount ?? 0 }
        let firstParts = PaperTeX.parts(paper, marks: PaperTeX.Marks())
        let banners = PaperTeX.pictures(in: paper).filter { $0.layout.place == .banner && !$0.caption.trimmingCharacters(in: .whitespaces).isEmpty }.count
        var pdf = first.pdf
        var report = aux()
        // 2.35: pinned figures ({page=N}) are where they were asked to be, or say why not
        var notes = PaperTeX.pinNotes(firstParts.pins, report: report, pages: pageCount(first.pdf))
        // 2.35: each {.previous}/{.next} figure pinned a page before or after where it is now, and typeset again
        if !firstParts.shifted.isEmpty {
            let plan = PaperTeX.moves(firstParts.shifted, report: report)
            if plan.moves.isEmpty {
                notes += plan.notes
            } else {
                marks.pins = plan.moves
                let second = run(PaperTeX.document(paper: paper, template: tpl, bib: "library", marks: marks, figure: figure), engine: engine, work: work)
                guard second.pdf != nil else {
                    return (first.pdf, nil, "Figures not moved a page: " + (second.problem ?? "the second typesetting didn't work"), PaperTeX.numbersPrinted(report))
                }
                pdf = second.pdf
                report = aux()
                notes = PaperTeX.pinNotes(PaperTeX.parts(paper, marks: marks).pins, report: report, pages: pageCount(pdf)) + plan.notes
            }
        }
        // 2.35.1: figures numbered in the order they print; typeset once more if that isn't the order they're numbered in
        let inPrint = PaperTeX.printNumbers(report, banners: banners)
        if !inPrint.isEmpty, inPrint.contains(where: { report.figures[$0.key].flatMap { Int($0.number) } != $0.value }) {
            marks.numbers = inPrint
            let renumbered = run(PaperTeX.document(paper: paper, template: tpl, bib: "library", marks: marks, figure: figure), engine: engine, work: work)
            if renumbered.pdf != nil {
                pdf = renumbered.pdf
                report = aux()
            }
        }
        if let n = placeNote { notes.append(n) }
        return (pdf, nil, notes.isEmpty ? nil : notes.joined(separator: ". "), PaperTeX.numbersPrinted(report))
    }

    /// One typesetting of `tex` in `work`: the PDF, or why not.
    private static func run(_ tex: String, engine: Engine, work: String) -> (pdf: Data?, problem: String?) {
        let fm = FileManager.default
        let texPath = work + "/paper.tex", pdfPath = work + "/paper.pdf", outPath = work + "/typesetter.txt"
        do { try tex.write(toFile: texPath, atomically: true, encoding: .utf8) } catch {
            return (nil, "Couldn't write \(texPath): \(error.localizedDescription)")
        }
        try? fm.removeItem(atPath: pdfPath)
        try? fm.removeItem(atPath: work + "/paper.pos")     // 2.35.2: written again by this typesetting, if at all
        fm.createFile(atPath: outPath, contents: nil)

        let p = Process()
        p.currentDirectoryURL = URL(fileURLWithPath: work, isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/Library/TeX/texbin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        switch engine {
        case .latexmk(let tool):
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["-pdf", "-interaction=nonstopmode", "-halt-on-error", "-file-line-error", "paper.tex"]
        case .tectonic(let tool):
            p.executableURL = URL(fileURLWithPath: tool)
            // 2.33: the .aux kept, for the pages of paragraphs and figures
            p.arguments = ["--keep-logs", "--keep-intermediates", "--chatter", "minimal", "paper.tex"]
        }
        let out = FileHandle(forWritingAtPath: outPath)
        p.standardOutput = out ?? FileHandle.nullDevice
        p.standardError = out ?? FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch {
            try? out?.close()
            return (nil, "Couldn't start \(engine.name): \(error.localizedDescription)")
        }
        // Tectonic fetches what the template needs the first time, so allow a few minutes
        if done.wait(timeout: .now() + 300) == .timedOut {
            p.terminate()
            _ = done.wait(timeout: .now() + 5)
            try? out?.close()
            return (nil, "Typesetting took more than 5 minutes and was stopped.")
        }
        try? out?.close()
        if p.terminationStatus == 0, let d = fm.contents(atPath: pdfPath), !d.isEmpty { return (d, nil) }
        let said = ((try? String(contentsOfFile: outPath, encoding: .utf8)) ?? "") + "\n"
            + ((try? String(contentsOfFile: work + "/paper.log", encoding: .isoLatin1)) ?? "")
        return (nil, problem(in: said, tex: tex))
    }

    /// Where a picture's file is: its path from the paper's folder, or a file of the same name in the paper's Figures
    /// folder. nil if there's neither. (The preview and the editor's orange for a missing picture both use it.)
    static func pictureFile(_ path: String, paperDir: String?) -> String? {
        var tries: [String] = []
        if path.hasPrefix("/") { tries.append(path) }
        else if path.hasPrefix("~") { tries.append((path as NSString).expandingTildeInPath) }
        else if let d = paperDir {
            tries.append(d + "/" + path)
            tries.append(d + "/Figures/" + (path as NSString).lastPathComponent)
        }
        return tries.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// LaTeX reads PNG, JPEG and PDF pictures
    static let pictureTypes: Set<String> = ["png", "jpg", "jpeg", "pdf"]

    /// A picture copied into the typesetting folder under a name without spaces (other kinds made PNG first).
    /// The name to give LaTeX, or nil if the file isn't there.
    static func picture(_ path: String, paperDir: String?, work: String) -> String? {
        let fm = FileManager.default
        guard let from = pictureFile(path, paperDir: paperDir) else { return nil }
        let ext = (from as NSString).pathExtension.lowercased()
        let rel = paperDir.map { from.hasPrefix($0 + "/") ? String(from.dropFirst($0.count + 1)) : from } ?? from
        var base = String((rel as NSString).deletingPathExtension.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        while base.hasPrefix("-") { base.removeFirst() }
        if base.isEmpty { base = "picture" }
        try? fm.createDirectory(atPath: work + "/pictures", withIntermediateDirectories: true)
        if pictureTypes.contains(ext) {
            let name = "pictures/" + base + "." + ext
            copyIfChanged(from, to: work + "/" + name)
            return name
        }
        // HEIC, TIFF, GIF, WebP…: a PNG of it, made again only when the picture changes
        let name = "pictures/" + base + "-" + ext + ".png"
        let to = work + "/" + name
        let a = (try? fm.attributesOfItem(atPath: from))?[.modificationDate] as? Date
        let b = (try? fm.attributesOfItem(atPath: to))?[.modificationDate] as? Date
        if let a = a, let b = b, b >= a { return name }
        guard let img = NSImage(contentsOfFile: from), let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: to))) != nil else { return nil }
        return name
    }

    private static func copyIfChanged(_ from: String, to: String) {
        let fm = FileManager.default
        let a = try? fm.attributesOfItem(atPath: from), b = try? fm.attributesOfItem(atPath: to)
        if let a = a, let b = b, a[.size] as? Int == b[.size] as? Int,
           a[.modificationDate] as? Date == b[.modificationDate] as? Date { return }
        try? fm.removeItem(atPath: to)
        try? fm.copyItem(atPath: from, toPath: to)
    }

    /// The first error the typesetter gave, in a line: "Undefined control sequence, at: …the words…".
    static func problem(in said: String, tex: String) -> String {
        let lines = said.components(separatedBy: .newlines)
        let texLines = tex.components(separatedBy: "\n")
        for (i, l) in lines.enumerated() {
            var msg: String?
            var lineNo: Int?
            if l.hasPrefix("! ") {
                msg = String(l.dropFirst(2))
            } else if let r = l.range(of: "paper.tex:"), l.hasPrefix("./paper.tex:") || l.contains("error:") {
                // latexmk -file-line-error: ./paper.tex:57: Undefined control sequence.   tectonic: error: paper.tex:57: …
                let rest = l[r.upperBound...]
                let num = rest.prefix { $0.isNumber }
                lineNo = Int(num)
                msg = String(rest.dropFirst(num.count)).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            } else if l.hasPrefix("error: ") {
                msg = String(l.dropFirst(7))
            }
            guard var m = msg, !m.isEmpty else { continue }
            if lineNo == nil {
                for k in lines[(i + 1)..<min(lines.count, i + 8)] where k.hasPrefix("l.") {
                    lineNo = Int(k.dropFirst(2).prefix { $0.isNumber })
                    break
                }
            }
            if !m.hasSuffix(".") { m += "." }
            if let n = lineNo, n >= 1, n <= texLines.count {
                let at = texLines[n - 1].trimmingCharacters(in: .whitespaces)
                if !at.isEmpty { m += " At: " + (at.count > 90 ? String(at.prefix(90)) + "…" : at) }
            }
            return m
        }
        return "The typesetter stopped without saying why. Its report is in \(workFolder.replacingOccurrences(of: NSHomeDirectory(), with: "~"))/typesetter.txt."
    }
}

/// The preview beside the paper: the PDF, and a line under it with the template and the page count.
struct PreviewPane: View {
    @ObservedObject private var pv = PaperPreview.shared
    @ObservedObject private var w = Writing.shared

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let d = pv.pdf, pv.pdfPath == w.current, let p = pv.pdfPath {
                    PreviewPDFView(data: d, path: p)
                } else if let problem = pv.problem, !pv.busy {
                    VStack(spacing: 10) {
                        Text(problem)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if pv.templates.isEmpty {
                            Button("Show the Templates Folder") {
                                try? FileManager.default.createDirectory(atPath: PaperPreview.folder, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(URL(fileURLWithPath: PaperPreview.folder, isDirectory: true))
                            }
                        }
                    }
                    .padding(24)
                } else {
                    Text("Typesetting…").foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack(spacing: 8) {
                if pv.templates.count > 1 {
                    Menu(pv.templateName) {
                        ForEach(pv.templates) { t in Button(t.name) { pv.chosen = t.name } }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("The template the paper is shown in")
                } else {
                    Text(pv.templateName)
                }
                Spacer()
                if pv.busy {
                    Text("Updating…")
                } else if let problem = pv.problem, pv.pdf != nil, pv.pdfPath == w.current {
                    Text("Not updated: " + problem)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(problem)
                } else if pv.pdf != nil, pv.pdfPath == w.current {
                    // 2.33: a figure that couldn't go a page earlier or later
                    if let n = pv.note {
                        Text(n)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(n)
                    }
                    Text(pv.pages == 1 ? "1 page" : "\(pv.pages) pages").monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .onAppear { pv.update() }
        .onChange(of: w.current) { _ in pv.update() }
    }
}

/// The typeset paper, fitted to the pane's width. A new version keeps the place you were reading, and the zoom.
/// 2.34: the zoom is ours (`autoScales` off), as in Reading: with `autoScales` on, PDFKit fitted the page to the
/// width again whenever the pane was laid out or a new version came in, so a pinch-zoom snapped back.
struct PreviewPDFView: NSViewRepresentable {
    let data: Data
    let path: String

    final class Coordinator {
        var data: Data?
        var path: String?
        weak var view: PDFView?
        /// the zoom chosen by pinching; nil = fitted to the pane's width
        var userScale: CGFloat?
        /// true while the zoom is set here (so it isn't taken as a pinch)
        var settingScale = false
        var observers: [NSObjectProtocol] = []
        /// the preview on screen, for View ▸ Zoom to Fit (⌘0) in Writing
        static weak var current: Coordinator?

        /// The pinched zoom, or fitted to the width.
        func applyScale() {
            guard let v = view, v.document != nil else { return }
            let s = userScale ?? v.scaleFactorForSizeToFit
            guard s > 0 else { return }
            settingScale = true
            v.autoScales = false
            if abs(v.scaleFactor - s) > 0.0001 { v.scaleFactor = s }
            settingScale = false
        }

        deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// View ▸ Zoom to Fit (⌘0) while writing: the preview fitted to the pane's width again.
    static func zoomToFit() {
        guard let c = Coordinator.current else { return }
        c.userScale = nil
        c.applyScale()
    }

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = false
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        v.backgroundColor = .underPageBackgroundColor
        let c = context.coordinator
        c.view = v
        Coordinator.current = c
        // the place it was left at, if it's coming back (its zoom too)
        if let p = PaperPreview.shared.place, !p.fits { c.userScale = p.scale }
        let nc = NotificationCenter.default
        // any zoom not set here is a pinch: keep it
        c.observers.append(nc.addObserver(forName: .PDFViewScaleChanged, object: v, queue: nil) { [weak c] _ in
            guard let c = c, !c.settingScale, let v = c.view, v.window != nil, v.document != nil else { return }
            c.userScale = v.scaleFactor
        })
        // while not zoomed, the page stays fitted to the width when the pane changes size
        v.postsFrameChangedNotifications = true
        c.observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: v, queue: nil) { [weak c] _ in
            guard let c = c, c.userScale == nil else { return }
            c.applyScale()
        })
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        let c = context.coordinator
        guard c.data != data || c.path != path, let doc = PDFDocument(data: data) else { return }
        // the place: the page and the point at the top of the view, if it's the same paper
        // (or, when the pane has just come back, where it was when it went away)
        var keep: PreviewPlace?
        if c.path == path { keep = PreviewPDFView.place(of: v, path: path, fits: c.userScale == nil) }
        else if c.path == nil, let p = PaperPreview.shared.place, p.path == path { keep = p }
        c.data = data
        c.path = path
        c.settingScale = true
        v.document = doc
        c.settingScale = false
        c.applyScale()
        guard let k = keep, doc.pageCount > 0, let pg = doc.page(at: min(k.page, doc.pageCount - 1)) else { return }
        let dest = PDFDestination(page: pg, at: k.point)
        let go = { [weak c] in
            c?.applyScale()
            v.go(to: dest)
        }
        go()
        for delay in [0.05, 0.3] { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: go) }
    }

    /// Going away (back to Reading, or the preview hidden): kept, so it comes back at the same place and zoom.
    static func dismantleNSView(_ v: PDFView, coordinator: Coordinator) {
        if let p = coordinator.path, let place = place(of: v, path: p, fits: coordinator.userScale == nil) {
            PaperPreview.shared.place = place
        }
        if Coordinator.current === coordinator { Coordinator.current = nil }
    }

    static func place(of v: PDFView, path: String, fits: Bool) -> PreviewPlace? {
        guard let doc = v.document, let dest = v.currentDestination, let pg = dest.page else { return nil }
        return PreviewPlace(path: path, page: doc.index(for: pg), point: dest.point, fits: fits, scale: v.scaleFactor)
    }
}

/// Where the preview was scrolled to, and its zoom.
struct PreviewPlace {
    let path: String
    let page: Int
    let point: NSPoint
    let fits: Bool          // fitted to the width (not zoomed by hand)
    let scale: CGFloat
}


// MARK: - Preview: Markdown to LaTeX (no Apple frameworks; also compiled and tested on Linux)

/// The paper in Writing as a LaTeX file in a conference template (Writing ▸ Preview).
/// No guessing: the first heading is the title, a heading called Abstract or Keywords fills that part of the
/// template, every other heading is a section, and [@key] is \citep, @key \citet. Each line is a paragraph,
/// as a word processor writes them (one line per paragraph, a tab at the start). A picture, ![Caption](Figures/x.png), is a figure
/// placed after its paragraph; settings after it, {.wide .bottom width=70%}, say how wide and where (`Layout`).
/// Tables are left out for now.
enum PaperTeX {
    /// The paper's parts, ready for the template.
    struct Parts: Equatable {
        var title = ""
        var abstract = ""
        var keywords = ""
        var body = ""
        var acks = ""
        var cites = false
        var figures = 0
        var banners: [String] = []  // {.banner}: teaser figures, put before \\maketitle so they sit under the title on page 1
        var wideBottom = false      // a figure across both columns at the bottom of a page: needs stfloats
        var here = false            // a figure "here": needs float's [H]
        // 2.33, with marks (Preview): the body's paragraphs are marked 0, 1, 2 … so the typesetter reports their pages
        var paragraphs = 0
        var shifted: [FigureShift] = []     // figures with {.previous} or {.next}
        // 2.35: pinned figures ({page=N}, and in Preview's second typesetting the .previous/.next ones): their LaTeX, put
        // right after \maketitle and held back there until their page comes (see `pinsTeX`); and what was asked of each
        var pinned: [String] = []
        var pins: [Pin] = []
    }

    /// 2.35: a figure pinned to a page: its name (as in paper.aux), its number as written, the page asked, and whether it
    /// was asked in the paper (page=N) or made from .previous/.next for Preview's second typesetting.
    struct Pin: Equatable {
        let name: String
        let number: Int?
        let page: Int
        let wide: Bool
        let asked: Bool
    }

    /// 2.33: a figure to be put a page earlier (-1) or later (+1); `spot`: the marked paragraph it comes before, as written.
    struct FigureShift: Equatable {
        let name: String
        let shift: Int
        let wide: Bool
        let spot: Int
    }

    /// 2.33: for Preview. Each body paragraph is marked (\pdfsearchmark{k}: its page goes into paper.aux), every captioned
    /// figure keeps the number it has in the text (so a moved one isn't renumbered), and the figures in `moves`
    /// (name → paragraph k) are put just before paragraph k instead of where they're written.
    struct Marks: Equatable {
        /// 2.35: figures pinned to a page (name → page) for this typesetting: the .previous/.next ones, at a page
        /// before or after where the first typesetting put them
        var pins: [String: Int] = [:]
        /// 2.35.1: figures' numbers (name → number) in the order they print, read from the typesetting before
        var numbers: [String: Int] = [:]
        /// 2.35.2: write where figures print (paper.pos); off again if the typesetter can't
        var places = true
    }

    // MARK: blocks

    private static let headingLine = try! NSRegularExpression(pattern: "^(#{1,6})[ \\t]+(\\S.*?)[ \\t#]*$")
    private static let itemLine = try! NSRegularExpression(pattern: "^[ \\t]*(?:([-*+])|(\\d{1,9})[.)])[ \\t]+(.*)$")
    private static let quoteLine = try! NSRegularExpression(pattern: "^ {0,3}>[ \\t]?(.*)$")
    private static let comment = try! NSRegularExpression(pattern: "<!--[\\s\\S]*?-->")

    private static func match(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    private enum Role { case title, abstract, keywords, acks, references, section(Int) }

    /// What a heading is for, by its words.
    private static func role(of heading: String) -> Role? {
        var s = heading.lowercased().trimmingCharacters(in: .whitespaces)
        while let c = s.last, ":.".contains(c) { s.removeLast() }
        switch s {
        case "abstract": return .abstract
        case "keywords", "key words", "author keywords", "keyword": return .keywords
        case "acknowledgments", "acknowledgements", "acknowledgment", "acknowledgement": return .acks
        case "references", "bibliography", "works cited": return .references
        default: return nil
        }
    }

    /// The paper (the top half in Writing, without its parking lot) as the template's parts.
    /// `figure` gives the name to use for a picture's file in the .tex (nil: it's missing).
    static func parts(_ paper: String, marks: Marks? = nil, figure: (String) -> String? = { $0 }) -> Parts {
        var text = paper.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = comment.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        let lines = text.components(separatedBy: "\n")

        // headings: the first one (before any writing) is the title; the rest map to \section and below
        var levels: [Int] = []
        var sawText = false, titleTaken = false
        for l in lines {
            if let h = match(headingLine, l) {
                if !titleTaken && !sawText { titleTaken = true; continue }
                if role(of: h[2]) == nil { levels.append(h[1].count) }
            } else if !l.trimmingCharacters(in: .whitespaces).isEmpty { sawText = true }
        }
        let top = levels.min() ?? 1

        var p = Parts()
        var cites = false
        var where_: Role = .section(0)
        var abstract: [String] = [], keywords: [String] = [], body: [String] = [], acks: [String] = []
        func add(_ s: String) {
            switch where_ {
            case .abstract: abstract.append(s)
            case .keywords: keywords.append(s)
            case .acks: acks.append(s)
            case .references: break
            default: body.append(s)
            }
        }
        func inl(_ s: String) -> String { let r = inline(s); if r.cites { cites = true }; return r.tex }
        var figureCount = 0
        var usedNames: [String: Int] = [:]      // 2.32: figure names for @fig: references, in the order written
        var wideBottom = false, here = false
        // 2.33 (marks): paragraph marks, figures' numbers as written, moved figures
        var inBody: Bool { if case .section = where_ { return true }; return false }
        var marked: [Int] = []                  // where in `body` each marked paragraph starts
        var pendingShifts: [(name: String, shift: Int, wide: Bool)] = []
        let captioned = PaperTeX.pictures(in: text).filter { !$0.caption.trimmingCharacters(in: .whitespaces).isEmpty }
        // 2.35: a pinned figure is set apart from where it's written, so every captioned figure keeps its number as written
        let numbered = marks != nil || PaperTeX.pictures(in: text).contains { $0.layout.pinned }
        let bannerTotal = captioned.filter { $0.layout.place == .banner }.count
        var bannersSoFar = 0, othersSoFar = 0
        // a line's pictures taken out of it, as figures to put after it
        func pictures(_ s: String) -> (rest: String, figures: [String]) {
            let found = PaperTeX.pictures(in: s)
            guard !found.isEmpty else { return (s, []) }
            var rest = s as NSString
            for f in found.reversed() { rest = rest.replacingCharacters(in: f.range, with: "") as NSString }
            var figs: [String] = []
            for f in found {
                figureCount += 1
                if f.layout.wide && f.layout.place == .bottom { wideBottom = true }
                if !f.layout.wide && f.layout.place == .here { here = true }
                let name = nextFigureName(f, &usedNames)
                // 2.33: with marks, a captioned figure's number is set to the one it has in the text (banners first)
                var number: Int?
                if numbered, !f.caption.trimmingCharacters(in: .whitespaces).isEmpty {
                    if f.layout.place == .banner { bannersSoFar += 1; number = bannersSoFar } else { othersSoFar += 1; number = bannerTotal + othersSoFar }
                    // 2.35.1: the number it has in print, when Preview has worked that out
                    if f.layout.place != .banner, let n = marks?.numbers[name] { number = n }
                }
                // 2.35: pinned: page=N as written, or a page Preview worked out for .previous/.next
                let asked = f.layout.place == .banner ? nil : f.layout.page
                let pinPage = asked ?? (inBody && f.layout.place != .banner ? marks?.pins[name] : nil)
                let tex = figureTeX(caption: f.caption, file: figure(f.path), path: f.path, layout: f.layout, label: name, number: number,
                                    pin: pinPage, reportPlace: marks?.places ?? false, inl: inl)
                if f.layout.place == .banner { p.banners.append(tex); continue }
                if let pg = pinPage {
                    p.pinned.append(tex)
                    p.pins.append(Pin(name: name, number: number, page: pg, wide: f.layout.wide, asked: asked != nil))
                    if asked == nil, marks != nil, inBody, f.layout.shift != 0 { pendingShifts.append((name, f.layout.shift, f.layout.wide)) }
                    continue
                }
                if marks != nil, inBody, f.layout.shift != 0 { pendingShifts.append((name, f.layout.shift, f.layout.wide)) }
                figs.append(tex)
            }
            return ((rest as String).trimmingCharacters(in: .whitespaces), figs)
        }


        var list: String?               // "itemize" or "enumerate" while in a list
        var quote = false
        var code = false
        func close() {
            if let l = list { add("\\end{\(l)}"); list = nil }
            if quote { add("\\end{quote}"); quote = false }
        }
        titleTaken = false
        sawText = false
        func settleShifts() {
            for s in pendingShifts { p.shifted.append(FigureShift(name: s.name, shift: s.shift, wide: s.wide, spot: marked.count)) }
            pendingShifts = []
        }
        for raw in lines {
            settleShifts()
            if code {
                if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") { add("\\end{verbatim}"); code = false }
                else { add(raw) }
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { close(); continue }
            if trimmed.hasPrefix("```") { close(); add("\\begin{verbatim}"); code = true; sawText = true; continue }
            if let h = match(headingLine, raw) {
                close()
                if !titleTaken && !sawText {
                    titleTaken = true
                    p.title = inl(h[2])
                    continue
                }
                if let r = role(of: h[2]) { where_ = r; continue }
                where_ = .section(0)
                let depth = h[1].count - top
                let cmd = ["section", "subsection", "subsubsection"].indices.contains(depth) ? ["section", "subsection", "subsubsection"][depth] : "paragraph"
                add("\\\(cmd){\(inl(h[2]))}")
                continue
            }
            sawText = true
            // left out for now: pictures, tables, rules
            if trimmed.hasPrefix("|") { continue }
            if trimmed.count >= 3, Set(trimmed.filter { !$0.isWhitespace }).count == 1, "-*_".contains(trimmed.first!) { close(); continue }
            if let q = match(quoteLine, raw) {
                if list != nil { add("\\end{\(list!)}"); list = nil }
                if !quote { add("\\begin{quote}"); quote = true } else { add("") }
                let pic = pictures(q[1])
                add(inl(pic.rest))
                pic.figures.forEach(add)
                continue
            }
            if let m = match(itemLine, raw) {
                if quote { add("\\end{quote}"); quote = false }
                let kind = m[1].isEmpty ? "enumerate" : "itemize"
                if list != kind {
                    if let l = list { add("\\end{\(l)}") }
                    add("\\begin{\(kind)}")
                    list = kind
                }
                let pic = pictures(m[3])
                add("\\item{} " + inl(pic.rest))
                pic.figures.forEach(add)
                continue
            }
            close()
            // one line, one paragraph (its pictures after it)
            let pic = pictures(trimmed)
            if !pic.rest.isEmpty {
                // 2.33: marked, so the typesetter reports the page it starts on
                if marks != nil, inBody {
                    marked.append(body.count)
                    add("\\leavevmode\\pdfsearchmark{\(marked.count - 1)}" + inl(pic.rest))
                } else {
                    add(inl(pic.rest))
                }
                add("")
            }
            for f in pic.figures { add(f); add("") }
        }
        if code { add("\\end{verbatim}") }
        close()
        settleShifts()
        p.paragraphs = marked.count

        func joined(_ a: [String]) -> String {
            var s = a.joined(separator: "\n")
            while s.hasSuffix("\n") { s.removeLast() }
            return s
        }
        p.abstract = joined(abstract)
        // keywords: one per comma, no stray commas at the ends
        let words = keywords.joined(separator: ", ").components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p.keywords = words.joined(separator: ", ")
        p.body = joined(body)
        p.acks = joined(acks)
        p.cites = cites
        p.figures = figureCount
        p.wideBottom = wideBottom
        p.here = here
        return p
    }

    // MARK: the template

    /// The template's preamble (everything before \begin{document}), set for an anonymous submission so it needs no
    /// author details, and the bibliography style it names.
    static func preamble(_ template: String) -> (preamble: String, bibStyle: String) {
        let ns = template as NSString
        let begin = ns.range(of: "\\begin{document}")
        var pre = begin.location == NSNotFound ? template : ns.substring(to: begin.location)
        // the \documentclass line that isn't commented out: add "anonymous"
        let dc = try! NSRegularExpression(pattern: "^([ \\t]*\\\\documentclass)(?:\\[([^\\]]*)\\])?(\\{[^}]*\\})", options: [.anchorsMatchLines])
        let pns = pre as NSString
        if let m = dc.firstMatch(in: pre, range: NSRange(location: 0, length: pns.length)) {
            let opts = m.range(at: 2).location == NSNotFound ? "" : pns.substring(with: m.range(at: 2))
            var list = opts.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !list.contains("anonymous") { list.append("anonymous") }
            let line = pns.substring(with: m.range(at: 1)) + "[" + list.joined(separator: ",") + "]" + pns.substring(with: m.range(at: 3))
            pre = pns.replacingCharacters(in: m.range, with: line)
        }
        var style = "ACM-Reference-Format"
        let bs = try! NSRegularExpression(pattern: "^[ \\t]*\\\\bibliographystyle\\{([^}]+)\\}", options: [.anchorsMatchLines])
        if let m = bs.firstMatch(in: template, range: NSRange(location: 0, length: ns.length)) {
            style = ns.substring(with: m.range(at: 1))
        }
        return (pre, style)
    }

    /// The whole .tex: the template's preamble, then the paper. `bib` is the bibliography file's name without .bib.
    static func document(paper: String, template: String, bib: String = "library", marks: Marks? = nil, figure: (String) -> String? = { $0 }) -> String {
        let t = preamble(template)
        let p = parts(paper, marks: marks, figure: figure)
        var out = t.preamble
        if !out.hasSuffix("\n") { out += "\n" }
        if marks != nil {
            // 2.33: \pdfsearchmark{k} writes "\pdfsearchblock{k}{page}" to paper.aux when its page is printed
            out += "\\makeatletter\\providecommand\\pdfsearchblock[2]{}\\def\\pdfsearchmark#1{\\protected@write\\@auxout{}{\\string\\pdfsearchblock{#1}{\\thepage}}}\\makeatother\n"
            // 2.35.2: what 2.35.1 wrote to paper.aux, read harmlessly if an old one is still there
            out += "\\providecommand\\pdfsearchfig[5]{}\\providecommand\\pdfsearchmid[2]{}\n"
            if marks?.places == true { out += figurePlacesTeX }
        }
        if p.figures > 0 {
            // pictures: graphicx (acmart has it already), and acmart's \Description for templates without it
            out += "\\usepackage{graphicx}\n\\providecommand\\Description[2][]{}\n"
        }
        // .here needs [H] (float); .wide .bottom needs stfloats (LaTeX alone puts two-column figures only at the top)
        if p.here { out += "\\usepackage{float}\n" }
        if p.wideBottom { out += "\\usepackage{stfloats}\n" }
        if !p.pinned.isEmpty { out += pinsTeX }
        if !p.banners.isEmpty {
            // acmart/nimeart have teaserfigure; elsewhere a banner is a two-column figure at the top
            out += "\\makeatletter\\@ifundefined{teaserfigure}{\\newenvironment{teaserfigure}{\\begin{figure*}[t]}{\\end{figure*}}}{}\\makeatother\n"
        }
        out += "\\begin{document}\n\n"
        out += "\\title{\(p.title.isEmpty ? "Untitled" : p.title)}\n\n"
        if !p.abstract.isEmpty { out += "\\begin{abstract}\n\(p.abstract)\n\\end{abstract}\n\n" }
        if !p.keywords.isEmpty { out += "\\keywords{\(p.keywords)}\n\n" }
        for b in p.banners { out += b + "\n\n" }
        out += "\\maketitle\n\n"
        // 2.35: pinned figures, built here and held back until their page
        for f in p.pinned { out += f + "\n\n" }
        out += p.body + "\n\n"
        if !p.acks.isEmpty { out += "\\begin{acks}\n\(p.acks)\n\\end{acks}\n\n" }
        if p.cites { out += "\\bibliographystyle{\(t.bibStyle)}\n\\bibliography{\(bib)}\n\n" }
        out += "\\end{document}\n"
        return out
    }

    // MARK: pictures

    /// ![caption](path), ![caption](<path with spaces>), ![caption](path "title"), and Obsidian's ![[file]],
    /// each with its settings after it if it has any: {.wide .bottom width=70%}.
    private static let pictureRe = try! NSRegularExpression(
        pattern: "(?:!\\[((?:[^\\[\\]\\n]|\\[[^\\[\\]\\n]*\\])*)\\]\\((?:<([^>\\n]+)>|([^()\\s]+))(?:\\s+\"[^\"\\n]*\")?\\)|!\\[\\[([^\\[\\]|\\n]+)(?:\\|[^\\]\\n]*)?\\]\\])(?:[ \\t]*(\\{[^{}\\n]*\\}))?")

    /// Where a figure goes and how wide it is, from the settings in braces after the picture:
    /// .wide (across both columns), .top .bottom .here .page (where on the page), width=70% (of the column,
    /// or of the page when wide). With no settings, LaTeX places it, a column wide.
    struct Layout: Equatable {
        /// .banner: the template's teaser figure, across the top of page 1 under the title (before \\maketitle).
        enum Place: String, CaseIterable { case auto = "", top, bottom, here, page, banner }
        var wide = false
        var place: Place = .auto
        var width: Int?                 // percent, 1–100
        /// 2.33: {.previous} -1, {.next} +1: a page earlier or later than LaTeX would put it (the line stays where it is)
        var shift = 0
        /// 2.35: {page=4}: printed on page 4, whatever else moves (pinned); at the top unless .bottom. {.right}: in the
        /// right-hand column of that page (a one-column figure; the left is the default). A page wins over .previous/.next.
        var page: Int?
        var right = false
        /// Pinned to a page: page=N on anything but a banner
        var pinned: Bool { page != nil && place != .banner }
        var others: [String] = []       // kept as they are: Pandoc's #fig:id and key=value settings
        var unknown: [String] = []      // words PDF Search doesn't know (orange in the editor); kept too

        init() {}

        /// From "{.wide .bottom width=70%}" (the braces are optional; commas between settings are fine).
        init(settings: String) {
            var t = settings.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("{") { t.removeFirst() }
            if t.hasSuffix("}") { t.removeLast() }
            let words = t.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init)
            for w in words {
                let low = w.lowercased()
                let name = low.hasPrefix(".") ? String(low.dropFirst()) : low
                if ["wide", "full", "span"].contains(name) { wide = true; continue }
                if ["column", "narrow"].contains(name) { wide = false; continue }
                if let p = Place(rawValue: name), p != .auto { place = p; continue }
                if name == "teaser" { place = .banner; continue }
                if ["next", "later"].contains(name) { shift = 1; continue }
                if ["previous", "prev", "earlier"].contains(name) { shift = -1; continue }
                // 2.35: page=4 (also page:4), .right, .left
                if name.hasPrefix("page=") || name.hasPrefix("page:") {
                    if let n = Int(name.dropFirst(5)), (1...999).contains(n) { page = n } else { unknown.append(w) }
                    continue
                }
                if name == "right" { right = true; continue }
                if name == "left" { right = false; continue }
                if name.hasPrefix("width=") {
                    if let n = Layout.percent(String(name.dropFirst(6))) { width = n } else { unknown.append(w) }
                    continue
                }
                if w.hasPrefix("#") || (w.contains("=") && !w.hasPrefix(".")) { others.append(w); continue }
                unknown.append(w)
            }
            if place == .banner { wide = true }     // a banner is always across the page
        }

        /// "70%", "70" or "0.7" as 70; nil if it isn't a sensible width.
        static func percent(_ s: String) -> Int? {
            var v = s.trimmingCharacters(in: .whitespaces)
            var pct = false
            if v.hasSuffix("%") { v.removeLast(); pct = true }
            guard let d = Double(v), d > 0 else { return nil }
            let n = (!pct && d <= 1) ? d * 100 : d
            guard n <= 100 else { return nil }
            return max(1, Int(n.rounded()))
        }

        /// The settings as written after the picture, "{.wide .bottom width=70%}", or "" when there are none.
        var settings: String {
            var w: [String] = []
            if wide && place != .banner { w.append(".wide") }
            if place != .auto { w.append("." + place.rawValue) }
            if let n = page { w.append("page=\(n)") }
            if right { w.append(".right") }
            if shift > 0 { w.append(".next") } else if shift < 0 { w.append(".previous") }
            if let n = width { w.append("width=\(n)%") }
            w += others + unknown
            return w.isEmpty ? "" : "{" + w.joined(separator: " ") + "}"
        }

        /// LaTeX's placement for it. A wide figure can't go "here": it goes at the top of a page instead.
        var placement: String {
            switch place {
            case .auto: return wide ? "tp" : "tbp"
            case .top: return "!t"
            case .bottom: return "!b"
            case .here: return wide ? "!t" : "H"
            case .page: return "p"
            case .banner: return ""     // not a float: the template puts it under the title
            }
        }

        /// In plain words, for the editor: "Both columns, at the bottom of a page, 70% wide".
        var summary: String {
            if place == .banner {
                return "A banner across the top of page 1, under the title" + (width.map { ", \($0)% wide" } ?? "")
            }
            var s = wide ? "Both columns" : "One column"
            // 2.35: pinned to a page
            if let n = page {
                s += (!wide && right ? ", in the right-hand column" : "") + (place == .bottom ? ", at the bottom of page \(n)" : ", at the top of page \(n)")
                if let w = width { s += ", \(w)% wide" }
                return s
            }
            switch place {
            case .auto: s += ", placed by LaTeX"
            case .top: s += ", at the top of a page"
            case .bottom: s += ", at the bottom of a page"
            case .here: s += wide ? ", at the top of a page (a figure across both columns can't go mid-page)" : ", right here in the text"
            case .page: s += ", on a page of its own"
            case .banner: break
            }
            if shift > 0 { s += ", a page later than LaTeX would put it" } else if shift < 0 { s += ", a page earlier than LaTeX would put it" }
            if let n = width { s += ", \(n)% wide" }
            return s
        }
    }

    struct Picture: Equatable {
        let range: NSRange          // the whole picture, its settings included
        let caption: String
        let path: String
        var captionRange = NSRange(location: NSNotFound, length: 0)
        var pathRange = NSRange(location: NSNotFound, length: 0)
        var settingsRange = NSRange(location: NSNotFound, length: 0)    // "{…}", if it has settings
        var bodyEnd = 0             // where the picture ends and any settings begin
        var layout = Layout()
    }

    /// The pictures in a line (or a whole text), in order.
    static func pictures(in line: String) -> [Picture] {
        let ns = line as NSString
        return pictureRe.matches(in: line, range: NSRange(location: 0, length: ns.length)).map { m in
            func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
            let wiki = g(4)
            var path = wiki.isEmpty ? (g(2).isEmpty ? g(3) : g(2)) : wiki.trimmingCharacters(in: .whitespaces)
            path = path.removingPercentEncoding ?? path
            var p = Picture(range: m.range, caption: wiki.isEmpty ? g(1) : "", path: path)
            p.captionRange = wiki.isEmpty ? m.range(at: 1) : NSRange(location: NSNotFound, length: 0)
            p.pathRange = [4, 2, 3].map { m.range(at: $0) }.first { $0.location != NSNotFound } ?? p.pathRange
            p.settingsRange = m.range(at: 5)
            if p.settingsRange.location != NSNotFound {
                p.layout = Layout(settings: g(5))
                // the end of "…)" or "…]]": the settings and any space before them come after it
                var end = p.settingsRange.location
                while end > m.range.location, [32, 9].contains(ns.character(at: end - 1)) { end -= 1 }
                p.bodyEnd = end
            } else {
                p.bodyEnd = NSMaxRange(m.range)
            }
            return p
        }
    }

    /// A picture's settings changed (right-click ▸ Both Columns, Bottom of Page …): what to replace in `text`, and with what.
    /// Ranges are `text`'s, which must be the text the picture was found in.
    static func relayout(_ p: Picture, _ change: (inout Layout) -> Void) -> (range: NSRange, with: String) {
        var l = p.layout
        change(&l)
        let s = l.settings
        if p.settingsRange.location != NSNotFound {
            let r = NSRange(location: p.bodyEnd, length: NSMaxRange(p.settingsRange) - p.bodyEnd)
            return (r, s)
        }
        return (NSRange(location: p.bodyEnd, length: 0), s)
    }

    // MARK: a page earlier or later (2.33): {.previous} {.next}

    /// What the typesetter wrote in paper.aux: the page each marked paragraph starts on, and each captioned
    /// figure's number and page (from its \label).
    struct PageReport: Equatable {
        struct Figure: Equatable { let number: String; let page: Int }
        var paragraphs: [Int: Int] = [:]
        var figures: [String: Figure] = [:]
        /// 2.35.1: where each figure printed: its page, the position of its top left corner (sp from the page's bottom
        /// left) and whether it's across both columns; `midX`/`midY`: the middle of the text block and of the page
        struct Place: Equatable { let page: Int; let x: Int; let y: Int; let wide: Bool }
        var places: [String: Place] = [:]
        var midX = 0, midY = 0
    }

    private static let blockAux = try! NSRegularExpression(pattern: "\\\\pdfsearchblock\\{(\\d+)\\}\\{(\\d+)\\}")
    private static let labelAux = try! NSRegularExpression(pattern: "\\\\newlabel\\{fig:([^{}]+)\\}\\{\\{([^{}]*)\\}\\{(\\d+)\\}")

    private static let placeAux = try! NSRegularExpression(pattern: "\\\\pdfsearchfig\\{([^{}]+)\\}\\{([wc])\\}\\{(\\d+)\\}\\{(-?\\d+)\\}\\{(-?\\d+)\\}")
    private static let midAux = try! NSRegularExpression(pattern: "\\\\pdfsearchmid\\{(-?\\d+)\\}\\{(-?\\d+)\\}")

    static func pageReport(aux: String) -> PageReport {
        var r = PageReport()
        let ns = aux as NSString
        let full = NSRange(location: 0, length: ns.length)
        // 2.35.1: where figures printed
        for m in placeAux.matches(in: aux, range: full) {
            if let pg = Int(ns.substring(with: m.range(at: 3))), let x = Int(ns.substring(with: m.range(at: 4))), let y = Int(ns.substring(with: m.range(at: 5))) {
                r.places[ns.substring(with: m.range(at: 1))] = .init(page: pg, x: x, y: y, wide: ns.substring(with: m.range(at: 2)) == "w")
            }
        }
        if let m = midAux.firstMatch(in: aux, range: full) {
            r.midX = Int(ns.substring(with: m.range(at: 1))) ?? 0
            r.midY = Int(ns.substring(with: m.range(at: 2))) ?? 0
        }
        for m in blockAux.matches(in: aux, range: full) {
            if let k = Int(ns.substring(with: m.range(at: 1))), let pg = Int(ns.substring(with: m.range(at: 2))), r.paragraphs[k] == nil { r.paragraphs[k] = pg }
        }
        for m in labelAux.matches(in: aux, range: full) {
            if let pg = Int(ns.substring(with: m.range(at: 3))) {
                r.figures[ns.substring(with: m.range(at: 1))] = .init(number: ns.substring(with: m.range(at: 2)), page: pg)
            }
        }
        return r
    }

    /// 2.35: the page to pin each {.previous} or {.next} figure to: a page before or after the one the first typesetting
    /// put it on (each pinned there, so moving one doesn't push the others about). Notes, in plain words, for those that can't move.
    static func moves(_ shifts: [FigureShift], report: PageReport) -> (moves: [String: Int], notes: [String]) {
        var out: [String: Int] = [:], notes: [String] = []
        for s in shifts {
            guard let f = report.figures[s.name] else {
                notes.append("“\(s.name)” needs a caption to be moved a page")
                continue
            }
            let target = f.page + s.shift
            if target < 1 { notes.append("Figure \(f.number) is already on page 1"); continue }
            if s.wide && target < 2 { notes.append("Figure \(f.number) is across both columns, so it can't go on page 1 (use Banner on Page 1)"); continue }
            out[s.name] = target
        }
        return (out, notes)
    }

    // MARK: figures numbered in the order they print (2.35.1)

    /// With marks, each captioned figure (not a banner) starts with \pdfsearchwhere{name}{w or c}, which writes
    /// \pdfsearchfig{name}{w|c}{page}{x}{y} to paper.pos (its own file, never paper.aux, so nothing in it can stop the
    /// next typesetting) when its page is printed (x, y: where its top left corner is, from \pdfsavepos; 0 where the
    /// typesetter has no such thing); \pdfsearchmid gives the middle of the text block across and of the page up and down.
    static let figurePlacesTeX = #"""
\makeatletter
\newwrite\pdfs@pos
\immediate\openout\pdfs@pos=\jobname.pos
\ifdefined\pdfsavepos\else\ifdefined\savepos\let\pdfsavepos\savepos\fi\fi
\ifdefined\pdflastxpos\def\pdfs@x{\the\pdflastxpos}\else\ifdefined\lastxpos\def\pdfs@x{\the\lastxpos}\else\def\pdfs@x{0}\fi\fi
\ifdefined\pdflastypos\def\pdfs@y{\the\pdflastypos}\else\ifdefined\lastypos\def\pdfs@y{\the\lastypos}\else\def\pdfs@y{0}\fi\fi
\ifdefined\pdfsavepos\let\pdfs@savepos\pdfsavepos\else\let\pdfs@savepos\relax\fi
\def\pdfsearchwhere#1#2{\pdfs@savepos\protected@write\pdfs@pos{}{\string\pdfsearchfig{#1}{#2}{\thepage}{\noexpand\pdfs@x}{\noexpand\pdfs@y}}}
\AtBeginDocument{\immediate\write\pdfs@pos{\string\pdfsearchmid{\number\dimexpr 1in+\hoffset+\oddsidemargin+0.5\textwidth\relax}{\number\dimexpr 0.5\paperheight\relax}}}
\makeatother

"""#

    /// Each figure's number in reading order: page by page; on a page, figures across both columns at the top first,
    /// then the left column, then the right column (each from the top down), then figures across both columns at
    /// the bottom. Banners keep 1…`banners`. Empty if the typesetter didn't say where figures went.
    static func printNumbers(_ r: PageReport, banners: Int) -> [String: Int] {
        guard !r.places.isEmpty else { return [:] }
        // 2.35.2: a typesetter that can't say where on the page: page by page, and as numbered now within a page
        let located = r.places.values.contains(where: { $0.x != 0 || $0.y != 0 })
        func group(_ p: PageReport.Place) -> Int {
            if p.wide { return p.y > r.midY ? 0 : 3 }
            return p.x > r.midX ? 2 : 1
        }
        func now(_ k: String) -> Int { r.figures[k].flatMap { Int($0.number) } ?? Int.max }
        let order = r.places.sorted { a, b in
            let (p, q) = (a.value, b.value)
            if p.page != q.page { return p.page < q.page }
            if !located { return now(a.key) != now(b.key) ? now(a.key) < now(b.key) : a.key < b.key }
            if group(p) != group(q) { return group(p) < group(q) }
            if p.y != q.y { return p.y > q.y }
            return a.key < b.key
        }
        var out: [String: Int] = [:]
        for (k, e) in order.enumerated() { out[e.key] = banners + k + 1 }
        return out
    }

    /// The numbers figures printed with (from their labels), for the figures in `numbers`.
    static func numbersPrinted(_ r: PageReport) -> [String: Int] {
        var out: [String: Int] = [:]
        for (name, f) in r.figures { if let n = Int(f.number) { out[name] = n } }
        return out
    }

    // MARK: pinned figures (2.35): {page=N}

    /// The LaTeX for pinned figures, added to the preamble when a paper has any. A `pdfsearchpinned` figure is built where
    /// it's written (right after \maketitle) but held back: when page N−1 has gone out, it's put at the front of LaTeX's
    /// list of waiting figures, so it's the first thing LaTeX tries on page N (its left column; a wide one across the top or,
    /// with stfloats, the bottom). With .right it's put in when the left column of page N is done. One wanted on page 1's
    /// left column is an ordinary float there. Any still held at the end (a page the paper doesn't reach) go in at the end.
    /// Writes \pdfsearchpin{name}{page}{column} to paper.aux. Needs LaTeX from 2020 or later (\AddToHook).
    static let pinsTeX = #"""
\makeatletter
\providecommand\pdfsearchpin[3]{}%
\gdef\pdfs@held{}%
\newif\ifpdfs@wide
\newenvironment{pdfsearchpinned}[4]{%
  \gdef\pdfs@argpage{#1}\gdef\pdfs@argcol{#3}%
  \protected@write\@auxout{}{\string\pdfsearchpin{#4}{#1}{#3}}%
  \def\reserved@a{#3}\def\reserved@b{wide}%
  \ifx\reserved@a\reserved@b \pdfs@widetrue \else \pdfs@widefalse \fi
  \ifpdfs@wide \if@twocolumn \@dblfloat{figure}[!#2]\else \@float{figure}[!#2]\fi
  \else \@float{figure}[!#2]\fi
}{%
  \ifpdfs@wide
    \if@twocolumn \@endfloatbox \global\dp\@currbox1sp \pdfs@hold \else \end@float \fi
  \else
    \def\reserved@a{left}\edef\reserved@b{\pdfs@argcol}%
    \def\reserved@c{0}%
    \ifnum\pdfs@argpage<2 \ifx\reserved@a\reserved@b \def\reserved@c{1}\fi\fi
    \ifnum\reserved@c=1 \end@float \else \@endfloatbox \pdfs@hold \fi
  \fi
}
\def\pdfs@hold{\xdef\pdfs@held{\unexpanded\expandafter{\pdfs@held}\noexpand\pdfs@item{\pdfs@argpage}{\pdfs@argcol}{\@currbox}}}
\def\pdfs@release#1#2{%
  \begingroup
    \gdef\pdfs@keep{}\gdef\pdfs@go{}%
    \def\pdfs@item##1##2##3{%
      \@tempswafalse
      \def\reserved@a{#2}\def\reserved@b{all}%
      \ifx\reserved@a\reserved@b \@tempswatrue
      \else\ifnum##1=#1\relax \@for\reserved@c:=#2\do{\def\reserved@b{##2}\ifx\reserved@c\reserved@b \global\@tempswatrue\fi}\fi\fi
      \if@tempswa \xdef\pdfs@go{\unexpanded\expandafter{\pdfs@go}\noexpand\@elt\noexpand##3}%
      \else \xdef\pdfs@keep{\unexpanded\expandafter{\pdfs@keep}\noexpand\pdfs@item{##1}{##2}{\noexpand##3}}\fi}%
    \pdfs@held
    \global\let\pdfs@held\pdfs@keep
    \xdef\@deferlist{\unexpanded\expandafter{\pdfs@go}\unexpanded\expandafter{\@deferlist}}%
  \endgroup}
\AddToHook{shipout/after}{\pdfs@release{\the\numexpr\ReadonlyShipoutCounter+1\relax}{left,wide}}
\let\pdfs@outputdblcol\@outputdblcol
\def\@outputdblcol{\if@firstcolumn \pdfs@release{\the\c@page}{right}\fi \pdfs@outputdblcol}
\AddToHook{enddocument}{\pdfs@release{0}{all}}
\makeatother

"""#

    /// Where the typesetter put each pinned figure, against what was asked: notes in plain words for those not where
    /// they were asked to be. `pages`: how many pages the paper came to.
    static func pinNotes(_ pins: [Pin], report: PageReport, pages: Int) -> [String] {
        var notes: [String] = []
        for p in pins {
            let what = p.number.map { "Figure \($0)" } ?? "“\(p.name)”"
            guard let f = report.figures[p.name] else {
                if p.asked && p.number == nil { notes.append("\(what) has no caption, so PDF Search can't see where it went") }
                continue
            }
            if f.page == p.page { continue }
            if p.wide && p.page == 1 {
                notes.append("\(what) is across both columns, so it can't go on page 1 (use Banner on Page 1): it's on page \(f.page)")
            } else if pages > 0 && p.page > pages {
                notes.append("\(what) is pinned to page \(p.page), but the paper has \(pages) pages: it's at the end, on page \(f.page)")
            } else if p.asked {
                notes.append("\(what) is pinned to page \(p.page) but is on page \(f.page): there wasn't room for it there")
            } else {
                notes.append("\(what) couldn't move to page \(p.page) (no room there): it's on page \(f.page)")
            }
        }
        return notes
    }

    // MARK: figure references (2.32): @fig:name in the text prints "Figure 6", numbered by LaTeX

    /// A figure's name for references: its own label if it has one ({#fig:name}), else its file's name
    /// ("Figures/Course Datasheet.jpg" → "course-datasheet"). Always lowercase.
    static func figureName(_ p: Picture) -> String {
        if let l = p.layout.others.first(where: { $0.lowercased().hasPrefix("#fig:") }) {
            let n = cleanFigureName(String(l.dropFirst(5)))
            if !n.isEmpty { return n }
        }
        let n = cleanFigureName(((p.path as NSString).lastPathComponent as NSString).deletingPathExtension)
        return n.isEmpty ? "figure" : n
    }

    /// Lowercase; letters, digits, _ . and - kept, anything else a dash; no doubled dashes; a letter, digit or _ at each end.
    static func cleanFigureName(_ s: String) -> String {
        var out = ""
        for ch in s.lowercased() {
            let keep = ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "-"
            let c: Character = keep ? ch : "-"
            if c == "-" && out.hasSuffix("-") { continue }
            out.append(c)
        }
        while let f = out.first, f == "-" || f == "." { out.removeFirst() }
        while let l = out.last, l == "-" || l == "." { out.removeLast() }
        return out
    }

    /// The name for the next picture in the paper: a name already used gets -2, -3 … (in the order they're written).
    static func nextFigureName(_ p: Picture, _ used: inout [String: Int]) -> String {
        let n = figureName(p)
        used[n, default: 0] += 1
        return used[n]! == 1 ? n : n + "-\(used[n]!)"
    }

    /// One figure of a paper: its name for @fig:, its number as Preview prints it, its caption and file,
    /// and where its picture is in the paper's text.
    struct FigureEntry: Equatable {
        let name: String
        let number: Int
        let caption: String
        let path: String
        let range: NSRange
    }

    /// The paper's figures in the order LaTeX numbers them: banners first (the template sets them under the title),
    /// then the rest as written. Pictures inside <!-- comments --> aren't figures.
    /// 2.35.1: `printed` (name → number, from Preview) gives the numbers figures print with, used when it covers
    /// exactly the paper's figures other than banners (so a stale one, from before a figure was added, isn't mixed in).
    static func figureList(_ paper: String, printed: [String: Int] = [:]) -> [FigureEntry] {
        let full = NSRange(location: 0, length: (paper as NSString).length)
        let hidden = comment.matches(in: paper, range: full).map { $0.range }
        let found = pictures(in: paper).filter { p in !hidden.contains { NSLocationInRange(p.range.location, $0) } }
        var used: [String: Int] = [:]
        let names = found.map { nextFigureName($0, &used) }
        let order = found.indices.filter { found[$0].layout.place == .banner } + found.indices.filter { found[$0].layout.place != .banner }
        let list = order.enumerated().map { k, i in
            FigureEntry(name: names[i], number: k + 1, caption: found[i].caption, path: found[i].path, range: found[i].range)
        }
        let others = Set(found.indices.filter { found[$0].layout.place != .banner }.map { names[$0] })
        let banners = Set(found.indices.filter { found[$0].layout.place == .banner }.map { names[$0] })
        guard !printed.isEmpty, Set(printed.keys).subtracting(banners) == others else { return list }
        return list.map { e in
            guard let n = printed[e.name] else { return e }
            return FigureEntry(name: e.name, number: n, caption: e.caption, path: e.path, range: e.range)
        }.sorted { $0.number < $1.number }
    }

    /// "@fig:name" in the text (also @Fig:), as Pandoc's crossref writes it; group 1 is the name.
    static let figureRef = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}_@.])@[Ff]ig:([\\p{L}\\p{N}_](?:[\\p{L}\\p{N}_.:-]*[\\p{L}\\p{N}_])?)")
    /// several in brackets: [@fig:a; @fig:b]
    private static let figureGroup = try! NSRegularExpression(
        pattern: "\\[\\s*@[Ff]ig:[\\p{L}\\p{N}_](?:[\\p{L}\\p{N}_.:-]*[\\p{L}\\p{N}_])?(?:\\s*[;,]\\s*@[Ff]ig:[\\p{L}\\p{N}_](?:[\\p{L}\\p{N}_.:-]*[\\p{L}\\p{N}_])?)*\\s*\\]")

    /// "Figure~\ref{fig:a}", "Figures~\ref{fig:a} and~\ref{fig:b}", "Figures~\ref{fig:a}, \ref{fig:b} and~\ref{fig:c}".
    static func figureRefsTeX(_ names: [String]) -> String {
        let refs = names.map { "\\ref{fig:\($0.lowercased())}" }
        guard refs.count > 1 else { return "Figure~" + (refs.first ?? "") }
        return "Figures~" + refs.dropLast().joined(separator: ", ") + " and~" + refs.last!
    }

    /// A picture as a figure: a column wide (the page's width with .wide; never taller than 40% of the page),
    /// its caption under it, placed as its settings say. `file` is the name LaTeX finds it by; nil when the picture's
    /// file isn't there.
    /// 2.35: `pin`: the page it's pinned to; it's then a `pdfsearchpinned` (see `pinsTeX`), held back until that page.
    private static func figureTeX(caption: String, file: String?, path: String, layout: Layout, label: String = "", number: Int? = nil,
                                  pin: Int? = nil, reportPlace: Bool = false, inl: (String) -> String) -> String {
        let banner = layout.place == .banner
        let pinned = pin != nil && !banner
        let env = pinned ? "pdfsearchpinned" : banner ? "teaserfigure" : layout.wide ? "figure*" : "figure"
        let across = layout.wide ? "\\textwidth" : "\\columnwidth"
        let width = layout.width.map { $0 == 100 ? across : String(format: "%.2f", Double($0) / 100) + across } ?? across
        var out: String
        if let pg = pin, pinned {
            // {page}{t or b}{left, right or wide}{name}
            let column = layout.wide ? "wide" : layout.right ? "right" : "left"
            out = "\\begin{pdfsearchpinned}{\(pg)}{\(layout.place == .bottom ? "b" : "t")}{\(column)}{\(label.isEmpty ? "figure" : label)}\n\\centering\n"
        } else {
            out = "\\begin{\(env)}" + (banner ? "" : "[\(layout.placement)]") + "\n\\centering\n"
        }
        // 2.35.1: with marks, where it prints (page, and its place on the page) goes to paper.aux, so it can be numbered in print order
        if reportPlace, !banner, !label.isEmpty, !caption.trimmingCharacters(in: .whitespaces).isEmpty {
            out += "\\pdfsearchwhere{\(label)}{\(layout.wide ? "w" : "c")}\n"
        }
        if let f = file {
            out += "\\includegraphics[width=\(width),height=0.4\\textheight,keepaspectratio]{\(f)}\n"
        } else {
            out += "\\fbox{\\parbox{0.9\(across)}{\\centering\\vspace{2em}Picture not found: \\texttt{\(escape(path))}\\vspace{2em}}}\n"
        }
        let cap = caption.trimmingCharacters(in: .whitespaces)
        // 2.32: \label after the caption, so @fig:name (\ref) prints this figure's number; a figure with no caption has no number
        // 2.33: with marks, the number it has in the text (\caption adds one), so a figure moved a page keeps its number
        if !cap.isEmpty { out += (number.map { "\\setcounter{figure}{\($0 - 1)}" } ?? "") + "\\caption{\(inl(cap))}" + (label.isEmpty ? "" : "\\label{fig:\(label)}") + "\n" }
        // for screen readers (ACM asks for it): the caption as plain words
        var plain = bracket.stringByReplacingMatches(in: cap, range: NSRange(location: 0, length: (cap as NSString).length), withTemplate: "")
        plain = plain.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
        out += "\\Description{\(escape(plain.isEmpty ? "A figure." : plain))}\n"
        out += "\\end{\(env)}"
        return out
    }

    // MARK: within a line

    private static let citeKey = "[\\p{L}\\p{N}_](?:[\\p{L}\\p{N}_:.#$%&+?<>~/-]*[\\p{L}\\p{N}_])?"
    private static let bracket = try! NSRegularExpression(pattern: "\\[\\[@(" + citeKey + ")[^\\]\\n]*\\]\\]|(?<!\\[)\\[([^\\[\\]\\n]*@[^\\[\\]\\n]*)\\](?![\\](])")
    private static let bare = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_@.])-?@(" + citeKey + ")")
    private static let keyInBracket = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_@.])-?@(" + citeKey + ")")
    private static let linkRe = try! NSRegularExpression(pattern: "(?<!!)\\[([^\\[\\]\\n]+)\\]\\(([^()\\s]+)\\)")
    private static let urlRe = try! NSRegularExpression(pattern: "<(https?://[^>\\s]+)>|(?<![\\w/])(https?://[^\\s<>\\]\\)]*[^\\s<>\\]\\).,;:!?\"'”’])")
    private static let codeRe = try! NSRegularExpression(pattern: "`([^`\\n]+)`")
    private static let boldStar = try! NSRegularExpression(pattern: "(?<!\\*)\\*\\*(?![\\s*])(.+?)(?<![\\s*])\\*\\*(?!\\*)")
    private static let boldLine = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])__(?![\\s_])(.+?)(?<![\\s_])__(?![\\p{L}\\p{N}_])")
    private static let italicStar = try! NSRegularExpression(pattern: "(?<!\\*)\\*(?![\\s*])(.+?)(?<![\\s*])\\*(?!\\*)")
    private static let italicLine = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])_(?![\\s_])(.+?)(?<![\\s_])_(?![\\p{L}\\p{N}_])")
    private static let locator = try! NSRegularExpression(pattern: "^(?:pp?\\.|pages?|pg\\.?)\\s*(.+)$", options: [.caseInsensitive])

    // stand-ins while a line is worked on: kept pieces, and emphasis marks
    private static let markOpen = "\u{E000}", markShut = "\u{E001}"
    private static let bOpen = "\u{E010}", bShut = "\u{E011}", iOpen = "\u{E012}", iShut = "\u{E013}"
    private static let backslashStar = "\u{E020}", backslashUnder = "\u{E021}"

    /// LaTeX's special characters, written so they print as themselves.
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 8)
        for c in s {
            switch c {
            case "\\": out += "\\textbackslash{}"
            case "{": out += "\\{"
            case "}": out += "\\}"
            case "$": out += "\\$"
            case "&": out += "\\&"
            case "%": out += "\\%"
            case "#": out += "\\#"
            case "_": out += "\\_"
            case "~": out += "\\textasciitilde{}"
            case "^": out += "\\textasciicircum{}"
            case "\t": out += " "
            default: out.append(c)
            }
        }
        return out
    }

    /// A citation's bracket ("see @a, p. 4; @b") as natbib: \citep[see][p.~4]{a}\citep{b}, or \citep{a,b} when plain.
    private static func citation(_ inside: String) -> String {
        let parts = inside.components(separatedBy: ";")
        var plain: [String] = []
        var out: [String] = []
        func flush() { if !plain.isEmpty { out.append("\\citep{\(plain.joined(separator: ","))}"); plain = [] } }
        for part in parts {
            let ns = part as NSString
            guard let m = keyInBracket.firstMatch(in: part, range: NSRange(location: 0, length: ns.length)) else {
                let t = part.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { flush(); out.append(escape(t)) }
                continue
            }
            let key = ns.substring(with: m.range(at: 1))
            let pre = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
            var post = ns.substring(from: NSMaxRange(m.range)).trimmingCharacters(in: .whitespaces)
            while post.hasPrefix(",") { post = String(post.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if pre.isEmpty && post.isEmpty { plain.append(key); continue }
            flush()
            var postTeX = escape(post)
            if let l = match(locator, post) {
                let what = post.lowercased().hasPrefix("pp") || post.lowercased().hasPrefix("pages") ? "pp." : "p."
                postTeX = what + "~" + escape(l[1])
            }
            out.append(pre.isEmpty ? "\\citep[\(postTeX)]{\(key)}" : "\\citep[\(escape(pre))][\(postTeX)]{\(key)}")
        }
        flush()
        return out.joined(separator: "; ")
    }

    /// One line of Markdown as LaTeX, and whether it cites anything.
    static func inline(_ line: String) -> (tex: String, cites: Bool) {
        var kept: [String] = []
        var cites = false
        func keep(_ tex: String) -> String { kept.append(tex); return markOpen + String(kept.count - 1) + markShut }
        func replace(_ re: NSRegularExpression, in s: String, _ make: ([String]) -> String) -> String {
            let ns = s as NSString
            var out = ""
            var at = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
                let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
                out += make(groups)
                at = NSMaxRange(m.range)
            }
            return out + ns.substring(from: at)
        }
        var s = line.replacingOccurrences(of: "\\*", with: backslashStar).replacingOccurrences(of: "\\_", with: backslashUnder)
        // footnotes: ^[ … ] (brackets inside are allowed)
        while let r = s.range(of: "^[") {
            var depth = 0
            var end: String.Index?
            var i = s.index(r.lowerBound, offsetBy: 1)
            while i < s.endIndex {
                if s[i] == "[" { depth += 1 } else if s[i] == "]" { depth -= 1; if depth == 0 { end = i; break } }
                i = s.index(after: i)
            }
            guard let e = end else { break }
            let inner = String(s[s.index(r.lowerBound, offsetBy: 2)..<e])
            let f = inline(inner)
            if f.cites { cites = true }
            s.replaceSubrange(r.lowerBound...e, with: keep("\\footnote{\(f.tex)}"))
        }
        s = replace(codeRe, in: s) { g in keep("\\texttt{\(escape(g[1]))}") }
        // 2.32: @fig:name → Figure~\ref{fig:name}; [@fig:a; @fig:b] → Figures~\ref{…} and~\ref{…}
        s = replace(figureGroup, in: s) { g in
            let ns = g[0] as NSString
            let names = figureRef.matches(in: g[0], range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
            return keep(figureRefsTeX(names))
        }
        s = replace(figureRef, in: s) { g in keep(figureRefsTeX([g[1]])) }
        s = replace(bracket, in: s) { g in
            let c = g[1].isEmpty ? citation(g[2]) : "\\citep{\(g[1])}"
            if c.contains("\\cite") { cites = true }
            return keep(c)
        }
        s = replace(linkRe, in: s) { g in keep("\\href{\(urlEscape(g[2]))}{\(inline(g[1]).tex)}") }
        s = replace(urlRe, in: s) { g in keep("\\url{\(urlEscape(g[1].isEmpty ? g[2] : g[1]))}") }
        s = replace(bare, in: s) { g in cites = true; return keep("\\citet{\(g[1])}") }
        s = curly(s)
        for re in [boldStar, boldLine] { s = replace(re, in: s) { g in bOpen + g[1] + bShut } }
        for re in [italicStar, italicLine] { s = replace(re, in: s) { g in iOpen + g[1] + iShut } }
        s = escape(s)
        s = s.replacingOccurrences(of: bOpen, with: "\\textbf{").replacingOccurrences(of: bShut, with: "}")
            .replacingOccurrences(of: iOpen, with: "\\emph{").replacingOccurrences(of: iShut, with: "}")
            .replacingOccurrences(of: backslashStar, with: "*").replacingOccurrences(of: backslashUnder, with: "\\_")
        return (restore(s, kept), cites)
    }

    /// Straight quotation marks made curly, as the editor does when typing (an opening one at the start or after
    /// a space, bracket or dash; a closing one or an apostrophe elsewhere), so LaTeX doesn't print ” for both.
    private static func curly(_ text: String) -> String {
        var out = ""
        var prev: Character?
        for c in text {
            var d = c
            if c == "\"" || c == "'" {
                let opening = prev.map { $0.isWhitespace || "([{<—–/“‘".contains($0) } ?? true
                d = c == "\"" ? (opening ? "“" : "”") : (opening ? "‘" : "’")
            }
            out.append(d)
            prev = d
        }
        return out
    }

    /// Kept pieces put back in place of their stand-ins (inside one another too).
    private static func restore(_ s: String, _ kept: [String]) -> String {
        var s = s
        var guardrail = 0
        while s.contains(markOpen), guardrail < 20 {
            guardrail += 1
            for (i, k) in kept.enumerated().reversed() { s = s.replacingOccurrences(of: markOpen + String(i) + markShut, with: k) }
        }
        return s
    }

    /// A web address inside \url or \href: only % # and \ need care there.
    private static func urlEscape(_ u: String) -> String {
        u.replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "#", with: "\\#")
    }
}


// MARK: - Figures: each paper is a folder with a Figures folder in it (Writing ▸ Figures, beside References)

extension Writing {
    /// Is the note a paper in its own folder (Writing/<title>/<title>.md)?
    static func isPaperFolder(_ path: String) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        return (dir as NSString).lastPathComponent == title(of: path)
            && (dir as NSString).standardizingPath != (shared.folder as NSString).standardizingPath
    }

    /// The open paper's Figures folder; nil if no paper is open or it isn't in its own folder.
    var figuresFolder: String? {
        guard let p = current, Writing.isPaperFolder(p) else { return nil }
        return (p as NSString).deletingLastPathComponent + "/Figures"
    }

    /// 2.29: a message in Writing's status line, from the editor.
    func say(_ message: String) { status = message }

    /// 2.32: the open paper's figures, numbered as Preview numbers them (for @fig: references).
    var figureList: [PaperTeX.FigureEntry] {
        // 2.35.1: with the numbers the figures print with, once Preview has typeset this paper
        let pv = PaperPreview.shared
        let printed = pv.pdfPath == current ? pv.printed : [:]
        if figureCache.text != paperText || figureCache.printed != printed {
            figureCache = (paperText, printed, PaperTeX.figureList(paperText, printed: printed))
        }
        return figureCache.list
    }

    /// 2.32: typing @fig: lists the paper's figures ("Figure 6  The course datasheet …"), filtered by what follows.
    func figureChoices(_ typed: String) -> [(key: String, label: String)] {
        let q = typed.lowercased()
        return figureList.filter { q.isEmpty || $0.name.contains(q) || $0.caption.lowercased().contains(q) }.map { f in
            var cap = f.caption.trimmingCharacters(in: .whitespaces)
            if cap.count > 90 { cap = String(cap.prefix(90)) + "…" }
            return (key: "fig:" + f.name, label: "Figure \(f.number)   " + (cap.isEmpty ? (f.path as NSString).lastPathComponent : cap))
        }
    }

    /// 2.32: ⌘-click on @fig:name: the figure's line in the paper, selected and scrolled to.
    func showFigure(_ name: String) {
        guard let f = figureList.first(where: { $0.name == name }) else {
            NSSound.beep()
            status = "There's no figure called “\(name)” in this paper"
            return
        }
        guard let tv = paperEditor, tv.window != nil, NSMaxRange(f.range) <= (tv.string as NSString).length else { NSSound.beep(); return }
        lastPane = .paper
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(f.range)
        tv.scrollRangeToVisible(f.range)
        tv.showFindIndicator(for: f.range)
    }

    /// The line that places a picture from the Figures folder: ![Caption](Figures/name.png).
    static func figureMarkdown(_ name: String) -> String {
        let rel = "Figures/" + name
        return "![Caption](" + (rel.contains(" ") ? "<" + rel + ">" : rel) + ")"
    }

    /// Double-click on a figure: placed on its own line after the paragraph the cursor is in, "Caption" selected to type over.
    func insertFigure(_ name: String) {
        guard let p = current, let tv = paperEditor, tv.window != nil, shownPaths[.paper] == p else { NSSound.beep(); return }
        tv.insertFigure(Writing.figureMarkdown(name))
    }

    /// Moves a file or folder, also when only its capitals change (the disk ignores case).
    static func move(_ a: String, to b: String) throws {
        guard a != b else { return }
        let fm = FileManager.default
        if a.lowercased() == b.lowercased() {
            let temp = (a as NSString).deletingLastPathComponent + "/.renaming-\(UUID().uuidString)"
            try fm.moveItem(atPath: a, toPath: temp)
            try fm.moveItem(atPath: temp, toPath: b)
        } else {
            guard !fm.fileExists(atPath: b) else {
                throw NSError(domain: "PDFSearch", code: 1, userInfo: [NSLocalizedDescriptionKey: "There's already something called “\((b as NSString).lastPathComponent)” there."])
            }
            try fm.moveItem(atPath: a, toPath: b)
        }
    }

    /// A note that's a loose file (from before 2.24, or put in the Writing folder by hand): into a folder of its own,
    /// with a Figures folder beside it.
    func makeFolder() {
        guard let p = current, !Writing.isPaperFolder(p) else { return }
        flush()
        let t = Writing.title(of: p)
        let dir = (p as NSString).deletingLastPathComponent + "/" + t
        let fm = FileManager.default
        guard !fm.fileExists(atPath: dir) else {
            NSSound.beep()
            status = "There's already a folder called “\(t)” beside this note"
            return
        }
        let new = dir + "/" + t + ".md"
        do {
            try fm.createDirectory(atPath: dir + "/Figures", withIntermediateDirectories: true)
            try fm.moveItem(atPath: p, toPath: new)
        } catch {
            NSSound.beep()
            status = "Couldn't make a folder for “\(t)”: \(error.localizedDescription)"
            return
        }
        moved(from: p, to: new)
        status = "“\(t)” is now in its own folder, with a Figures folder"
    }
}

extension WritingTextView {
    /// The picture at (or touching) a place in the text, with where its line starts.
    func figure(at i: Int) -> (picture: PaperTeX.Picture, lineStart: Int)? {
        let ns = string as NSString
        guard ns.length > 0 else { return nil }
        let at = max(0, min(i, ns.length - 1))
        let line = ns.lineRange(for: NSRange(location: at, length: 0))
        let pics = PaperTeX.pictures(in: ns.substring(with: line))
        let rel = i - line.location
        guard let p = pics.first(where: { NSLocationInRange(rel, $0.range) || NSMaxRange($0.range) == rel }) ?? (pics.count == 1 ? pics[0] : nil)
        else { return nil }
        return (p, line.location)
    }

    /// Changes a picture's settings ({.wide .bottom …}) as typing would, so it can be undone.
    func relayoutFigure(at i: Int, _ change: (inout PaperTeX.Layout) -> Void) {
        guard let f = figure(at: i) else { NSSound.beep(); return }
        let t = PaperTeX.relayout(f.picture, change)
        let r = NSRange(location: f.lineStart + t.range.location, length: t.range.length)
        let sel = selectedRange()
        guard shouldChangeText(in: r, replacementString: t.with) else { return }
        replaceCharacters(in: r, with: t.with)
        didChangeText()
        let delta = (t.with as NSString).length - r.length
        setSelectedRange(sel.location >= NSMaxRange(r) ? NSRange(location: sel.location + delta, length: sel.length) : sel)
    }


    // MARK: 2.29: pictures dragged in (from the Finder, a browser, a screenshot): copied into the paper's Figures
    // folder and placed where they were dropped, as ![Caption](Figures/name.png) with "Caption" selected

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        var t = super.acceptableDragTypes
        for k in [NSPasteboard.PasteboardType.fileURL, .png, .tiff] where !t.contains(k) { t.append(k) }
        return t
    }

    /// The pictures being dragged: image files, or else a picture with no file (from a browser or a screenshot),
    /// saved as a PNG in a temporary folder first.
    private func draggedPictures(_ info: NSDraggingInfo, save: Bool) -> [URL] {
        let pb = info.draggingPasteboard
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { FigureShelf.kinds.contains($0.pathExtension.lowercased()) }
        if !files.isEmpty { return files }
        guard pb.availableType(from: [.png, .tiff]) != nil else { return [] }
        guard save else { return [URL(fileURLWithPath: "/picture.png")] }
        guard let data = pb.data(forType: .png) ?? pb.data(forType: .tiff),
              let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return [] }
        // named after the web address it came from, if there is one
        var name = "figure"
        if let u = (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL])?.first {
            let b = u.deletingPathExtension().lastPathComponent
            if !b.isEmpty && b != "/" { name = b }
        }
        let tmp = NSTemporaryDirectory() + "pdfsearch-drop-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: tmp + "/" + name + ".png")
        do { try png.write(to: url) } catch { return [] }
        return [url]
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        return draggedPictures(sender, save: false).isEmpty ? op : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingUpdated(sender)
        return draggedPictures(sender, save: false).isEmpty ? op : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !draggedPictures(sender, save: false).isEmpty else { return super.performDragOperation(sender) }
        guard let folder = Writing.shared.figuresFolder else {
            NSSound.beep()
            Writing.shared.say("Pictures go in a paper's Figures folder: use File ▸ New Paper (⌘N), or Make a Folder for This Paper in the Figures column")
            return false
        }
        let at = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        let names = FigureShelf.shared.add(draggedPictures(sender, save: true), into: folder)
        guard !names.isEmpty else { return false }
        setSelectedRange(NSRange(location: max(0, min(at, (string as NSString).length)), length: 0))
        insertFigure(names.map(Writing.figureMarkdown).joined(separator: "\n"))
        Writing.shared.say(names.count == 1 ? "Added \(names[0]) to Figures: type its caption"
                           : "Added \(names.count) pictures to Figures: type the first caption")
        return true
    }

    /// A figure line put in after the line the cursor is on, with "Caption" selected.
    func insertFigure(_ line: String) {
        let ns = string as NSString
        let cursor = min(NSMaxRange(selectedRange()), ns.length)
        let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
        let at = NSMaxRange(lineRange)
        let endsWithBreak = at > 0 && [10, 13].contains(ns.character(at: at - 1))
        let piece = endsWithBreak ? line + "\n" : (ns.length == 0 ? line : "\n" + line)
        let r = NSRange(location: at, length: 0)
        guard shouldChangeText(in: r, replacementString: piece) else { return }
        replaceCharacters(in: r, with: piece)
        didChangeText()
        let start = at + (piece.hasPrefix("\n") ? 1 : 0) + 2
        let caption = NSRange(location: start, length: ("Caption" as NSString).length)
        window?.makeFirstResponder(self)
        setSelectedRange(caption)
        scrollRangeToVisible(caption)
    }
}

/// The right-click choices for a picture: One Column / Both Columns, where on the page, and how wide.
enum FigureMenu {
    final class Item: NSMenuItem {
        var run: (() -> Void)?
        @objc func go(_ sender: Any?) { run?() }
    }

    static func item(_ title: String, on: Bool, _ run: @escaping () -> Void) -> NSMenuItem {
        let it = Item(title: title, action: #selector(Item.go(_:)), keyEquivalent: "")
        it.target = it
        it.run = run
        it.state = on ? .on : .off
        return it
    }

    /// The choices, each changing the picture's settings through `apply`.
    static func items(for l: PaperTeX.Layout, apply: @escaping ((inout PaperTeX.Layout) -> Void) -> Void) -> [NSMenuItem] {
        var out: [NSMenuItem] = [
            item("One Column", on: !l.wide) { apply(oneColumn) },
            item("Both Columns", on: l.wide && l.place != .banner) { apply(bothColumns) },
            .separator(),
        ]
        for (place, title) in places {
            if place == .banner { out.append(.separator()) }
            out.append(item(title, on: l.place == place) { apply { put(&$0, place) } })
        }
        // 2.33: a page earlier or later than LaTeX puts it; the line stays where it is
        out += [.separator(),
                item("Previous Page", on: l.shift < 0) { apply(previousPage) },
                item("Next Page", on: l.shift > 0) { apply(nextPage) }]
        // 2.35: pinned to a page
        let pinItem = NSMenuItem(title: l.page.map { "Pinned to Page \($0)" } ?? "Pin to Page", action: nil, keyEquivalent: "")
        let pinMenu = NSMenu(title: "Pin to Page")
        pinMenu.addItem(item("Not Pinned", on: l.page == nil) { apply { pin(&$0, nil) } })
        pinMenu.addItem(.separator())
        for n in pageChoices(l) { pinMenu.addItem(item("Page \(n)", on: l.page == n) { apply { pin(&$0, n) } }) }
        pinMenu.addItem(.separator())
        let rightItem = item("Right-Hand Column", on: l.right && !l.wide) { apply(rightColumn) }
        if l.wide { rightItem.isEnabled = false; rightItem.action = nil }
        pinMenu.addItem(rightItem)
        pinItem.submenu = pinMenu
        out.append(pinItem)
        let size = NSMenuItem(title: "Width", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "Width")
        for n in [100, 80, 60, 40] {
            sub.addItem(item(n == 100 ? "Full Width" : "\(n)%", on: (l.width ?? 100) == n) { apply { $0.width = n == 100 ? nil : n } })
        }
        size.submenu = sub
        out += [.separator(), size]
        return out
    }

    static let places: [(PaperTeX.Layout.Place, String)] = [
        (.auto, "Let LaTeX Place It"), (.top, "Top of the Page"), (.bottom, "Bottom of the Page"),
        (.here, "Here in the Text"), (.page, "On a Page of Its Own"),
        (.banner, "Banner on Page 1, Under the Title"),
    ]

    /// One Column takes a banner back into the text (a banner is always across the page).
    static func oneColumn(_ l: inout PaperTeX.Layout) { l.wide = false; if l.place == .banner { l.place = .auto } }
    /// Both Columns on a banner makes it an ordinary two-column figure at the top of a page.
    static func bothColumns(_ l: inout PaperTeX.Layout) { l.wide = true; if l.place == .banner { l.place = .top } }
    /// A place; a banner is across the page.
    static func put(_ l: inout PaperTeX.Layout, _ place: PaperTeX.Layout.Place) { l.place = place; if place == .banner { l.wide = true } }
    /// 2.33: on, or off again (2.35: and no longer pinned to a page)
    static func previousPage(_ l: inout PaperTeX.Layout) { l.shift = l.shift < 0 ? 0 : -1; l.page = nil }
    static func nextPage(_ l: inout PaperTeX.Layout) { l.shift = l.shift > 0 ? 0 : 1; l.page = nil }
    /// 2.35: pinned to page n (nil: not pinned). A pinned figure goes at the top or bottom of its page, so Here, a Page
    /// of Its Own and Banner give way to LaTeX's choice (the top); .previous/.next are dropped.
    static func pin(_ l: inout PaperTeX.Layout, _ n: Int?) {
        l.page = n
        if n == nil { l.right = false; return }
        l.shift = 0
        if [.here, .page, .banner].contains(l.place) { if l.place == .banner { l.wide = true }; l.place = .auto }
    }
    /// 2.35: the right-hand column of its page, or back to the left (one-column figures; pins it to page 1 if it wasn't pinned)
    static func rightColumn(_ l: inout PaperTeX.Layout) {
        l.right.toggle()
        if l.right && l.page == nil { pin(&l, 1) }
    }
    /// 2.35: the pages offered: as many as Preview last showed (12 before Preview has typeset), and the pinned one
    static func pageChoices(_ l: PaperTeX.Layout) -> [Int] {
        let shown = PaperPreview.shared.pages
        return Array(1...max(shown > 0 ? shown : 12, l.page ?? 1))
    }
}

extension Writing {
    /// The Figures column's right-click: changes the settings of the first place the picture `name` is in the paper.
    func relayoutFigure(named name: String, _ change: (inout PaperTeX.Layout) -> Void) {
        guard let tv = paperEditor, tv.window != nil, shownPaths[.paper] == current,
              let p = PaperTeX.pictures(in: tv.string).first(where: { ($0.path as NSString).lastPathComponent.lowercased() == name.lowercased() })
        else { NSSound.beep(); return }
        tv.relayoutFigure(at: p.range.location, change)
    }
}

/// The open paper's Figures folder: its pictures, with small pictures of each for the column.
final class FigureShelf: ObservableObject {
    static let shared = FigureShelf()

    struct Item: Identifiable, Equatable {
        let path: String
        let modified: Date
        var name: String { (path as NSString).lastPathComponent }
        var id: String { path }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var thumbs: [String: NSImage] = [:]
    private var thumbDates: [String: Date] = [:]
    private(set) var dir: String?
    private let queue = DispatchQueue(label: "local.pdfsearch.figures", qos: .userInitiated)

    static let kinds: Set<String> = ["png", "jpg", "jpeg", "pdf", "gif", "tif", "tiff", "heic", "heif", "webp", "bmp", "svg"]

    private init() {
        // pictures put in the folder from Finder show when you come back to PDF Search
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.dir != nil else { return }
            self.load(self.dir)
        }
    }

    /// Reads the folder (nil: no paper open, or it isn't in its own folder).
    func load(_ folder: String?) {
        if folder != dir { items = []; dir = folder }
        guard let d = folder else { return }
        queue.async {
            let fm = FileManager.default
            let list = ((try? fm.contentsOfDirectory(atPath: d)) ?? [])
                .filter { !$0.hasPrefix(".") && FigureShelf.kinds.contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { n -> Item in
                    let p = d + "/" + n
                    return Item(path: p, modified: ((try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date) ?? .distantPast)
                }
            DispatchQueue.main.async {
                guard self.dir == d else { return }
                if list != self.items { self.items = list }
                for it in list where self.thumbDates[it.path] != it.modified { self.makeThumb(it) }
            }
        }
    }

    private func makeThumb(_ it: Item) {
        thumbDates[it.path] = it.modified
        queue.async {
            let img = FigureShelf.thumbnail(it.path)
            DispatchQueue.main.async { if let img = img { self.thumbs[it.path] = img } }
        }
    }

    /// A small picture of a figure (PDFs and SVGs drawn by AppKit, everything else by ImageIO, turned the right way).
    static func thumbnail(_ path: String) -> NSImage? {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext != "pdf" && ext != "svg", let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 520,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        return NSImage(contentsOfFile: path)
    }

    /// Pictures dropped on the column (or, 2.29, into the paper): copied into the Figures folder, named without spaces
    /// (a number added if taken). `into` is the Figures folder to use (the column's when nil). Returns the pictures'
    /// names in that folder, in order, a picture already in it included (it isn't copied again).
    @discardableResult
    func add(_ urls: [URL], into folder: String? = nil) -> [String] {
        guard let d = folder ?? dir else { NSSound.beep(); return [] }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
        var skipped = 0
        var names: [String] = []
        for u in urls where u.isFileURL {
            let ext = u.pathExtension.lowercased()
            guard FigureShelf.kinds.contains(ext) else { skipped += 1; continue }
            if (u.deletingLastPathComponent().path as NSString).standardizingPath == (d as NSString).standardizingPath {
                names.append(u.lastPathComponent)
                continue
            }
            var base = String(u.deletingPathExtension().lastPathComponent.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "-" })
            while base.hasPrefix("-") { base.removeFirst() }
            if base.isEmpty { base = "figure" }
            var to = d + "/" + base + "." + ext, n = 2
            while fm.fileExists(atPath: to) { to = d + "/\(base)-\(n)." + ext; n += 1 }
            do {
                try fm.copyItem(atPath: u.path, toPath: to)
                names.append((to as NSString).lastPathComponent)
            } catch { skipped += 1 }
        }
        if skipped > 0 { NSSound.beep() }
        if dir == nil || (dir.map { ($0 as NSString).standardizingPath } == (d as NSString).standardizingPath) { load(d) }
        PaperPreview.shared.update()
        return names
    }

    func trash(_ it: Item) {
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: it.path), resultingItemURL: nil) } catch { NSSound.beep(); return }
        thumbs[it.path] = nil
        thumbDates[it.path] = nil
        load(dir)
        PaperPreview.shared.update()
    }

    /// How each placed picture is set out (by file name; the first place it's in the paper).
    static func layouts(in paper: String) -> [String: PaperTeX.Layout] {
        var out: [String: PaperTeX.Layout] = [:]
        for p in PaperTeX.pictures(in: paper) {
            let k = (p.path as NSString).lastPathComponent.lowercased()
            if out[k] == nil { out[k] = p.layout }
        }
        return out
    }

    /// Which figure number each picture is in the paper (by file name, in the order they appear;
    /// banners first, since the template sets them under the title, before any other figure).
    /// 2.35.1: `list` (Writing.figureList) gives the numbers figures print with, when Preview has them.
    static func numbers(in paper: String, list: [PaperTeX.FigureEntry] = []) -> [String: Int] {
        var out: [String: Int] = [:]
        if !list.isEmpty {
            for e in list.sorted(by: { $0.number < $1.number }) {
                let k = (e.path as NSString).lastPathComponent.lowercased()
                if out[k] == nil { out[k] = e.number }
            }
            return out
        }
        let found = paper.components(separatedBy: "\n").filter { $0.contains("![") }.flatMap { PaperTeX.pictures(in: $0) }
        for p in found.filter({ $0.layout.place == .banner }) + found.filter({ $0.layout.place != .banner }) {
            let k = (p.path as NSString).lastPathComponent.lowercased()
            if out[k] == nil { out[k] = out.count + 1 }
        }
        return out
    }
}

/// The right-hand column in Writing: References or Figures (the switch at its top).
struct SideColumn: View {
    @ObservedObject private var w = Writing.shared
    @AppStorage("sideColumn") private var tab = "references"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text("References").tag("references")
                    Text("Figures").tag("figures")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if tab != "figures" {
                    Text("\(w.references.filter { !$0.toUse }.count)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if tab == "figures" { FiguresColumn() } else { ReferencesColumn() }
        }
        .frame(width: 270)
    }
}

/// The open paper's figures: drop pictures here; drag one into the paper (or double-click it) to place it with a caption.
struct FiguresColumn: View {
    @ObservedObject private var w = Writing.shared
    @ObservedObject private var shelf = FigureShelf.shared
    /// 2.35.1: so the numbers change when Preview has the printed ones
    @ObservedObject private var preview = PaperPreview.shared
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            if let folder = w.figuresFolder {
                let numbers = FigureShelf.numbers(in: w.paperText, list: w.figureList)
                let layouts = FigureShelf.layouts(in: w.paperText)
                let sorted = shelf.items.sorted { a, b in
                    let x = numbers[a.name.lowercased()], y = numbers[b.name.lowercased()]
                    switch (x, y) {
                    case let (x?, y?): return x < y
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(sorted) { it in FigureCell(item: it, number: numbers[it.name.lowercased()], layout: layouts[it.name.lowercased()]) }
                    }
                    .padding(12)
                }
                .overlay {
                    if shelf.items.isEmpty {
                        Text("Drop pictures here.\n\nThen drag one into your paper, or double-click it, to place it with a caption.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(20)
                            .allowsHitTesting(false)
                    }
                }
                Divider()
                Button {
                    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: folder, isDirectory: true))
                } label: {
                    Text("Figures folder").lineLimit(1)
                }
                .buttonStyle(.link)
                .font(.caption)
                .help("The pictures are files in this paper's Figures folder. Click to show it in Finder.")
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if w.current != nil {
                VStack(spacing: 12) {
                    Text("Figures are kept in a folder beside the paper. This note isn't in a folder of its own yet.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Make a Folder for This Paper") { w.makeFolder() }
                }
                .padding(16)
                Spacer()
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            guard w.figuresFolder != nil else { return false }
            let group = DispatchGroup()
            let lock = NSLock()
            var urls: [URL] = []
            for p in providers {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url { lock.lock(); urls.append(url); lock.unlock() }
                    group.leave()
                }
            }
            group.notify(queue: .main) { shelf.add(urls) }
            return true
        }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).padding(2).allowsHitTesting(false)
            }
        }
        .onAppear { shelf.load(w.figuresFolder) }
        .onChange(of: w.current) { _ in shelf.load(w.figuresFolder) }
    }
}

struct FigureCell: View {
    let item: FigureShelf.Item
    let number: Int?
    var layout: PaperTeX.Layout? = nil
    @ObservedObject private var shelf = FigureShelf.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor))
                if let img = shelf.thumbs[item.path] {
                    Image(nsImage: img).resizable().scaledToFit().padding(4)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 130)
            .opacity(number == nil ? 0.75 : 1)
            HStack(spacing: 6) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(number.map { "Figure \($0)" + (layout?.place == .banner ? " · banner" : layout?.wide == true ? " · both columns" : "") } ?? "Not placed").foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { Writing.shared.insertFigure(item.name) }
        .onDrag { NSItemProvider(object: Writing.figureMarkdown(item.name) as NSString) }
        .contextMenu {
            if let l = layout {
                Toggle("One Column", isOn: Binding(get: { !l.wide }, set: { _ in relayout(FigureMenu.oneColumn) }))
                Toggle("Both Columns", isOn: Binding(get: { l.wide && l.place != .banner }, set: { _ in relayout(FigureMenu.bothColumns) }))
                Divider()
                ForEach(FigureMenu.places, id: \.0) { pair in
                    Toggle(pair.1, isOn: Binding(get: { l.place == pair.0 }, set: { _ in relayout { FigureMenu.put(&$0, pair.0) } }))
                }
                Divider()
                Toggle("Previous Page", isOn: Binding(get: { l.shift < 0 }, set: { _ in relayout(FigureMenu.previousPage) }))
                Toggle("Next Page", isOn: Binding(get: { l.shift > 0 }, set: { _ in relayout(FigureMenu.nextPage) }))
                // 2.35: pinned to a page
                Menu(l.page.map { "Pinned to Page \($0)" } ?? "Pin to Page") {
                    Toggle("Not Pinned", isOn: Binding(get: { l.page == nil }, set: { _ in relayout { FigureMenu.pin(&$0, nil) } }))
                    Divider()
                    ForEach(FigureMenu.pageChoices(l), id: \.self) { n in
                        Toggle("Page \(n)", isOn: Binding(get: { l.page == n }, set: { _ in relayout { FigureMenu.pin(&$0, n) } }))
                    }
                    Divider()
                    Toggle("Right-Hand Column", isOn: Binding(get: { l.right && !l.wide }, set: { _ in relayout(FigureMenu.rightColumn) }))
                        .disabled(l.wide)
                }
                Menu("Width") {
                    ForEach([100, 80, 60, 40], id: \.self) { n in
                        Toggle(n == 100 ? "Full Width" : "\(n)%", isOn: Binding(get: { (l.width ?? 100) == n },
                                                                              set: { _ in relayout { $0.width = n == 100 ? nil : n } }))
                    }
                }
                Divider()
            }
            Button("Place in Paper") { Writing.shared.insertFigure(item.name) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
            Divider()
            Button("Move to Trash") { shelf.trash(item) }
        }
        .help(number == nil ? "Drag into your paper, or double-click, to place it with a caption"
              : "Figure \(number!) in the paper. \(layout.map { $0.summary + ". " } ?? "")Right-click to change it; drag or double-click to place it again.")
    }

    private func relayout(_ change: @escaping (inout PaperTeX.Layout) -> Void) {
        Writing.shared.relayoutFigure(named: item.name, change)
    }
}


// MARK: - Writing: your notes and drafts, plain Markdown files (the Writing side, ⌘2)

/// The rules of Writing that need no Apple frameworks (also compiled and tested on Linux).
enum WritingMarkup {
    /// What a citation leads to: a paper (by cite key), at the page cited, if any.
    enum Target: Equatable {
        case paper(key: String, page: String)

        /// kept as a text attribute in the editor
        var encoded: String {
            switch self {
            case .paper(let k, let p): return "p\u{1F}" + k + "\u{1F}" + p
            }
        }
        init?(encoded s: String) {
            let parts = s.components(separatedBy: "\u{1F}")
            if parts.count == 3 && parts[0] == "p" { self = .paper(key: parts[1], page: parts[2]) }
            else { return nil }
        }
    }
    struct Link: Equatable {
        let range: NSRange
        let target: Target
    }
    struct Heading: Equatable {
        let range: NSRange      // the whole line
        let level: Int
        let marker: Int         // length of "## "
    }
    struct Emphasis: Equatable {
        let range: NSRange      // markers included
        let marker: Int         // 1 = *italic* or _italic_, 2 = **bold** or __bold__
    }
    struct Markup {
        var headings: [Heading] = []
        var brackets: [NSRange] = []    // [see @key, p. 4] as a whole
        var links: [Link] = []
        var emphasis: [Emphasis] = []
        var quotes: [Quote] = []
        var figures: [PaperTeX.Picture] = []   // ![Caption](Figures/x.png){.wide …}
        var figureRefs: [FigureRef] = []       // 2.32: @fig:name
    }
    /// 2.32: @fig:name, a reference to a figure (not a citation)
    struct FigureRef: Equatable {
        let range: NSRange
        let name: String        // lowercase
    }

    // **bold** / __bold__ and *italic* / _italic_ (Pandoc): no space just inside the markers; _ not inside a word
    private static let boldStar = try! NSRegularExpression(pattern: "(?<!\\*)\\*\\*(?![\\s*])(.+?)(?<![\\s*])\\*\\*(?!\\*)")
    private static let boldLine = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])__(?![\\s_])(.+?)(?<![\\s_])__(?![\\p{L}\\p{N}_])")
    private static let italicStar = try! NSRegularExpression(pattern: "(?<!\\*)\\*(?![\\s*])(.+?)(?<![\\s*])\\*(?!\\*)")
    private static let italicLine = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])_(?![\\s_])(.+?)(?<![\\s_])_(?![\\p{L}\\p{N}_])")

    /// *italic* and **bold** spans in a piece of text.
    static func emphasis(_ text: String) -> [Emphasis] {
        let full = NSRange(location: 0, length: (text as NSString).length)
        var out: [Emphasis] = []
        for re in [boldStar, boldLine] { out += re.matches(in: text, range: full).map { Emphasis(range: $0.range, marker: 2) } }
        for re in [italicStar, italicLine] { out += re.matches(in: text, range: full).map { Emphasis(range: $0.range, marker: 1) } }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// ⌘I / ⌘B: wrap the selection in * or ** (or take them off again if it's already wrapped).
    /// With nothing selected, puts in the pair with the cursor between. Returns what to replace, with what, and the new selection.
    static func toggle(_ text: String, selection: NSRange, marker: String) -> (range: NSRange, with: String, select: NSRange) {
        let ns = text as NSString
        let n = (marker as NSString).length
        var r = selection
        func space(_ i: Int) -> Bool { let c = ns.character(at: i); return c == 32 || c == 9 || c == 10 || c == 13 }
        while r.length > 0 && space(NSMaxRange(r) - 1) { r.length -= 1 }
        while r.length > 0 && space(r.location) { r.location += 1; r.length -= 1 }
        func starsBefore(_ i: Int) -> Int { var k = 0; while i - k > 0 && ns.character(at: i - k - 1) == 42 { k += 1 }; return k }
        func starsAfter(_ i: Int) -> Int { var k = 0; while i + k < ns.length && ns.character(at: i + k) == 42 { k += 1 }; return k }
        let inner = ns.substring(with: r)
        // the markers are just outside the selection
        let b = starsBefore(r.location), a = starsAfter(NSMaxRange(r))
        let outside = n == 1 ? (b % 2 == 1 && a % 2 == 1) : (b >= 2 && a >= 2)
        if outside {
            return (NSRange(location: r.location - n, length: r.length + 2 * n), inner, NSRange(location: r.location - n, length: r.length))
        }
        // the markers are the ends of the selection
        if r.length > 2 * n && inner.hasPrefix(marker) && inner.hasSuffix(marker) {
            let lead = inner.prefix { $0 == "*" }.count, trail = String(inner.reversed()).prefix { $0 == "*" }.count
            if n == 1 ? (lead % 2 == 1 && trail % 2 == 1) : (lead >= 2 && trail >= 2) {
                let core = (inner as NSString).substring(with: NSRange(location: n, length: r.length - 2 * n))
                return (r, core, NSRange(location: r.location, length: r.length - 2 * n))
            }
        }
        if r.length == 0 {
            return (r, marker + marker, NSRange(location: r.location + n, length: 0))
        }
        return (r, marker + inner + marker, NSRange(location: r.location + n, length: r.length))
    }

    // Pandoc citation keys: a letter, digit or _ first; inside also :.#$%&-+?<>~/ ; no punctuation at the end
    private static let citeKey = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}_@.])@([\\p{L}\\p{N}_](?:[\\p{L}\\p{N}_:.#$%&+?<>~/-]*[\\p{L}\\p{N}_])?)")
    private static let citeBracket = try! NSRegularExpression(pattern: "(?<!\\[)\\[[^\\[\\]\\n]*@[^\\[\\]\\n]*\\](?!\\])")
    private static let wikiLink = try! NSRegularExpression(pattern: "\\[\\[([^\\[\\]\\n]+)\\]\\]")
    private static let heading = try! NSRegularExpression(pattern: "^(#{1,6})[ \\t]+\\S.*$", options: [.anchorsMatchLines])
    private static let locator = try! NSRegularExpression(
        pattern: "^\\s*,?\\s*(?:pp?\\.|pages?|pg\\.?)\\s*([\\p{L}\\p{N}]+)", options: [.caseInsensitive])

    /// Headings, citations ([@key], @key, and the old [[@key]]) and emphasis in a piece of text (ranges are within it).
    static func markup(_ text: String) -> Markup {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var m = Markup()
        for h in heading.matches(in: text, range: full) {
            let hashes = h.range(at: 1).length
            var marker = hashes
            while h.range.location + marker < NSMaxRange(h.range) {
                let c = ns.character(at: h.range.location + marker)
                if c == 32 || c == 9 { marker += 1 } else { break }
            }
            m.headings.append(Heading(range: h.range, level: hashes, marker: marker))
        }
        var wikiRanges: [NSRange] = []
        for w in wikiLink.matches(in: text, range: full) {
            wikiRanges.append(w.range)
            let inner = ns.substring(with: w.range(at: 1))
            var name = inner
            if let bar = name.firstIndex(of: "|") { name = String(name[..<bar]) }
            // only [[@key]] (a paper, from before 2.17); [[other things]] are plain text
            if inner.hasPrefix("@") {
                if let hash = name.firstIndex(of: "#") { name = String(name[..<hash]) }
                let key = String(name.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { m.links.append(Link(range: w.range, target: .paper(key: key, page: ""))) }
            }
        }
        func inWiki(_ r: NSRange) -> Bool { wikiRanges.contains { NSIntersectionRange($0, r).length > 0 } }
        let brackets = citeBracket.matches(in: text, range: full).map { $0.range }.filter { !inWiki($0) }
        m.brackets = brackets
        // 2.32: @fig:name refers to a figure; it isn't a citation
        let figRefs = PaperTeX.figureRef.matches(in: text, range: full).filter { !inWiki($0.range) }
        m.figureRefs = figRefs.map { FigureRef(range: $0.range, name: ns.substring(with: $0.range(at: 1)).lowercased()) }
        for k in citeKey.matches(in: text, range: full) where !inWiki(k.range) {
            if figRefs.contains(where: { $0.range.location == k.range.location }) { continue }
            let key = ns.substring(with: k.range(at: 1))
            var range = k.range
            var page = ""
            if let b = brackets.first(where: { NSLocationInRange(k.range.location, $0) }) {
                // this key's part of the brackets: up to the next ; or the closing ]
                var end = NSMaxRange(k.range)
                while end < NSMaxRange(b) - 1 {
                    let c = ns.character(at: end)
                    if c == 59 { break }    // ;
                    end += 1
                }
                let rest = ns.substring(with: NSRange(location: NSMaxRange(k.range), length: end - NSMaxRange(k.range)))
                if let l = locator.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
                    page = (rest as NSString).substring(with: l.range(at: 1))
                }
                range = NSRange(location: k.range.location, length: end - k.range.location)
            }
            m.links.append(Link(range: range, target: .paper(key: key, page: page)))
        }
        m.links.sort { $0.range.location < $1.range.location }
        m.emphasis = emphasis(text)
        m.quotes = quotes(text)
        m.figures = PaperTeX.pictures(in: text)
        return m
    }

    /// Cite This Page: [@key, p. 66], or [@key] for a page with no number (a saved web page). A page "?" (an
    /// unnumbered plate) is cited without one too.
    static func pageCitation(key: String, label: String) -> String {
        let l = label.trimmingCharacters(in: .whitespaces)
        return l.isEmpty || l == "?" ? "[@\(key)]" : "[@\(key), p. \(l)]"
    }

    /// Words, as a word processor counts them (anything with a letter or digit in it).
    static func wordCount(_ text: String) -> Int {
        var n = 0
        var inWord = false, hasAlnum = false
        for u in text.unicodeScalars {
            if u.properties.isWhitespace {
                if inWord && hasAlnum { n += 1 }
                inWord = false; hasAlnum = false
            } else {
                inWord = true
                if u.properties.isAlphabetic || u.properties.numericType != nil { hasAlnum = true }
            }
        }
        if inWord && hasAlnum { n += 1 }
        return n
    }

    /// A note's title as a file name (without .md): no slashes or colons, no leading dot.
    static func fileName(_ title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for c in ["/", ":", "\\"] { s = s.replacingOccurrences(of: c, with: "-") }
        s = s.replacingOccurrences(of: "\n", with: " ")
        while s.hasPrefix(".") { s.removeFirst() }
        if s.count > 120 { s = String(s.prefix(120)).trimmingCharacters(in: .whitespaces) }
        return s.isEmpty ? "Untitled" : s
    }

    /// Is position i inside [ … ] on its line (a citation being written)?
    static func insideBrackets(_ text: String, at i: Int) -> Bool {
        let ns = text as NSString
        var j = min(i, ns.length)
        while j > 0 {
            let c = ns.character(at: j - 1)
            if c == 10 || c == 13 || c == 93 { return false }
            if c == 91 { return true }
            j -= 1
        }
        return false
    }

    /// The text to put in for a cited paper chosen from the @ list, at the @ starting at i.
    static func citation(_ key: String, in text: String, at i: Int) -> String {
        let ns = text as NSString
        if i >= 2 && ns.character(at: i - 1) == 91 && ns.character(at: i - 2) == 91 { return "@\(key)]]" }
        return insideBrackets(text, at: i) ? "@\(key)" : "[@\(key)]"
    }

    /// A quote dropped in at the cursor: a space before it unless the cursor is after a space or at a line start.
    static func spaced(_ s: String, after previous: UInt16?) -> String {
        guard let p = previous else { return s }
        return (p == 32 || p == 9 || p == 10 || p == 13) ? s : " " + s
    }

    // MARK: block quotes, lists, curly quotes

    /// A block quote line: "> text" (up to 3 spaces before the >). `marker` is the length of "> ".
    struct Quote: Equatable {
        let range: NSRange      // the whole line, without its line end
        let marker: Int
    }
    private static let quoteLine = try! NSRegularExpression(pattern: "^ {0,3}>[ \\t]?.*$", options: [.anchorsMatchLines])

    /// The block quote lines in a piece of text.
    static func quotes(_ text: String) -> [Quote] {
        let ns = text as NSString
        return quoteLine.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m -> Quote in
            var k = 0
            while k < m.range.length && ns.character(at: m.range.location + k) == 32 { k += 1 }
            k += 1                                                          // the >
            if k < m.range.length, [32, 9].contains(ns.character(at: m.range.location + k)) { k += 1 }
            return Quote(range: m.range, marker: k)
        }
    }

    /// ⌘': the lines the selection touches become a block quote ("> " in front of each line with text),
    /// or, if they all are one already, plain paragraphs again. What to replace, with what, and the new selection.
    static func toggleQuote(_ text: String, selection: NSRange) -> (range: NSRange, with: String, select: NSRange) {
        let ns = text as NSString
        var block = ns.lineRange(for: selection)
        // the last line end stays as it is
        while block.length > 0, [10, 13].contains(ns.character(at: NSMaxRange(block) - 1)) { block.length -= 1 }
        let lines = ns.substring(with: block).components(separatedBy: "\n")
        let filled = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let quoted = !filled.isEmpty && filled.allSatisfy { !quotes($0).isEmpty }
        var firstShift = 0
        let changed = lines.enumerated().map { (i, line) -> String in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            if quoted {
                let m = quotes(line).first?.marker ?? 0
                if i == 0 { firstShift = -m }
                return String(line.dropFirst(m))
            }
            if !quotes(line).isEmpty { return line }      // already quoted (a mix was selected)
            // a paragraph's first-line tab goes: a quote isn't indented that way
            var body = Substring(line)
            while let c = body.first, c == "\t" { body = body.dropFirst() }
            if i == 0 { firstShift = 2 - (line.count - body.count) }
            return "> " + String(body)
        }.joined(separator: "\n")
        let delta = (changed as NSString).length - block.length
        let select: NSRange
        if selection.length == 0 {
            select = NSRange(location: max(block.location, selection.location + firstShift), length: 0)
        } else {
            select = NSRange(location: block.location, length: block.length + delta)
        }
        return (block, changed, select)
    }

    /// What Return does at the end of `line` (the line up to the cursor): carry on a list or a quote, end it
    /// (the line is only its marker: take the marker away), or nothing special.
    enum Continuation: Equatable { case none, carryOn(String), end(Int) }
    private static let listItem = try! NSRegularExpression(pattern: "^([ \\t]*)(?:([-*+])|(\\d{1,9})([.)]))([ \\t]+)")
    private static let quoteStart = try! NSRegularExpression(pattern: "^ {0,3}>[ \\t]?")

    static func continuation(_ line: String) -> Continuation {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        var marker: String?
        var markerLength = 0
        if let m = listItem.firstMatch(in: line, range: full) {
            markerLength = m.range.length
            let indent = ns.substring(with: m.range(at: 1)), space = ns.substring(with: m.range(at: 5))
            if m.range(at: 2).location != NSNotFound {
                marker = indent + ns.substring(with: m.range(at: 2)) + space
            } else if let n = Int(ns.substring(with: m.range(at: 3))) {
                marker = indent + "\(n + 1)" + ns.substring(with: m.range(at: 4)) + space
            }
        } else if let m = quoteStart.firstMatch(in: line, range: full) {
            markerLength = m.range.length
            marker = "> "
        }
        guard let next = marker else { return .none }
        if ns.substring(from: markerLength).trimmingCharacters(in: .whitespaces).isEmpty { return .end(ns.length) }
        return .carryOn(next)
    }

    /// Straight quotation marks and apostrophes made curly: “ ” ‘ ’ (an opening one at the start, after a space or
    /// an opening bracket or dash; a closing one, or an apostrophe, everywhere else). Same length as the text.
    static func curly(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var prev: Character?
        for c in text {
            var d = c
            if c == "\"" || c == "'" {
                let opening = prev.map { $0.isWhitespace || "([{<—–/“‘".contains($0) } ?? true
                d = c == "\"" ? (opening ? "“" : "”") : (opening ? "‘" : "’")
            }
            out.append(d)
            prev = d
        }
        return out
    }

    // MARK: the parking lot: loose notes and ideas, kept in the paper's own file below the paper

    /// The line between the paper and its parking lot. An HTML comment, so it doesn't show in rendered Markdown.
    static let parkingMarker = "<!-- Parking lot: notes below this line are not part of the paper -->"

    /// The marker line (with its line end): the first line that starts "<!-- parking lot", any capitals. Nil if none.
    static func parkingLine(_ text: String) -> NSRange? {
        let ns = text as NSString
        var i = 0
        while i < ns.length {
            let line = ns.lineRange(for: NSRange(location: i, length: 0))
            let s = ns.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if s.hasPrefix("<!--") && s.dropFirst(4).trimmingCharacters(in: .whitespaces).hasPrefix("parking lot") { return line }
            i = NSMaxRange(line)
        }
        return nil
    }

    /// A note's text as the paper and its parking lot. With no marker line it's all paper.
    static func split(_ text: String) -> (paper: String, lot: String) {
        guard let r = parkingLine(text) else { return (text, "") }
        let ns = text as NSString
        var paper = ns.substring(to: r.location)
        var lot = ns.substring(from: NSMaxRange(r))
        while let c = paper.last, c.isNewline { paper.removeLast() }
        while let c = lot.first, c.isNewline { lot.removeFirst() }
        return (paper, lot)
    }

    /// The file's text: the paper, then (only if the parking lot has something in it) the marker line and the notes.
    static func join(paper: String, lot: String) -> String {
        guard lot.contains(where: { !$0.isWhitespace }) else { return paper }
        var p = paper
        while let c = p.last, c.isNewline { p.removeLast() }
        return (p.isEmpty ? "" : p + "\n\n") + parkingMarker + "\n\n" + lot
    }
}

/// Which note is open in Writing, for "Insert in Draft" (kept apart so note cards don't redraw as you type).
final class DraftTarget: ObservableObject {
    static let shared = DraftTarget()
    @Published var title: String?
}

/// A paper cited in the open draft, and how often (or, with `toUse`, only in its parking lot: how often there).
struct CitedPaper: Identifiable, Equatable {
    let key: String
    let count: Int
    let entry: BibEntry?
    var toUse = false
    var id: String { key }
    static func == (a: CitedPaper, b: CitedPaper) -> Bool {
        a.key == b.key && a.count == b.count && a.toUse == b.toUse && (a.entry == nil) == (b.entry == nil)
    }
}

/// The two halves of a paper in Writing: the paper itself (top) and its parking lot of loose notes (bottom).
enum WritingPane: String { case paper, lot }

/// 2.31: Duplicate Paper. A copy of a paper, figures and all, as a new paper beside it under another name:
/// to keep the long version before cutting, or to start a new paper from an old one. Plain Foundation, so --selftest can run it.
enum PaperCopy {
    /// The name is taken: nothing was copied.
    struct Taken: Error { let name: String }

    /// The name offered for a copy: the title and today's date, e.g. "My Paper (17 Dec 2026)".
    static func suggestedName(_ title: String, on day: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "d MMM yyyy"
        return title + " (" + f.string(from: day) + ")"
    }

    /// Copies the note at `path` as a new note called `name` (already a file name) and returns the copy's path.
    /// A paper in its own folder (`inFolder`) is copied with everything in its folder to <parent>/<name>/, and its
    /// Markdown file there becomes <name>.md; a loose note is copied to <its folder>/<name>.md. The original isn't touched.
    static func copy(_ path: String, as name: String, inFolder: Bool) throws -> String {
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        guard inFolder else {
            let new = dir + "/" + name + ".md"
            if fm.fileExists(atPath: new) { throw Taken(name: name) }
            try fm.copyItem(atPath: path, toPath: new)
            return new
        }
        let newDir = (dir as NSString).deletingLastPathComponent + "/" + name
        if fm.fileExists(atPath: newDir) { throw Taken(name: name) }
        try fm.copyItem(atPath: dir, toPath: newDir)
        let copied = newDir + "/" + (path as NSString).lastPathComponent
        let new = newDir + "/" + name + ".md"
        do {
            try fm.moveItem(atPath: copied, toPath: new)
        } catch {
            try? fm.removeItem(atPath: newDir)      // only the half-made copy
            throw error
        }
        return new
    }
}

/// A Markdown file in the Writing folder.
struct WNote: Identifiable, Equatable {
    let path: String
    let title: String
    let folder: String          // "" = the Writing folder itself, else the subfolder inside it
    var modified: Date
    var snippet = ""
    var id: String { path }
}

/// The Writing side's model: the notes in the Writing folder, the open one, saving and searching.
final class Writing: ObservableObject {
    static let shared = Writing()

    @Published private(set) var notes: [WNote] = []
    @Published private(set) var current: String?
    @Published var query = "" { didSet { if query != oldValue { runSearch() } } }
    @Published private(set) var found: [WNote]?
    /// words in the paper (the top half), and in its parking lot (the bottom half)
    @Published private(set) var words = 0
    @Published private(set) var lotWords = 0
    @Published private(set) var lotEmpty = true
    @Published private(set) var status = ""
    /// the papers the open draft cites: most cited first, keys not in library.bib last; then those only in the parking lot
    @Published private(set) var references: [CitedPaper] = []
    private var refWork: DispatchWorkItem?
    /// where the divider between paper and parking lot is, per note (the paper's share of the height)
    @Published private(set) var splits: [String: Double] = (UserDefaults.standard.dictionary(forKey: "writingSplits") as? [String: Double]) ?? [:]
    static let defaultSplit = 0.65

    /// the editors, while the Writing side is showing
    weak var paperEditor: WritingTextView?
    weak var lotEditor: WritingTextView?
    /// the half last clicked or typed in: where Bold, Italic, ⌘F and Insert go
    var lastPane: WritingPane = .paper
    /// the editor for ⌘B, ⌘I, ⌘F and Insert: the half last written in
    var editor: WritingTextView? {
        if lastPane == .lot, let l = lotEditor, l.window != nil { return l }
        return paperEditor
    }
    /// the note each editor is showing (cleared to make them show the model's text again)
    var shownPaths: [WritingPane: String] = [:]
    /// the open note's text as in the file (paper, marker line, parking lot), and its two halves as typed
    private(set) var text = ""
    private(set) var paperText = ""
    private(set) var lotText = ""
    private var savedText = ""
    private var savedDate: Date?
    private var saveWork: DispatchWorkItem?
    /// where the cursor is in each half
    var lastSelections: [WritingPane: NSRange] = [:]
    /// how far each half of each note is scrolled (top of the view, in points), so it comes back as you left it
    var scrolls: [String: [WritingPane: CGFloat]] = [:]
    private var selections: [String: [WritingPane: NSRange]] = [:]
    private var cache: [String: (date: Date, folded: String, text: String)] = [:]
    /// 2.32: the open paper's figures, for the text they were worked out from
    fileprivate var figureCache: (text: String, printed: [String: Int], list: [PaperTeX.FigureEntry]) = ("", [:], [])

    /// Is the parking lot showing (Toolbar ▸ Parking Lot)?
    static var parkingLotShown: Bool { UserDefaults.standard.object(forKey: "showParkingLot") as? Bool ?? true }
    /// 2.28: the cursor is in Reading's parking lot (so ⌘Z undoes typing, not the last highlight)
    static var typingInReading: Bool {
        Library.shared.page == .reading && NSApp.keyWindow?.firstResponder is WritingTextView
    }

    /// The note's text as read from its file: split into paper and parking lot, words counted.
    private func load(_ t: String) {
        text = t
        let s = WritingMarkup.split(t)
        paperText = s.paper
        lotText = s.lot
        countWords()
    }

    private func countWords() {
        let w = WritingMarkup.wordCount(paperText), l = WritingMarkup.wordCount(lotText)
        let e = !lotText.contains(where: { !$0.isWhitespace })
        if w != words { words = w }
        if l != lotWords { lotWords = l }
        if e != lotEmpty { lotEmpty = e }
    }

    /// "1 word", "1,204 words"
    static func count(_ n: Int) -> String { n == 1 ? "1 word" : "\(n.formatted()) words" }

    /// The paper's share of the height for a note.
    func split(for path: String) -> Double { splits[path] ?? Writing.defaultSplit }

    func setSplit(_ f: Double, for path: String, save: Bool = false) {
        splits[path] = min(0.92, max(0.12, f))
        if save { UserDefaults.standard.set(splits, forKey: "writingSplits") }
    }

    var folder: String { Paths.writing }
    var shown: [WNote] { found ?? notes }
    var currentTitle: String? { current.map(Writing.title(of:)) }
    static func title(of path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in self?.flush() }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.flush() }
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            if self?.editor?.window != nil { self?.reload() }
        }
    }

    private func date(of path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
    private func read(_ path: String) -> String? {
        if let s = try? String(contentsOfFile: path, encoding: .utf8) { return s }
        var enc = String.Encoding.utf8
        return try? String(contentsOfFile: path, usedEncoding: &enc)
    }

    // MARK: the list

    /// Reads the list of notes (every .md in the Writing folder and its subfolders), newest first.
    func reload() {
        let fm = FileManager.default
        let root = folder
        var list: [WNote] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        if let en = fm.enumerator(at: URL(fileURLWithPath: root, isDirectory: true), includingPropertiesForKeys: keys,
                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            let base = URL(fileURLWithPath: root, isDirectory: true).path
            for case let url as URL in en where url.pathExtension.lowercased() == "md" {
                let v = try? url.resourceValues(forKeys: Set(keys))
                guard v?.isRegularFile == true, url.path.hasPrefix(base + "/") else { continue }
                let inside = String(url.path.dropFirst(base.count + 1))
                // Templates holds conference templates for Preview, not notes
                if inside.lowercased().hasPrefix("templates/") { continue }
                // a paper's Figures folder holds its pictures
                if inside.lowercased().contains("/figures/") || inside.lowercased().hasPrefix("figures/") { continue }
                let path = root + "/" + inside
                let rel = (inside as NSString).deletingLastPathComponent
                list.append(WNote(path: path, title: Writing.title(of: path), folder: rel, modified: v?.contentModificationDate ?? .distantPast))
            }
        }
        list.sort { $0.modified > $1.modified }
        if list != notes { notes = list }
        if let c = current {
            if !fm.fileExists(atPath: c) { close() }
            else if text == savedText, let d = date(of: c), d != savedDate, let t = read(c) {
                // changed outside PDF Search, with nothing unsaved here: show the new text
                load(t); savedText = t; savedDate = d
                shownPaths = [:]
                objectWillChange.send()
                updateReferences(now: true)
                PaperPreview.shared.update()
            }
        }
        if found != nil { runSearch() }
    }

    /// The note open last time, when the window opens again.
    func reopenLast() {
        guard current == nil, var p = UserDefaults.standard.string(forKey: "writingOpen"), p.hasPrefix(folder + "/") else { return }
        if !FileManager.default.fileExists(atPath: p) {
            // moved into a folder of its own (2.24): Writing/<title>/<title>.md
            let t = Writing.title(of: p)
            let inFolder = (p as NSString).deletingLastPathComponent + "/" + t + "/" + t + ".md"
            guard FileManager.default.fileExists(atPath: inFolder) else { return }
            if let f = splits[p] { setSplit(f, for: inFolder, save: true) }
            p = inFolder
        }
        open(p)
    }

    /// The Writing folder was changed in Settings.
    func folderChanged() {
        flush()
        close()
        query = ""
        reload()
    }

    // MARK: opening and saving

    func open(_ path: String) {
        guard path != current else { return }
        flush()
        if let c = current { selections[c] = lastSelections }
        guard let t = read(path) else {
            NSSound.beep()
            status = "Couldn't open \(Writing.title(of: path))"
            return
        }
        load(t); savedText = t; savedDate = date(of: path)
        current = path
        lastSelections = selections[path] ?? [:]
        lastPane = .paper
        status = ""
        DraftTarget.shared.title = currentTitle
        UserDefaults.standard.set(path, forKey: "writingOpen")
        updateReferences(now: true)
        PaperPreview.shared.update()
    }

    /// Counts the citations in the open draft (a moment after typing stops) and tells the Reading side.
    private func updateReferences(now: Bool = false) {
        refWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.countReferences() }
        refWork = work
        if now { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work) }
    }

    private func countReferences() {
        guard current != nil else {
            if !references.isEmpty { references = [] }
            Library.shared.setCited([:], title: nil)
            return
        }
        let paper = Writing.citations(paperText), lot = Writing.citations(lotText)
        let bib = Library.shared.bib
        func entry(_ k: String) -> BibEntry? { bib.libraryByStem[k] ?? bib.libraryByStem[BibIndex.norm(k)] }
        func ordered(_ list: [(Int, CitedPaper)]) -> [CitedPaper] {
            list.sorted { a, b in
                if (a.1.entry == nil) != (b.1.entry == nil) { return a.1.entry != nil }
                if a.1.count != b.1.count { return a.1.count > b.1.count }
                return a.0 < b.0
            }.map { $0.1 }
        }
        let cited = ordered(paper.order.enumerated().map { (i, k) -> (Int, CitedPaper) in
            (i, CitedPaper(key: k, count: paper.counts[k] ?? 0, entry: entry(k)))
        })
        // papers only in the parking lot: to use, in the order they're there
        let toUse = lot.order.filter { paper.counts[$0] == nil }.map { k -> CitedPaper in
            CitedPaper(key: k, count: lot.counts[k] ?? 0, entry: entry(k), toUse: true)
        }
        let all = cited + toUse.filter { $0.entry != nil } + toUse.filter { $0.entry == nil }
        if all != references { references = all }
        // Search in ▸ Cited in… covers both; papers only in the parking lot come last
        var counts = paper.counts
        for k in lot.order where counts[k] == nil { counts[k] = 0 }
        Library.shared.setCited(counts, title: currentTitle)
    }

    /// The papers cited in a piece of writing: how often each, and in the order first cited.
    static func citations(_ text: String) -> (counts: [String: Int], order: [String]) {
        var counts: [String: Int] = [:], order: [String] = []
        for l in WritingMarkup.markup(text).links {
            if case .paper(let k, _) = l.target {
                if counts[k] == nil { order.append(k) }
                counts[k, default: 0] += 1
            }
        }
        return (counts, order)
    }

    private func close() {
        saveWork?.cancel()
        current = nil
        shownPaths = [:]
        load(""); savedText = ""; savedDate = nil
        lastSelections = [:]
        status = ""
        DraftTarget.shared.title = nil
        UserDefaults.standard.removeObject(forKey: "writingOpen")
        updateReferences(now: true)
    }

    /// One of the editors' text changed: saved a second after typing stops.
    func edited(_ t: String, in pane: WritingPane) {
        if pane == .lot { lotText = t } else { paperText = t }
        text = WritingMarkup.join(paper: paperText, lot: lotText)
        countWords()
        updateReferences()
        if !status.isEmpty { status = "" }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// Writes the open note to its file now, if it has changed.
    func flush() {
        saveWork?.cancel()
        saveWork = nil
        guard let p = current, text != savedText else { return }
        // changed on disk since it was read or saved here (another app, the other Mac): keep that version beside it
        var kept: String?
        if let d = date(of: p), let was = savedDate, d != was, let other = read(p), other != savedText, other != text {
            let base = (p as NSString).deletingPathExtension + " (changed outside PDF Search)"
            var copy = base + ".md", n = 2
            while FileManager.default.fileExists(atPath: copy) { copy = base + " \(n).md"; n += 1 }
            if (try? other.write(toFile: copy, atomically: true, encoding: .utf8)) != nil { kept = Writing.title(of: copy) }
        }
        do {
            try text.write(toFile: p, atomically: true, encoding: .utf8)
            savedText = text
            savedDate = date(of: p)
            status = kept.map { "Saved. The version changed outside PDF Search is kept as “\($0)”" } ?? "Saved"
            PaperPreview.shared.update()
            if kept != nil { reload() }
            cache[p] = nil
            if found == nil, let i = notes.firstIndex(where: { $0.path == p }) {
                var n = notes.remove(at: i)
                n.modified = savedDate ?? Date()
                notes.insert(n, at: 0)
            }
        } catch {
            NSSound.beep()
            status = "Not saved: \(error.localizedDescription)"
        }
    }

    // MARK: new, rename, trash

    func newNote() {
        // beside the open paper's folder (not inside it)
        let here = current.map { p -> String in
            let d = (p as NSString).deletingLastPathComponent
            return Writing.isPaperFolder(p) ? (d as NSString).deletingLastPathComponent : d
        } ?? folder
        guard let title = ask("New paper", info: "PDF Search makes a folder with this title in \(here.replacingOccurrences(of: NSHomeDirectory(), with: "~")), holding the paper (a Markdown file of the same name) and a Figures folder for its pictures.",
                              value: "", button: "Create") else { return }
        create(title, in: here)
    }

    @discardableResult
    func create(_ title: String, in dir: String) -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        } catch {
            tell("Couldn't make the folder \(dir)", error.localizedDescription)
            return nil
        }
        // a folder for the paper: Writing/<title>/<title>.md and Writing/<title>/Figures
        let base = WritingMarkup.fileName(title)
        var name = base
        var n = 2
        while fm.fileExists(atPath: dir + "/" + name) || fm.fileExists(atPath: dir + "/" + name + ".md") { name = "\(base) \(n)"; n += 1 }
        let path = dir + "/" + name + "/" + name + ".md"
        do {
            try fm.createDirectory(atPath: dir + "/" + name + "/Figures", withIntermediateDirectories: true)
        } catch {
            tell("Couldn't make the folder \(dir)/\(name)", error.localizedDescription)
            return nil
        }
        guard fm.createFile(atPath: path, contents: Data()) else {
            tell("Couldn't make \((path as NSString).lastPathComponent)", "Is the folder \(dir) writable?")
            return nil
        }
        query = ""
        reload()
        open(path)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if let tv = self.paperEditor { tv.window?.makeFirstResponder(tv) }
        }
        return path
    }

    func rename(_ path: String) {
        let old = Writing.title(of: path)
        guard let t = ask("Rename “\(old)”", info: "Links to it in other notes stay as they are.", value: old, button: "Rename"),
              WritingMarkup.fileName(t) != old else { return }
        if path == current { flush() }
        let name = WritingMarkup.fileName(t)
        let dir = (path as NSString).deletingLastPathComponent
        // a paper in its own folder: the folder is renamed too
        let inFolder = Writing.isPaperFolder(path)
        let newDir = inFolder ? (dir as NSString).deletingLastPathComponent + "/" + name : dir
        let new = newDir + "/" + name + ".md"
        let fm = FileManager.default
        let taken = inFolder ? newDir : new
        if taken.lowercased() != (inFolder ? dir : path).lowercased(), fm.fileExists(atPath: taken) {
            tell("There's already a note called “\(name)”", "Choose another name.")
            return
        }
        do {
            try Writing.move(path, to: dir + "/" + name + ".md")
            if inFolder { try Writing.move(dir, to: newDir) }
        } catch {
            tell("Couldn't rename “\(old)”", error.localizedDescription)
            reload()
            return
        }
        moved(from: path, to: new)
    }

    /// 2.31: right-click ▸ Duplicate… (or File ▸ Duplicate Paper…, ⇧⌘S): a copy of the paper, figures and all, under a new name,
    /// beside it in the list. The original stays open, so cuts go into it and the copy keeps the version as it was.
    func duplicate(_ path: String) {
        let old = Writing.title(of: path)
        let inFolder = Writing.isPaperFolder(path)
        guard let t = ask("Duplicate “\(old)”",
                          info: inFolder
                            ? "PDF Search copies it, with its Figures folder, as a new paper with this name. The original stays as it is, and stays open."
                            : "PDF Search copies it as a new note with this name. The original stays as it is, and stays open.",
                          value: PaperCopy.suggestedName(old), button: "Duplicate") else { return }
        if path == current { flush() }
        let name = WritingMarkup.fileName(t)
        do {
            let copy = try PaperCopy.copy(path, as: name, inFolder: inFolder)
            reload()
            if found != nil { runSearch() }
            status = "Duplicated as “\(Writing.title(of: copy))”"
        } catch is PaperCopy.Taken {
            tell("There's already a note called “\(name)”", "Choose another name.")
        } catch {
            tell("Couldn't duplicate “\(old)”", error.localizedDescription)
            reload()
        }
    }

    /// A note's file moved (renamed, or put in a folder of its own): its place, divider, scroll and the open note follow it.
    func moved(from path: String, to new: String) {
        if let s = selections.removeValue(forKey: path) { selections[new] = s }
        if let f = splits.removeValue(forKey: path) { setSplit(f, for: new, save: true) }
        if let sc = scrolls.removeValue(forKey: path) { scrolls[new] = sc }
        if current == path {
            current = new
            for (pane, shown) in shownPaths where shown == path { shownPaths[pane] = new }
            savedDate = date(of: new)
            DraftTarget.shared.title = currentTitle
            UserDefaults.standard.set(new, forKey: "writingOpen")
            updateReferences(now: true)
        }
        reload()
    }

    func trash(_ path: String) {
        if path == current { flush() }
        // a paper in its own folder goes with its folder (and its figures)
        let what = Writing.isPaperFolder(path) ? (path as NSString).deletingLastPathComponent : path
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: what), resultingItemURL: nil)
        } catch {
            tell("Couldn't move “\(Writing.title(of: path))” to the Trash", error.localizedDescription)
            return
        }
        if path == current { close() }
        reload()
    }

    private func ask(_ message: String, info: String, value: String, button: String) -> String? {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        f.stringValue = value
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let t = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private func tell(_ message: String, _ info: String) {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        a.runModal()
    }

    // MARK: links

    /// [@key] or [[@key]]: opens the paper in the reading window, at the page cited if there is one.
    func openPaper(_ key: String, page: String) {
        let b = Library.shared.bib
        guard let e = b.libraryByStem[key] ?? b.entries.first(where: { $0.key == key }) else {
            NSSound.beep()
            status = "@\(key) isn't in library.bib"
            return
        }
        guard let f = e.file, FileManager.default.fileExists(atPath: f) else {
            NSSound.beep()
            status = "No PDF for @\(key)"
            return
        }
        let go: (Int) -> Void = { n in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Library.shared.openLinked(path: f, page: n) }
        }
        guard !page.isEmpty else { go(0); return }
        DispatchQueue.global(qos: .userInitiated).async {
            var n = 0
            if let doc = PDFDocument(url: URL(fileURLWithPath: f)) {
                for i in 0..<doc.pageCount {
                    if let p = doc.page(at: i), PageLabels.label(of: p, index: i) == page { n = i + 1; break }
                }
            }
            DispatchQueue.main.async { go(n) }
        }
    }

    // MARK: search

    private func cached(_ n: WNote) -> (folded: String, text: String) {
        if let c = cache[n.path], c.date == n.modified { return (c.folded, c.text) }
        let t = (n.path == current ? text : read(n.path)) ?? ""
        let f = " " + BibIndex.fold(t)
        cache[n.path] = (n.modified, f, t)
        return (f, t)
    }

    /// Notes holding every typed word (at the start of a word), in the title or the text; title matches first.
    private func runSearch() {
        let words = BibIndex.fold(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { found = nil; return }
        var inTitle: [WNote] = [], inText: [WNote] = []
        for n in notes {
            let title = " " + BibIndex.fold(n.title)
            let c = cached(n)
            guard words.allSatisfy({ title.contains(" " + $0) || c.folded.contains(" " + $0) }) else { continue }
            var m = n
            m.snippet = Writing.snippet(c.text, words: words)
            if words.allSatisfy({ title.contains(" " + $0) }) { inTitle.append(m) } else { inText.append(m) }
        }
        found = inTitle + inText
    }

    /// The first line holding a searched word, shortened.
    static func snippet(_ text: String, words: [String]) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            let f = " " + BibIndex.fold(String(line))
            guard words.contains(where: { f.contains(" " + $0) }) else { continue }
            var s = line.trimmingCharacters(in: .whitespaces)
            while s.hasPrefix("#") || s.hasPrefix(">") || s.hasPrefix("-") { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
            return s.count > 140 ? String(s.prefix(140)) + "…" : s
        }
        return ""
    }

    // MARK: from the reading window

    /// the Writing side is showing (so ⌘F, Undo and Redo go to the editor)
    var editorShown: Bool { Library.shared.page == .writing && editor?.window != nil }

    /// Puts text (a quote with its citation) into the open note at the cursor of the half last written in
    /// (the paper, or its parking lot if that's showing). Which half it went into; nil if no note is open.
    /// `into` chooses the half (Cite This Page: always the parking lot); while Reading shows the parking lot, it's that.
    @discardableResult
    func insert(_ s: String, into: WritingPane? = nil) -> WritingPane? {
        guard let p = current else { return nil }
        let pane: WritingPane = into ?? (Library.shared.readingLotShown || (lastPane == .lot && Writing.parkingLotShown) ? .lot : .paper)
        if let tv = pane == .lot ? lotEditor : paperEditor, tv.window != nil, shownPaths[pane] == p {
            tv.insertAtCursor(s)
            return pane
        }
        // the Writing side isn't showing: into that half's text, where its cursor was
        let ns = (pane == .lot ? lotText : paperText) as NSString
        let at = min(NSMaxRange(lastSelections[pane] ?? NSRange(location: ns.length, length: 0)), ns.length)
        let piece = WritingMarkup.spaced(s, after: at > 0 ? ns.character(at: at - 1) : nil)
        let t = ns.replacingCharacters(in: NSRange(location: at, length: 0), with: piece)
        lastSelections[pane] = NSRange(location: at + (piece as NSString).length, length: 0)
        if pane == .lot { lotText = t } else { paperText = t }
        text = WritingMarkup.join(paper: paperText, lot: lotText)
        shownPaths[pane] = nil
        scrolls[p]?[pane] = nil     // so that half opens at the quote just put in, not where it was scrolled to
        countWords()
        updateReferences(now: true)
        flush()
        return pane
    }

    /// Format ▸ Writing Font: shows both halves again in the new typeface (where they were).
    func fontChanged() {
        paperEditor?.font = WritingStyle.body
        lotEditor?.font = WritingStyle.body
        shownPaths = [:]
        objectWillChange.send()
    }

    /// Format ▸ Make Quotation Marks Curly: in the selection, or the whole half being written in.
    func makeQuotesCurly() {
        guard let tv = editor else { return }
        let n = tv.makeQuotesCurly()
        status = n == 0 ? "No straight quotation marks to change" : n == 1 ? "Made 1 quotation mark curly" : "Made \(n) quotation marks curly"
    }

    /// ⌘F in Writing: the find bar of the half the cursor is in (or of the half last written in, or the paper's).
    /// 2.34: ⌘F sometimes did nothing until Reading and back. Now it's caught before the menus (`watchFindKey`), the
    /// editor is found from the window itself, not only from the kept references, a find bar that says it's showing
    /// but isn't on screen is started again, and if the bar isn't up with the cursor in it a moment later, it's tried
    /// once more. Each ⌘F while writing is noted in find.log (`FindLog`), so a miss can be looked at afterwards.
    @discardableResult
    func showFind(in window: NSWindow? = nil) -> Bool {
        let win = window ?? NSApp.keyWindow ?? NSApp.mainWindow
        let before = Writing.findState(win)
        guard let tv = findTarget(in: win) else {
            FindLog.add("⌘F: no editor in the window. " + before)
            return false
        }
        Writing.openFindBar(tv)
        checkFind(tv, before: before, tries: 0)
        return true
    }

    /// The editor ⌘F is for, in that window: the one holding the cursor (or whose find bar holds it); else the half
    /// last written in; else any editor in the window, the paper first.
    func findTarget(in win: NSWindow?) -> WritingTextView? {
        guard let win = win else { return nil }
        if let tv = Writing.editor(holding: win.firstResponder), tv.window === win, !tv.isHiddenOrHasHiddenAncestor { return tv }
        if let tv = editor, tv.window === win, !tv.isHiddenOrHasHiddenAncestor { return tv }
        var found: [WritingTextView] = []
        Writing.collectEditors(win.contentView, into: &found)
        return found.first { $0.pane == .paper } ?? found.first
    }

    /// The Writing editor a responder is in: the editor itself, or the search field of its find bar.
    static func editor(holding r: NSResponder?) -> WritingTextView? {
        var v = r as? NSView
        while let x = v {
            if let tv = x as? WritingTextView { return tv }
            if let s = x as? NSScrollView, let tv = s.documentView as? WritingTextView { return tv }
            v = x.superview
        }
        // a field editor not (yet) in the view tree: go by the field it's editing
        if let t = r as? NSTextView, t.isFieldEditor, let d = t.delegate as? NSView, d !== r { return editor(holding: d) }
        return nil
    }

    private static func collectEditors(_ v: NSView?, into out: inout [WritingTextView]) {
        guard let v = v, !v.isHidden else { return }
        if let tv = v as? WritingTextView { out.append(tv); return }
        for s in v.subviews { collectEditors(s, into: &out) }
    }

    /// Shows the editor's find bar, with the cursor in it.
    private static func openFindBar(_ tv: WritingTextView) {
        guard let win = tv.window else { return }
        // a find bar that says it's showing but isn't on screen: hide it, so it's shown afresh
        if let s = tv.enclosingScrollView, s.isFindBarVisible, !findBarShowing(tv) { s.isFindBarVisible = false }
        win.makeFirstResponder(tv)
        let item = NSMenuItem()
        item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        tv.performFindPanelAction(item)
    }

    /// The find bar is on screen.
    static func findBarShowing(_ tv: NSTextView) -> Bool {
        guard let s = tv.enclosingScrollView, s.isFindBarVisible, let bar = s.findBarView else { return false }
        return bar.window != nil && !bar.isHiddenOrHasHiddenAncestor
    }

    /// The cursor is in the find bar (its search field).
    static func typingInFindBar(_ tv: NSTextView) -> Bool {
        guard let bar = tv.enclosingScrollView?.findBarView, let r = tv.window?.firstResponder else { return false }
        if let v = r as? NSView, v.isDescendant(of: bar) { return true }
        if let t = r as? NSTextView, t.isFieldEditor, let d = t.delegate as? NSView { return d.isDescendant(of: bar) }
        return false
    }

    /// A moment after ⌘F: is the bar up with the cursor in it? If not, once more from scratch. Noted in find.log.
    private func checkFind(_ tv: WritingTextView, before: String, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak tv] in
            guard let self = self, let tv = tv, let win = tv.window else { return }
            let showing = Writing.findBarShowing(tv), inBar = Writing.typingInFindBar(tv)
            if showing && inBar {
                FindLog.add("⌘F ok in the \(tv.pane.rawValue)" + (tries > 0 ? " (second try)" : "") + ". Before: " + before)
                return
            }
            let after = "showing=\(showing) cursorInBar=\(inBar). " + Writing.findState(win)
            guard tries == 0 else {
                FindLog.add("⌘F MISSED twice in the \(tv.pane.rawValue). Before: \(before) After: \(after)")
                return
            }
            FindLog.add("⌘F missed in the \(tv.pane.rawValue), trying again. Before: \(before) After: \(after)")
            if !showing, let s = tv.enclosingScrollView { s.isFindBarVisible = false }
            Writing.openFindBar(tv)
            self.checkFind(tv, before: before, tries: 1)
        }
    }

    /// Where the cursor and each half's find bar are, in a line for find.log.
    static func findState(_ win: NSWindow?) -> String {
        guard let win = win else { return "no window." }
        let r = win.firstResponder
        let name = r.map { String(describing: type(of: $0)) } ?? "nil"
        let held = editor(holding: r).map { " (in the \($0.pane.rawValue))" } ?? ""
        let w = Writing.shared
        func bar(_ tv: WritingTextView?) -> String {
            guard let tv = tv else { return "none" }
            guard tv.window === win else { return "not in the window" }
            guard let s = tv.enclosingScrollView else { return "no scroll view" }
            let made = s.findBarView == nil ? "no bar yet" : s.findBarView?.window == nil ? "bar off screen" : "bar in window"
            return "find bar \(s.isFindBarVisible ? "visible" : "hidden"), \(made)"
        }
        return "page=\(Library.shared.page.rawValue) key=\(win.isKeyWindow) cursor=\(name)\(held) lastPane=\(w.lastPane.rawValue) paper: \(bar(w.paperEditor)); lot: \(bar(w.lotEditor))."
    }

    /// 2.34: ⌘F while writing goes straight to the editor's find bar, before the menus or any other view can take it.
    private var findKeyMonitor: Any?
    func watchFindKey() {
        guard findKeyMonitor == nil else { return }
        findKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            guard mods == .command, event.charactersIgnoringModifiers?.lowercased() == "f",
                  Library.shared.page == .writing, let win = event.window,
                  Writing.shared.findTarget(in: win) != nil else { return event }
            Writing.shared.showFind(in: win)
            return nil
        }
    }
}

/// 2.34: one line for each ⌘F while writing, in the source folder (`/Applications/PDF Search Source/find.log`, kept
/// under about 100 KB), so a ⌘F that does nothing can be looked at afterwards. Nothing is written if there's no such folder.
enum FindLog {
    static let path = "/Applications/PDF Search Source/find.log"
    static func add(_ line: String) {
        guard FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent) else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        if text.utf8.count > 100_000 {
            let from = text.index(text.endIndex, offsetBy: -50_000, limitedBy: text.startIndex) ?? text.startIndex
            if let cut = text.range(of: "\n", range: from..<text.endIndex) { text = String(text[cut.upperBound...]) }
        }
        text += f.string(from: Date()) + "  " + line + "\n"
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// How notes look in the editor: Markdown as typed, headings larger, citations in blue
/// (a citation whose key isn't in library.bib in orange).
enum WritingStyle {
    static let size: CGFloat = 15
    /// the typeface for writing (Format ▸ Writing Font): "serif" (New York, the default: its quotation marks
    /// are properly curved), "system" (San Francisco), or a font family's name
    static var fontChoice: String { UserDefaults.standard.string(forKey: "writingFont") ?? "serif" }
    static let fontChoices: [(tag: String, name: String)] = [
        ("serif", "New York"), ("system", "San Francisco (System)"), ("Charter", "Charter"),
        ("Georgia", "Georgia"), ("Iowan Old Style", "Iowan Old Style"), ("Palatino", "Palatino"),
    ]
    private static var fonts: [String: NSFont] = [:]

    /// The writing typeface at a size, regular or semibold (headings). Falls back to the system font.
    static func font(size: CGFloat, bold: Bool = false) -> NSFont {
        let choice = fontChoice
        let key = "\(choice)|\(size)|\(bold)"
        if let f = fonts[key] { return f }
        let system = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        var f = system
        switch choice {
        case "system":
            break
        case "serif":
            if let d = system.fontDescriptor.withDesign(.serif), let serif = NSFont(descriptor: d, size: size) { f = serif }
        default:
            if let named = NSFontManager.shared.font(withFamily: choice, traits: bold ? .boldFontMask : [], weight: 5, size: size) { f = named }
        }
        fonts[key] = f
        return f
    }
    static var body: NSFont { font(size: size) }
    static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.3
        p.paragraphSpacing = 4
        return p
    }()
    static var base: [NSAttributedString.Key: Any] {
        [.font: body, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
    }
    /// where a ⌘-click goes: a `WritingMarkup.Target`, encoded
    static let link = NSAttributedString.Key("PDFSearchWritingLink")
    /// on block quote lines: `WritingTextView` draws a bar beside them
    static let quote = NSAttributedString.Key("PDFSearchWritingQuote")
    /// on a picture, ![Caption](Figures/x.png){…}: 1, or 2 if its file is missing. `WritingTextView` draws a band
    /// behind it and its figure number in the margin.
    static let figure = NSAttributedString.Key("PDFSearchWritingFigure")
    /// 2.32: on a figure reference, @fig:name: the name. `WritingTextView` draws its number ("Fig. 6") just after it,
    /// in the space kept by kerning on its last letter.
    static let figureRef = NSAttributedString.Key("PDFSearchWritingFigureRef")
    static let figureRefFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    static let figureRefGap: CGFloat = ceil(("Fig. 88" as NSString).size(withAttributes: [.font: figureRefFont]).width) + 8
    /// how far a block quote is set in
    static let quoteIndent: CGFloat = 30

    /// A block quote's lines: set in, and wrapped lines lined up with the text after "> ".
    static func quoteParagraph(marker: String) -> NSParagraphStyle {
        let p = (paragraph.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        p.firstLineHeadIndent = quoteIndent
        p.headIndent = quoteIndent + ceil((marker as NSString).size(withAttributes: [.font: body]).width)
        return p
    }

    static func headingFont(_ level: Int) -> NSFont {
        let sizes: [CGFloat] = [24, 20, 17]
        return font(size: level <= sizes.count ? sizes[level - 1] : size, bold: true)
    }

    static func apply(to s: NSTextStorage, in range: NSRange) {
        let ns = s.string as NSString
        let r = NSIntersectionRange(range, NSRange(location: 0, length: ns.length))
        guard r.length > 0 else { return }
        let text = ns.substring(with: r)
        s.setAttributes(base, range: r)
        func at(_ x: NSRange) -> NSRange { NSRange(location: x.location + r.location, length: x.length) }
        let m = WritingMarkup.markup(text)
        for q in m.quotes {
            let qr = at(q.range)
            let marker = (text as NSString).substring(with: NSRange(location: q.range.location, length: q.marker))
            // the paragraph style goes on the line end too (it belongs to the paragraph)
            let para = NSRange(location: qr.location, length: min(qr.length + 1, NSMaxRange(r) - qr.location))
            s.addAttribute(.paragraphStyle, value: quoteParagraph(marker: marker), range: para)
            s.addAttribute(quote, value: 1, range: qr)
            s.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: qr.location, length: q.marker))
        }
        for h in m.headings {
            s.addAttribute(.font, value: headingFont(h.level), range: at(h.range))
            s.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor,
                           range: at(NSRange(location: h.range.location, length: h.marker)))
        }
        // pictures: the Markdown around the caption grey, so the caption reads as a caption (more below, after links)
        let paperDir = Writing.shared.current.map { ($0 as NSString).deletingLastPathComponent }
        var missing: [Bool] = []
        for f in m.figures {
            let whole = at(f.range)
            let gone = PaperPreview.pictureFile(f.path, paperDir: paperDir) == nil
            missing.append(gone)
            s.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: whole)
            if f.captionRange.location != NSNotFound {
                s.addAttribute(.foregroundColor, value: NSColor.textColor, range: at(f.captionRange))
            }
            s.addAttribute(figure, value: gone ? 2 : 1, range: whole)
            let name = (f.path as NSString).lastPathComponent
            let tip = gone ? "There's no picture called “\(name)” in this paper's Figures folder."
                : f.layout.summary + ". Right-click to change how wide it is and where it goes."
            s.addAttribute(.toolTip, value: tip, range: whole)
        }
        for e in m.emphasis {
            let r = at(e.range)
            let trait: NSFontTraitMask = e.marker == 2 ? .boldFontMask : .italicFontMask
            s.enumerateAttribute(.font, in: r, options: []) { value, sub, _ in
                if let f = value as? NSFont { s.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: trait), range: sub) }
            }
            s.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: r.location, length: e.marker))
            s.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: NSMaxRange(r) - e.marker, length: e.marker))
        }
        for t in Marginalia.tagRanges(in: text) { s.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: at(t)) }
        for b in m.brackets { s.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: at(b)) }
        let keys = Library.shared.bib.libraryKeys
        for l in m.links {
            s.addAttribute(link, value: l.target.encoded, range: at(l.range))
            var color = NSColor.systemBlue
            if case .paper(let k, _) = l.target, !keys.contains(k) { color = .systemOrange }
            s.addAttribute(.foregroundColor, value: color, range: at(l.range))
        }
        // 2.32: figure references: blue when the paper has that figure, orange when not; its number is drawn after it
        if !m.figureRefs.isEmpty {
            let figs = Writing.shared.figureList
            for fr in m.figureRefs {
                let rr = at(fr.range)
                let f = figs.first { $0.name == fr.name }
                s.addAttribute(.foregroundColor, value: f == nil ? NSColor.systemOrange : NSColor.systemBlue, range: rr)
                s.addAttribute(figureRef, value: fr.name, range: rr)
                s.addAttribute(.kern, value: figureRefGap, range: NSRange(location: NSMaxRange(rr) - 1, length: 1))
                let tip = f.map { "Figure \($0.number)" + ($0.caption.isEmpty ? "" : ": " + $0.caption) + "\n⌘-click to go to it." }
                    ?? "There's no figure called “\(fr.name)” in this paper. Type @fig: to choose one."
                s.addAttribute(.toolTip, value: tip, range: rr)
            }
        }
        // a picture's file name and settings: never italic or a #tag; a missing picture's name orange;
        // the settings a little darker than the rest, with words PDF Search doesn't know in orange
        for (f, gone) in zip(m.figures, missing) {
            if f.pathRange.location != NSNotFound {
                let pr = at(f.pathRange)
                s.addAttribute(.font, value: body, range: pr)
                s.addAttribute(.foregroundColor, value: gone ? NSColor.systemOrange : NSColor.tertiaryLabelColor, range: pr)
            }
            guard f.settingsRange.location != NSNotFound else { continue }
            let sr = at(f.settingsRange)
            s.addAttribute(.font, value: body, range: sr)
            s.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: sr)
            let st = (text as NSString).substring(with: f.settingsRange) as NSString
            var from = 0
            for u in f.layout.unknown {
                let r = st.range(of: u, options: [], range: NSRange(location: from, length: st.length - from))
                guard r.location != NSNotFound else { continue }
                s.addAttribute(.foregroundColor, value: NSColor.systemOrange, range: NSRange(location: sr.location + r.location, length: r.length))
                from = NSMaxRange(r)
            }
        }
    }
}

/// The Writing side's text view: a readable column, ⌘-click a citation to open the paper, @ lists papers.
final class WritingTextView: NoteNSTextView {
    var onLink: ((WritingMarkup.Target) -> Void)?
    /// 2.34: the paper or its parking lot (for ⌘F)
    var pane: WritingPane = .paper
    static let column: CGFloat = 680
    /// space above and below the text (less in the parking lot)
    var topInset: CGFloat = 28
    /// the least space at each side (less in Reading's parking lot)
    var minSide: CGFloat = 28

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let side = max(minSide, floor((newSize.width - WritingTextView.column) / 2))
        if abs(textContainerInset.width - side) > 0.5 || textContainerInset.height != topInset {
            textContainerInset = NSSize(width: side, height: topInset)
        }
    }

    override func mouseDown(with event: NSEvent) {
        // 2.32: ⌘-click on @fig:name goes to the figure
        if event.modifierFlags.contains(.command), let name = figureRefName(at: event) {
            Writing.shared.showFigure(name)
            return
        }
        if event.modifierFlags.contains(.command), let t = link(at: event) {
            onLink?(t)
            return
        }
        super.mouseDown(with: event)
    }

    private func figureRefName(at event: NSEvent) -> String? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let i = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        for j in [i, i - 1] where j >= 0 && j < storage.length {
            if let v = storage.attribute(WritingStyle.figureRef, at: j, effectiveRange: nil) as? String { return v }
        }
        return nil
    }

    private func link(at event: NSEvent) -> WritingMarkup.Target? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let i = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        for j in [i, i - 1] where j >= 0 && j < storage.length {
            if let v = storage.attribute(WritingStyle.link, at: j, effectiveRange: nil) as? String,
               let t = WritingMarkup.Target(encoded: v) { return t }
        }
        return nil
    }

    /// Right-click on a picture: how wide it is and where it goes, at the top of the usual menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let i = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard let f = figure(at: i) else { return menu }
        let at = f.lineStart + f.picture.range.location
        let items = FigureMenu.items(for: f.picture.layout) { [weak self] change in self?.relayoutFigure(at: at, change) }
        for (k, item) in (items + [.separator()]).enumerated() { menu.insertItem(item, at: k) }
        return menu
    }

    /// A grey bar beside each block quote line (lines carrying `WritingStyle.quote`).
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return }
        let origin = textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard chars.length > 0 else { return }
        NSColor.quaternaryLabelColor.setFill()
        ts.enumerateAttribute(WritingStyle.quote, in: chars, options: []) { value, range, _ in
            guard value != nil else { return }
            let g = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var box = NSRect.null
            lm.enumerateLineFragments(forGlyphRange: g) { line, _, _, _, _ in box = box.union(line) }
            guard !box.isNull else { return }
            let bar = NSRect(x: origin.x + WritingStyle.quoteIndent - 14, y: origin.y + box.minY + 1, width: 3, height: max(1, box.height - 2))
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
        drawFigures(in: chars, lm: lm, ts: ts, origin: origin)
        drawFigureRefs(in: chars, lm: lm, ts: ts, origin: origin)
    }

    /// 2.32: after each figure reference (@fig:name), its number as Preview prints it, "Fig. 6", in grey; "Fig. ?" in orange
    /// when the paper has no such figure. The space is kept by the kerning `WritingStyle.apply` puts on its last letter.
    private func drawFigureRefs(in chars: NSRange, lm: NSLayoutManager, ts: NSTextStorage, origin: NSPoint) {
        var refs: [(String, NSRange)] = []
        ts.enumerateAttribute(WritingStyle.figureRef, in: chars, options: []) { value, range, _ in
            if let name = value as? String, range.length > 0 { refs.append((name, range)) }
        }
        guard !refs.isEmpty else { return }
        let list = Writing.shared.figureList
        let all = ts.string as NSString
        for (name, range) in refs {
            let lastChar = NSMaxRange(range) - 1
            let g = lm.glyphIndexForCharacter(at: lastChar)
            guard g < lm.numberOfGlyphs else { continue }
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let loc = lm.location(forGlyphAt: g)
            let font = ts.attribute(.font, at: lastChar, effectiveRange: nil) as? NSFont ?? WritingStyle.body
            let w = (all.substring(with: NSRange(location: lastChar, length: 1)) as NSString).size(withAttributes: [.font: font]).width
            let n = list.first { $0.name == name }?.number
            let attrs: [NSAttributedString.Key: Any] = [.font: WritingStyle.figureRefFont,
                                                        .foregroundColor: n == nil ? NSColor.systemOrange : NSColor.tertiaryLabelColor]
            let label = (n.map { "Fig. \($0)" } ?? "Fig. ?") as NSString
            let x = origin.x + frag.minX + loc.x + w + 4
            let y = origin.y + frag.minY + loc.y - WritingStyle.figureRefFont.ascender
            label.draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }
    }

    /// A pale band behind each picture (orange if its file is missing) and, in the paper, "Fig. N" in the margin
    /// when there's room: N counts the pictures from the top, as LaTeX numbers them.
    private func drawFigures(in shown: NSRange, lm: NSLayoutManager, ts: NSTextStorage, origin: NSPoint) {
        // whole paragraphs, so a picture half above the top is counted once
        let chars = (ts.string as NSString).paragraphRange(for: shown)
        let numbered = Writing.shared.paperEditor === self
        // banners are numbered first (the template sets them under the title), then the rest in order
        let all = ts.string as NSString
        func isBanner(_ r: NSRange) -> Bool { PaperTeX.pictures(in: all.substring(with: r)).first?.layout.place == .banner }
        var banners = 0, bannersBefore = 0, othersBefore = 0
        // 2.35.1: when this is the paper as Writing has it, its figures with the numbers they print with
        let printedList: [PaperTeX.FigureEntry]? = numbered && ts.string == Writing.shared.paperText ? Writing.shared.figureList : nil
        if numbered {
            ts.enumerateAttribute(WritingStyle.figure, in: NSRange(location: 0, length: ts.length), options: []) { v, r, _ in
                guard v != nil else { return }
                let b = isBanner(r)
                if b { banners += 1 }
                if r.location < chars.location { if b { bannersBefore += 1 } else { othersBefore += 1 } }
            }
        }
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]
        ts.enumerateAttribute(WritingStyle.figure, in: chars, options: []) { value, range, _ in
            guard let kind = value as? Int else { return }
            var number = 0
            if numbered {
                if isBanner(range) { bannersBefore += 1; number = bannersBefore } else { othersBefore += 1; number = banners + othersBefore }
                // 2.35.1: the number it prints with (Writing.figureList has Preview's numbers)
                if let f = printedList?.first(where: { NSIntersectionRange($0.range, range).length > 0 }) { number = f.number }
            }
            let g = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var box = NSRect.null
            lm.enumerateLineFragments(forGlyphRange: g) { line, _, _, _, _ in box = box.union(line) }
            guard !box.isNull else { return }
            let band = NSRect(x: origin.x + box.minX - 8, y: origin.y + box.minY, width: box.width + 16, height: box.height)
            (kind == 2 ? NSColor.systemOrange.withAlphaComponent(0.08) : NSColor.labelColor.withAlphaComponent(0.045)).setFill()
            NSBezierPath(roundedRect: band, xRadius: 5, yRadius: 5).fill()
            guard numbered else { return }
            var attrs = label
            attrs[.foregroundColor] = kind == 2 ? NSColor.systemOrange : NSColor.tertiaryLabelColor
            let text = "Fig. \(number)" as NSString
            let size = text.size(withAttributes: attrs)
            guard band.minX - 10 - size.width >= 4 else { return }
            text.draw(at: NSPoint(x: band.minX - 10 - size.width, y: origin.y + box.minY + 5), withAttributes: attrs)
        }
    }

    /// Return in a list item or a block quote carries it on ("- ", "2. ", "> "); Return on an empty one ends it.
    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        let ns = string as NSString
        guard sel.length == 0, !hasMarkedText() else { super.insertNewline(sender); return }
        let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let head = ns.substring(with: NSRange(location: line.location, length: sel.location - line.location))
        switch WritingMarkup.continuation(head) {
        case .none:
            super.insertNewline(sender)
        case .carryOn(let marker):
            insertText("\n" + marker, replacementRange: sel)
        case .end(let n):
            // only when nothing follows on the line: then the empty item or quote line goes
            var rest = ns.substring(with: NSRange(location: sel.location, length: NSMaxRange(line) - sel.location))
            while let c = rest.last, c.isNewline { rest.removeLast() }
            if rest.trimmingCharacters(in: .whitespaces).isEmpty {
                insertText("", replacementRange: NSRange(location: line.location, length: n))
            } else {
                super.insertNewline(sender)
            }
        }
    }

    /// ⌘': makes the paragraphs the selection touches a block quote, or plain again; can be undone.
    func toggleQuote() {
        let t = WritingMarkup.toggleQuote(string, selection: selectedRange())
        if shouldChangeText(in: t.range, replacementString: t.with) {
            replaceCharacters(in: t.range, with: t.with)
            didChangeText()
            setSelectedRange(t.select)
        }
    }

    /// Makes the straight quotation marks and apostrophes curly: in the selection, or everywhere with nothing
    /// selected. Can be undone. How many were changed.
    @discardableResult
    func makeQuotesCurly() -> Int {
        let ns = string as NSString
        let sel = selectedRange()
        let r = sel.length > 0 ? sel : NSRange(location: 0, length: ns.length)
        let old = ns.substring(with: r)
        let new = (WritingMarkup.curly(string) as NSString).substring(with: r)
        let n = zip(old.utf16, new.utf16).filter { $0 != $1 }.count
        guard n > 0, shouldChangeText(in: r, replacementString: new) else { return 0 }
        replaceCharacters(in: r, with: new)
        didChangeText()
        setSelectedRange(sel)
        return n
    }

    /// ⌘I (marker "*") and ⌘B ("**"): wrap the selection, or unwrap it; can be undone.
    func toggleMarkup(_ marker: String) {
        let t = WritingMarkup.toggle(string, selection: selectedRange(), marker: marker)
        if shouldChangeText(in: t.range, replacementString: t.with) {
            replaceCharacters(in: t.range, with: t.with)
            didChangeText()
            setSelectedRange(t.select)
        }
    }

    /// Puts text in just after the cursor (or the selection), as typing would, so it can be undone.
    func insertAtCursor(_ s: String) {
        let sel = selectedRange()
        let at = min(NSMaxRange(sel), (string as NSString).length)
        let piece = WritingMarkup.spaced(s, after: at > 0 ? (string as NSString).character(at: at - 1) : nil)
        let r = NSRange(location: at, length: 0)
        if shouldChangeText(in: r, replacementString: piece) {
            replaceCharacters(in: r, with: piece)
            didChangeText()
            let end = NSRange(location: at + (piece as NSString).length, length: 0)
            setSelectedRange(end)
            scrollRangeToVisible(end)
        }
    }
}

struct WritingEditor: NSViewRepresentable {
    let path: String
    /// the paper (top) or its parking lot (bottom)
    var pane: WritingPane = .paper
    /// 2.28: under the PDF in Reading (narrower sides)
    var compact = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let big = CGFloat.greatestFiniteMagnitude
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let tv = WritingTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        tv.minSize = .zero
        tv.maxSize = NSSize(width: big, height: big)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: 600, height: big)
        tv.textContainer?.widthTracksTextView = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.updateDragTypeRegistration()                    // 2.29: picture files and images can be dropped in
        tv.allowsUndo = true
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.isContinuousSpellCheckingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = true     // “curly” quotes as you type
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.font = WritingStyle.body
        tv.textColor = .textColor
        tv.typingAttributes = WritingStyle.base
        tv.layoutManager?.allowsNonContiguousLayout = true
        tv.citeMode = true
        // 2.32: @fig: lists the paper's figures; anything else after @, the papers to cite
        tv.papers = { q in
            q.lowercased().hasPrefix("fig:") ? Writing.shared.figureChoices(String(q.dropFirst(4))) : Library.shared.linkablePapers(q)
        }
        tv.onLink = { t in
            switch t {
            case .paper(let key, let page): Writing.shared.openPaper(key, page: page)
            }
        }
        let side = pane
        tv.pane = side
        Writing.shared.watchFindKey()
        if side == .lot { tv.topInset = 14 }
        if compact { tv.minSide = 12; tv.topInset = 10 }
        tv.onFocus = { on in if on { Writing.shared.lastPane = side } }
        tv.delegate = context.coordinator
        tv.textStorage?.delegate = context.coordinator
        scroll.documentView = tv
        context.coordinator.tv = tv
        context.coordinator.pane = side
        context.coordinator.watch(scroll)
        if side == .lot { Writing.shared.lotEditor = tv } else { Writing.shared.paperEditor = tv }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        guard let tv = c.tv else { return }
        if pane == .lot { Writing.shared.lotEditor = tv } else { Writing.shared.paperEditor = tv }
        if c.shownPath != path || Writing.shared.shownPaths[pane] != path { c.show(path) }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        Writing.shared.flush()
        Writing.shared.shownPaths[coordinator.pane] = nil
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        weak var tv: WritingTextView?
        var shownPath: String?
        var pane: WritingPane = .paper
        /// true while `show` puts the model's text in (so it isn't taken as typing or a cursor move)
        private var showing = false
        weak var scroll: NSScrollView?
        /// true while a kept scroll place is being put back (so the steps on the way aren't kept)
        private var restoring = false

        /// Keeps the scroll place as you scroll, so coming back from Reading finds it as it was.
        func watch(_ s: NSScrollView) {
            scroll = s
            s.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: s.contentView)
        }

        deinit { NotificationCenter.default.removeObserver(self) }

        @objc func scrolled(_ n: Notification) {
            guard !restoring, !showing, let s = scroll, let tv = tv, tv.window != nil, let p = shownPath else { return }
            Writing.shared.scrolls[p, default: [:]][pane] = s.contentView.bounds.origin.y
        }

        /// Puts the view back at a kept scroll place: now, and again once SwiftUI has sized it and the text is laid out.
        private func restore(_ y: CGFloat, path: String) {
            restoring = true
            let go: () -> Void = { [weak self] in
                guard let self = self, let tv = self.tv, let s = self.scroll, self.shownPath == path else { return }
                if let lm = tv.layoutManager, let tc = tv.textContainer { lm.ensureLayout(for: tc) }
                let most = max(0, tv.frame.height - s.contentView.bounds.height)
                s.contentView.scroll(to: NSPoint(x: s.contentView.bounds.origin.x, y: min(y, most)))
                s.reflectScrolledClipView(s.contentView)
            }
            go()
            DispatchQueue.main.async { [weak self] in
                go()
                // and the cursor back in the half you were writing in
                if let self = self, let tv = self.tv, self.pane == Writing.shared.lastPane,
                   let win = tv.window, win.firstResponder !== tv {
                    win.makeFirstResponder(tv)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { go() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                go()
                self?.restoring = false
            }
        }

        /// Shows a note that was just opened: its paper or its parking lot, from the model.
        func show(_ path: String) {
            guard let tv = tv else { return }
            let w = Writing.shared
            let saved = w.lastSelections[pane]
            let savedY = w.scrolls[path]?[pane]
            showing = true
            tv.closeList()
            tv.string = pane == .lot ? w.lotText : w.paperText
            if let s = tv.textStorage { WritingStyle.apply(to: s, in: NSRange(location: 0, length: s.length)) }
            tv.typingAttributes = WritingStyle.base
            tv.undoManager?.removeAllActions()
            shownPath = path
            w.shownPaths[pane] = path
            let len = (tv.string as NSString).length
            // the paper opens where you were; the parking lot, at the end, where new notes go
            let at = min(saved?.location ?? (pane == .lot ? len : 0), len)
            let sel = NSRange(location: at, length: min(saved?.length ?? 0, len - at))
            tv.setSelectedRange(sel)
            w.lastSelections[pane] = sel
            showing = false
            // back where it was scrolled to, if it was shown before; else to the cursor
            if let y = savedY { restore(y, path: path) } else { tv.scrollRangeToVisible(sel) }
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = tv, !showing else { return }
            Writing.shared.edited(tv.string, in: pane)
            tv.updateList()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = tv, !showing else { return }
            Writing.shared.lastSelections[pane] = tv.selectedRange()
            if tv.listShown { tv.updateList() }
        }

        /// Restyles the paragraphs just typed in.
        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters), !(tv?.hasMarkedText() ?? false) else { return }
            let para = (textStorage.string as NSString).paragraphRange(for: editedRange)
            WritingStyle.apply(to: textStorage, in: para)
        }
    }
}

/// The Writing side of the window (⌘2): your notes and drafts, plain Markdown files in the Writing folder.
struct WritingView: View {
    @ObservedObject private var w = Writing.shared
    @AppStorage("showReferences") private var showReferences = true
    @AppStorage("showParkingLot") private var showParkingLot = true
    @AppStorage("showPreview") private var showPreview = false
    @AppStorage("sideColumn") private var sideColumn = "references"

    private var folderShown: String { w.folder.replacingOccurrences(of: NSHomeDirectory(), with: "~") }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 420)
        } detail: {
            detail
        }
        .searchable(text: $w.query, placement: .sidebar, prompt: Text("Search your writing"))
        .navigationTitle(w.currentTitle ?? "Writing")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Library.shared.openReadme(writing: true) } label: { Label("How to Write", systemImage: "questionmark.circle") }
                    .help("How to write a paper here: an example paper, citations and figures (⌘?)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { w.newNote() } label: { Label("New Paper", systemImage: "square.and.pencil") }
                    .help("New paper, in a folder of its own with a Figures folder (⌘N)")
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $showParkingLot) { Text("Parking Lot") }
                    .toggleStyle(.button)
                    .disabled(w.current == nil)
                    .help("Show or hide the parking lot under the paper: loose notes and ideas, kept in the same file")
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $showReferences) { Text(sideColumn == "figures" ? "Figures" : "References") }
                    .toggleStyle(.button)
                    .disabled(w.current == nil)
                    .help("Show or hide the column of the papers this draft cites and its figures")
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $showPreview) { Text("Preview") }
                    .toggleStyle(.button)
                    .disabled(w.current == nil)
                    .help("Show or hide the paper as it will print, in its conference template (⌘3)")
            }
        }
        .onAppear {
            w.reload()
            w.reopenLast()
        }
        .onDisappear { w.flush() }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(w.shown, selection: Binding(get: { w.current }, set: { p in if let p = p { w.open(p) } })) { n in
                WritingRow(note: n, searching: w.found != nil)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let p = ids.first {
                    Button("Rename…") { w.rename(p) }
                    Button("Duplicate…") { w.duplicate(p) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                    Divider()
                    Button("Move to Trash") { w.trash(p) }
                }
            }
            .overlay {
                if w.notes.isEmpty {
                    Text("No papers yet.\nPress ⌘N to start one.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                } else if w.found?.isEmpty == true {
                    Text("Nothing found").foregroundStyle(.secondary)
                }
            }
            Divider()
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: w.folder, isDirectory: true))
            } label: {
                Text(folderShown).lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.link)
            .font(.caption)
            .help("Your notes are plain Markdown files in this folder. Click to show it in Finder.")
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var detail: some View {
        if let p = w.current {
            HStack(spacing: 0) {
            VStack(spacing: 0) {
                if showParkingLot {
                    PaperAndParkingLot(path: p)
                } else {
                    WritingEditor(path: p, pane: .paper)
                }
                Divider()
                HStack {
                    if !showParkingLot {
                        Text(Writing.count(w.words) + (w.lotWords > 0 ? " · \(Writing.count(w.lotWords)) in the parking lot (hidden)" : ""))
                    }
                    Spacer()
                    Text(w.status.isEmpty ? "⌘-click a citation to open the paper" : w.status)
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
            .frame(maxWidth: .infinity)
            if showPreview {
                Divider()
                PreviewPane()
                    .frame(maxWidth: .infinity)
            }
            if showReferences {
                Divider()
                SideColumn()
            }
            }
        } else {
            VStack(spacing: 10) {
                Text("Nothing open").font(.title3)
                Text("Pick a note on the left, or start a new one.\nNotes are plain Markdown files in \(folderShown).")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("New Paper") { w.newNote() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Writing with the parking lot showing: the paper on top, its parking lot below, and between them a bar
/// with each half's word count that you drag to move the divider (kept for each paper).
struct PaperAndParkingLot: View {
    let path: String
    @ObservedObject private var w = Writing.shared
    @State private var dragFrom: Double?
    @State private var hovering = false
    private let bar: CGFloat = 26

    var body: some View {
        GeometryReader { g in
            let room = max(Double(g.size.height - bar), 1)
            let top = CGFloat(max(60, min(room - 60, room * w.split(for: path))))
            VStack(spacing: 0) {
                WritingEditor(path: path, pane: .paper)
                    .frame(height: top)
                divider(room: room)
                WritingEditor(path: path, pane: .lot)
                    .overlay {
                        if w.lotEmpty {
                            Text("Parking lot: loose notes and ideas for this paper.\nThey're kept in the same file, below the paper, and aren't counted in its words.")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.tertiary)
                                .padding(24)
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
    }

    private func divider(room: Double) -> some View {
        HStack(spacing: 6) {
            Text("Paper").fontWeight(.semibold)
            Text(Writing.count(w.words)).monospacedDigit()
            Spacer()
            Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 36, height: 4)
            Spacer()
            Text("Parking Lot").fontWeight(.semibold)
            Text(Writing.count(w.lotWords)).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: bar)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside != hovering else { return }
            hovering = inside
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let from = dragFrom ?? w.split(for: path)
                    if dragFrom == nil { dragFrom = from }
                    w.setSplit(from + Double(v.translation.height) / room, for: path)
                }
                .onEnded { _ in
                    dragFrom = nil
                    w.setSplit(w.split(for: path), for: path, save: true)
                }
        )
        .help("The paper above, its parking lot below. Drag to move the divider.")
    }
}

/// The right-hand column in Writing: every paper the open draft cites, most cited first. Click one to open it.
struct ReferencesColumn: View {
    @ObservedObject private var w = Writing.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if w.references.isEmpty {
                Text("Papers you cite with @ appear here, most cited first. Papers cited only in the parking lot are listed below them, under To Use.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                Spacer()
            } else {
                List {
                    ForEach(cited) { r in row(r) }
                    if !toUse.isEmpty {
                        Section {
                            ForEach(toUse) { r in row(r) }
                        } header: {
                            Text("To Use · in the parking lot")
                        }
                    }
                }
            }
        }
    }

    private var cited: [CitedPaper] { w.references.filter { !$0.toUse } }
    private var toUse: [CitedPaper] { w.references.filter { $0.toUse } }

    private func row(_ r: CitedPaper) -> some View {
        ReferenceRow(ref: r)
            .contentShape(Rectangle())
            .onTapGesture { w.openPaper(r.key, page: "") }
    }
}

struct ReferenceRow: View {
    let ref: CitedPaper

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let e = ref.entry {
                    Text(e.shortCite).lineLimit(1).foregroundStyle(ref.toUse ? Color.secondary : Color.primary)
                    Text(e.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text("@" + ref.key).foregroundStyle(.orange).lineLimit(1)
                    Text("Not in library.bib").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if !ref.toUse {
                Text("\(ref.count)×").font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .help(ref.entry == nil ? "@\(ref.key) isn't in library.bib"
              : ref.toUse ? "In the parking lot, not cited in the paper yet. Click to open the paper."
              : "Cited \(ref.count) times. Click to open the paper.")
    }
}

struct WritingRow: View {
    let note: WNote
    let searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(note.title).lineLimit(1)
            Text(searching && !note.snippet.isEmpty ? note.snippet : sub)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(searching ? 2 : 1)
        }
        .padding(.vertical, 2)
    }

    private var sub: String {
        // a paper in its own folder: the folder is the paper, so only what's around it is shown
        let f = (note.folder as NSString).lastPathComponent == note.title ? (note.folder as NSString).deletingLastPathComponent : note.folder
        return (f.isEmpty ? "" : f + " · ") + Library.when(note.modified.timeIntervalSince1970)
    }
}

// MARK: - The note box: #tags and [@key] citations in blue, @ lists papers to cite

/// The text view inside a note box. Typing @ followed by a letter or two lists the papers in library.bib that match
/// (by key, author, title or year) just under the @; ↑ ↓ choose, Return or Tab (or a click) put in a `[@key]` citation,
/// Escape closes the list. The list is a popover, so it always stays on screen.
class NoteNSTextView: NSTextView, NSTableViewDataSource, NSTableViewDelegate {
    /// papers for what's typed after @: the key, and "Author (Year) Title"
    var papers: ((String) -> [(key: String, label: String)])?
    /// a chosen paper goes in as a Pandoc citation [@key], and @ also works after [ ; or -
    var citeMode = true
    var onFocus: ((Bool) -> Void)?
    private var shown: [(key: String, label: String)] = []
    private var popover: NSPopover?
    private var table: NSTableView?
    private let rowHeight: CGFloat = 22

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?(true) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { closeList(); onFocus?(false) }
        return ok
    }

    /// The @word being typed: from an @ that starts a word up to the cursor ("@ghaz"); nil otherwise.
    var atWord: NSRange? {
        let sel = selectedRange()
        guard sel.length == 0, sel.location > 0 else { return nil }
        let ns = string as NSString
        var i = sel.location
        while i > 0 {
            let c = ns.character(at: i - 1)
            if c == 64 {   // @
                if i - 1 > 0 {
                    let before = ns.character(at: i - 2)
                    guard let u = Unicode.Scalar(before),
                          CharacterSet.whitespacesAndNewlines.contains(u) || "(\"'“‘".unicodeScalars.contains(u)
                            || (citeMode && "[;-".unicodeScalars.contains(u)) else { return nil }
                }
                return NSRange(location: i - 1, length: sel.location - (i - 1))
            }
            guard let u = Unicode.Scalar(c), CharacterSet.alphanumerics.contains(u) || u == "-" || u == "_" || u == ":" else { return nil }
            i -= 1
        }
        return nil
    }

    var listShown: Bool { popover?.isShown == true }

    /// Shows, updates or hides the list of papers for the @word being typed.
    func updateList() {
        guard let win = window else { closeList(); return }
        let ns = string as NSString
        guard let w = atWord, w.length > 1, let papers = papers else { closeList(); return }
        let found = papers(ns.substring(with: NSRange(location: w.location + 1, length: w.length - 1)))
        guard !found.isEmpty else { closeList(); return }
        shown = found
        let t = table ?? makeList()
        t.reloadData()
        t.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        t.scrollRowToVisible(0)
        popover?.contentSize = NSSize(width: 470, height: CGFloat(min(found.count, 8)) * (rowHeight + 2) + 8)
        // just under the @
        let onScreen = firstRect(forCharacterRange: NSRange(location: w.location, length: 1), actualRange: nil)
        var r = convert(win.convertFromScreen(onScreen), from: nil)
        if r.width < 1 { r.size.width = 1 }
        if listShown { popover?.positioningRect = r }
        else { popover?.show(relativeTo: r, of: self, preferredEdge: .maxY) }
    }

    func closeList() {
        if listShown { popover?.close() }
        shown = []
    }

    private func makeList() -> NSTableView {
        let t = NSTableView(frame: NSRect(x: 0, y: 0, width: 470, height: 180))
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("paper"))
        col.width = 460
        t.addTableColumn(col)
        t.headerView = nil
        t.rowHeight = rowHeight
        t.refusesFirstResponder = true      // the keyboard stays in the note
        t.dataSource = self
        t.delegate = self
        t.target = self
        t.action = #selector(listClicked(_:))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 470, height: 180))
        scroll.documentView = t
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let vc = NSViewController()
        vc.view = scroll
        let p = NSPopover()
        p.contentViewController = vc
        p.behavior = .applicationDefined
        p.animates = false
        popover = p
        table = t
        return t
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < shown.count else { return nil }
        let f = NSTextField(labelWithString: "")
        let a = NSMutableAttributedString(string: shown[row].label,
                                          attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
        a.append(NSAttributedString(string: "   @" + shown[row].key,
                                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        f.attributedStringValue = a
        f.lineBreakMode = .byTruncatingTail
        return f
    }

    @objc private func listClicked(_ sender: Any?) {
        guard let r = table?.clickedRow, r >= 0 else { return }
        pick(r)
    }

    private func move(_ by: Int) {
        guard let t = table, !shown.isEmpty else { return }
        let r = min(shown.count - 1, max(0, t.selectedRow + by))
        t.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        t.scrollRowToVisible(r)
    }

    /// Puts in a citation of the chosen paper in place of the @word.
    private func pick(_ row: Int) {
        guard row >= 0, row < shown.count else { closeList(); return }
        let choice = shown[row].key
        closeList()
        guard let w = atWord else { return }
        // 2.32: a figure (from @fig:) goes in as @fig:name, without brackets
        let link = choice.hasPrefix("fig:") ? "@" + choice
            : citeMode ? WritingMarkup.citation(choice, in: string, at: w.location) : "[[@\(choice)]]"
        if shouldChangeText(in: w, replacementString: link) {
            replaceCharacters(in: w, with: link)
            didChangeText()
        }
        window?.makeFirstResponder(self)
    }

    override func doCommand(by selector: Selector) {
        if listShown, let t = table {
            switch selector {
            case #selector(moveDown(_:)): move(1); return
            case #selector(moveUp(_:)): move(-1); return
            case #selector(insertNewline(_:)), #selector(insertTab(_:)): pick(max(0, t.selectedRow)); return
            case #selector(cancelOperation(_:)): closeList(); return
            default: break
            }
        }
        super.doCommand(by: selector)
    }
}

struct NoteTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)


    /// Where the #tags and citations are in a text (shown in blue).
    static func blueRanges(_ text: String) -> [NSRange] {
        let m = WritingMarkup.markup(text)
        return Marginalia.tagRanges(in: text) + m.brackets + m.links.map { $0.range }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = NoteNSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = true     // “curly” quotes as you type
        tv.drawsBackground = false
        tv.font = font
        tv.textColor = .textColor
        tv.string = text
        tv.delegate = context.coordinator
        tv.papers = { Library.shared.linkablePapers($0) }
        tv.onFocus = { [weak coordinator = context.coordinator] on in
            coordinator?.hasFocus = on
            DispatchQueue.main.async {
                guard let c = coordinator, c.parent.focused != on else { return }
                c.parent.focused = on
            }
        }
        scroll.documentView = tv
        context.coordinator.textView = tv
        context.coordinator.recolor()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        if tv.string != text && !tv.hasMarkedText() {
            tv.string = text
            context.coordinator.recolor()
        }
        // asked to take the keyboard (a new highlight's note): only when that's new, so a click elsewhere isn't undone
        if focused && !context.coordinator.hasFocus {
            context.coordinator.hasFocus = true
            DispatchQueue.main.async {
                if let w = tv.window, w.firstResponder !== tv { w.makeFirstResponder(tv) }
            }
        } else if !focused {
            context.coordinator.hasFocus = tv.window?.firstResponder === tv
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteTextView
        weak var textView: NoteNSTextView?
        /// whether the text view has the keyboard (kept here at once; the binding follows a moment later)
        var hasFocus = false
        init(_ parent: NoteTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            if parent.text != tv.string { parent.text = tv.string }
            recolor()
            // typing after an @: show the papers that match (the list follows each keystroke)
            tv.updateList()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            // the cursor moved away from the @word: the list goes
            if let tv = textView, tv.listShown { tv.updateList() }
        }

        /// #tags and links blue, everything else in the normal text colour.
        func recolor() {
            guard let tv = textView, let storage = tv.textStorage, !tv.hasMarkedText() else { return }
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes([.font: parent.font, .foregroundColor: NSColor.textColor], range: full)
            for r in NoteTextView.blueRanges(storage.string) where NSMaxRange(r) <= storage.length {
                storage.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: r)
            }
            storage.endEditing()
            tv.typingAttributes = [.font: parent.font, .foregroundColor: NSColor.textColor]
        }
    }
}

extension Library {
    /// Papers to link a note to: library.bib entries whose key, authors, title or year begin with each typed word.
    /// Those whose key starts with the first word come first.
    func linkablePapers(_ query: String, limit: Int = 12) -> [(key: String, label: String)] {
        let words = BibIndex.fold(query).split(separator: " ").map(String.init)
        guard let first = words.first else { return [] }
        let b = bib
        var byKey: [Int] = [], others: [Int] = []
        for (i, e) in b.entries.enumerated() where e.inLibrary && i < b.searchBlobs.count {
            guard Library.entryMatches(b.searchBlobs[i], words) else { continue }
            if e.key.lowercased().hasPrefix(first) { byKey.append(i) } else { others.append(i) }
            if byKey.count >= limit { break }
        }
        return (byKey + others).prefix(limit).map { i -> (key: String, label: String) in
            let e = b.entries[i]
            var title = e.title.replacingOccurrences(of: "\n", with: " ")
            if title.count > 70 { title = String(title.prefix(67)) + "…" }
            return (key: e.key, label: "\(e.shortCite)  \(title)")
        }
    }
}

// MARK: - Adding papers and books (DOI / arXiv / ISBN lookup)

enum EntryKind: String, CaseIterable, Identifiable {
    case article, inproceedings, book, incollection, thesis, online, misc
    var id: String { rawValue }
    var label: String {
        switch self {
        case .article: return "Journal article"
        case .inproceedings: return "Conference paper"
        case .book: return "Book"
        case .incollection: return "Book chapter"
        case .thesis: return "Thesis"
        case .online: return "Web page"
        case .misc: return "Other"
        }
    }
    var bibType: String { self == .thesis ? "phdthesis" : rawValue }
    /// label for the "published in" field (nil = not shown)
    var containerLabel: String? {
        switch self {
        case .article: return "Journal"
        case .inproceedings: return "Proceedings / conference"
        case .incollection: return "Book title"
        case .thesis: return "University"
        case .online: return "Website"
        case .misc: return "Published in"
        case .book: return nil
        }
    }
}

/// Finding identifiers in text and fetching citation details from public services.
enum Lookup {
    static let userAgent = "PDFSearch/2.1 (https://github.com/seth-thorn/pdf-search)"

    static func doi(in s: String) -> String? {
        guard let r = s.range(of: "10\\.[0-9]{4,9}/[^\\s\"<>]+", options: .regularExpression) else { return nil }
        var d = String(s[r])
        while let last = d.last, ".,;:)]}'".contains(last) { d.removeLast() }
        return d
    }
    static func arxiv(in s: String) -> String? {
        let patterns = ["arxiv\\.org/(?:abs|pdf)/([0-9]{4}\\.[0-9]{4,5})", "arXiv:\\s?([0-9]{4}\\.[0-9]{4,5})", "^\\s*([0-9]{4}\\.[0-9]{4,5})(v[0-9]+)?\\s*$"]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
               let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               let r = Range(m.range(at: 1), in: s) { return String(s[r]) }
        }
        return nil
    }
    /// An ISBN typed on its own ("978-0-415-99873-4", "ISBN 0415998735").
    static func isbn(in s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("isbn") { t = String(t.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: ":-–  ")) }
        guard t.range(of: "^[0-9Xx\\- ]+$", options: .regularExpression) != nil else { return nil }
        let digits = t.filter { $0.isNumber || $0 == "X" || $0 == "x" }
        return (digits.count == 10 || digits.count == 13) ? digits.uppercased() : nil
    }
    /// An ISBN printed in a book's front matter.
    static func isbnInText(_ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "ISBN(?:-1[03])?:?\\s*((?:97[89][\\- ]?)?[0-9][0-9\\- ]{7,14}[0-9Xx])"),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return isbn(in: String(s[r]))
    }

    static func kind(_ t: String) -> EntryKind {
        switch t {
        case "article-journal", "journal-article", "article-magazine", "article-newspaper": return .article
        case "paper-conference", "proceedings-article": return .inproceedings
        case "book", "monograph", "edited-book", "reference-book": return .book
        case "chapter", "book-chapter", "book-section", "book-part", "entry", "entry-encyclopedia": return .incollection
        case "thesis", "dissertation": return .thesis
        case "webpage", "post-weblog", "post": return .online
        default: return .misc
        }
    }

    static func getJSON(_ url: URL, accept: String = "application/json") async throws -> Any {
        var req = URLRequest(url: url)
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "Lookup", code: (resp as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: "nothing found"])
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// Citation details for a DOI (works for Crossref, DataCite/Zenodo and arXiv DOIs).
    static func csl(doi: String) async throws -> [String: Any] {
        let enc = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? doi
        guard let url = URL(string: "https://doi.org/" + enc),
              let j = try await getJSON(url, accept: "application/vnd.citationstyles.csl+json") as? [String: Any]
        else { throw NSError(domain: "Lookup", code: 0, userInfo: [NSLocalizedDescriptionKey: "nothing found"]) }
        return j
    }

    /// Best Crossref match for a title (or any citation text).
    static func crossref(search: String) async throws -> [String: Any]? {
        var c = URLComponents(string: "https://api.crossref.org/works")!
        c.queryItems = [URLQueryItem(name: "query.bibliographic", value: search), URLQueryItem(name: "rows", value: "1")]
        guard let url = c.url, let j = try await getJSON(url) as? [String: Any],
              let msg = j["message"] as? [String: Any], let items = msg["items"] as? [[String: Any]] else { return nil }
        return items.first
    }

    struct Book { var title = "", authors: [String] = [], publisher = "", place = "", year = "" }

    /// Book details for an ISBN: Open Library first, then Google Books.
    static func book(isbn: String) async -> Book? {
        func year(_ s: String) -> String { s.range(of: "[0-9]{4}", options: .regularExpression).map { String(s[$0]) } ?? "" }
        if let url = URL(string: "https://openlibrary.org/api/books?bibkeys=ISBN:\(isbn)&format=json&jscmd=data"),
           let j = try? await getJSON(url) as? [String: Any], let d = j["ISBN:\(isbn)"] as? [String: Any] {
            var b = Book()
            b.title = (d["title"] as? String) ?? ""
            if let sub = d["subtitle"] as? String, !sub.isEmpty { b.title += ": " + sub }
            b.authors = ((d["authors"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
            b.publisher = ((d["publishers"] as? [[String: Any]])?.first?["name"] as? String) ?? ""
            b.place = ((d["publish_places"] as? [[String: Any]])?.first?["name"] as? String) ?? ""
            b.year = year((d["publish_date"] as? String) ?? "")
            if !b.title.isEmpty { return b }
        }
        if let url = URL(string: "https://www.googleapis.com/books/v1/volumes?q=isbn:\(isbn)"),
           let j = try? await getJSON(url) as? [String: Any],
           let v = (j["items"] as? [[String: Any]])?.first?["volumeInfo"] as? [String: Any] {
            var b = Book()
            b.title = (v["title"] as? String) ?? ""
            if let sub = v["subtitle"] as? String, !sub.isEmpty { b.title += ": " + sub }
            b.authors = (v["authors"] as? [String]) ?? []
            b.publisher = (v["publisher"] as? String) ?? ""
            b.year = year((v["publishedDate"] as? String) ?? "")
            if !b.title.isEmpty { return b }
        }
        return nil
    }

    /// "Kim Cascone" → "Cascone, Kim" (names that already have a comma are kept)
    static func lastFirst(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.contains(",") { return n }
        var parts = n.split(separator: " ").map(String.init)
        guard parts.count > 1 else { return n }
        let last = parts.removeLast()
        return last + ", " + parts.joined(separator: " ")
    }

    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
        t = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // ALL-CAPS titles from some publishers → Title Case
        if t.count > 12, t == t.uppercased(), t.contains(where: { $0.isLetter }) { t = t.capitalized }
        return t
    }

    /// What the first pages of a PDF tell us: an identifier, or a title to search for.
    struct Scan { var doi: String?; var arxiv: String?; var isbn: String?; var title: String? }

    static func scan(_ url: URL) -> Scan {
        var out = Scan()
        guard let doc = PDFDocument(url: url) else { return out }
        var text = ""
        for i in 0..<min(2, doc.pageCount) { text += (doc.page(at: i)?.string ?? "") + "\n" }
        let attrs = doc.documentAttributes ?? [:]
        let subject = (attrs[PDFDocumentAttribute.subjectAttribute] as? String) ?? ""
        out.doi = doi(in: subject) ?? doi(in: text)
        out.arxiv = arxiv(in: text)
        if out.doi == nil && out.arxiv == nil {
            var front = text
            if doc.pageCount > 2 {
                for i in 2..<min(8, doc.pageCount) { front += (doc.page(at: i)?.string ?? "") + "\n" }
            }
            out.isbn = isbnInText(front)
        }
        // a usable title: the PDF's own title if it looks real, else the first substantial line of page 1
        let meta = ((attrs[PDFDocumentAttribute.titleAttribute] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        let junk = ["microsoft", "untitled", ".doc", ".pdf", ".tex", "word -", "layout"]
        if meta.count > 15, meta.split(separator: " ").count >= 3, !junk.contains(where: { meta.lowercased().contains($0) }) {
            out.title = meta
        } else if let line = (doc.page(at: 0)?.string ?? "").components(separatedBy: .newlines)
                    .map({ $0.trimmingCharacters(in: .whitespaces) })
                    .first(where: { $0.split(separator: " ").count >= 4 && $0.count < 200 }) {
            out.title = line
        }
        return out
    }
}

/// The state behind the Add card. (Its async methods run on the main thread, since they update the card.)
final class AddPaperModel: ObservableObject {
    @Published var file: URL?           // for a web page: its PDF, once saved
    let web: Bool                       // Add Web Page…
    @Published var captured = false     // the PDF is a page saved (or downloaded) from the web
    @Published var urldate = ""
    private var lastText = ""
    @Published var status = ""
    @Published var busy = false
    @Published var lookupText = ""
    @Published var kind: EntryKind = .article
    @Published var authors = ""        // "Cascone, Kim; Menkman, Rosa"
    @Published var editors = ""
    @Published var title = ""
    @Published var year = ""
    @Published var container = ""      // journal / proceedings / book title / university
    @Published var publisher = ""
    @Published var place = ""
    @Published var volume = ""
    @Published var issue = ""
    @Published var pages = ""
    @Published var doi = ""
    @Published var isbn = ""
    @Published var url = ""
    @Published var move = true
    private var started = false

    init(file: URL?, web: Bool = false) {
        self.file = file
        self.web = web
        if web { kind = .online } else if file == nil { kind = .book }
    }

    var fileInLibrary: Bool {
        guard let f = file?.standardizedFileURL.path else { return false }
        return f.hasPrefix(Paths.libraryFolder + "/")
    }

    @MainActor
    func start() async {
        guard !started else { return }
        started = true
        guard let f = file else {
            status = web ? "Paste the web page’s address above."
                         : "Type the ISBN (or a DOI) and press Look Up, or fill in the details by hand."
            return
        }
        await readPDF(f)
    }

    @MainActor
    private func readPDF(_ f: URL) async {
        busy = true
        status = "Reading the PDF…"
        let found = await Task.detached { Lookup.scan(f) }.value
        busy = false
        if let d = found.doi {
            lookupText = d
            await lookUp()
        } else if let a = found.arxiv {
            lookupText = "arXiv:" + a
            await lookUp()
        } else if let i = found.isbn {
            lookupText = i
            await lookUp()
        } else if let t = found.title {
            lookupText = t
            await lookUp(titleSearch: true)
        } else {
            status = "No DOI found in the PDF. Paste a DOI, ISBN or arXiv ID above, or fill in the details by hand."
        }
    }

    @MainActor
    func lookUp(titleSearch: Bool = false) async {
        let s = lookupText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            if WebPage.shouldCapture(s, webCard: web), let u = WebPage.webURL(s) {
                await capture(u)
            } else if let d = Lookup.doi(in: s) {
                status = "Looking up DOI \(d)…"
                apply(try await Lookup.csl(doi: d))
                status = "Found on doi.org. Check the details, then Add to Library."
            } else if let a = Lookup.arxiv(in: s) {
                status = "Looking up arXiv \(a)…"
                apply(try await Lookup.csl(doi: "10.48550/arXiv." + a))
                if container.isEmpty { container = "arXiv preprint arXiv:\(a)" }
                status = "Found on arXiv. Check the details, then Add to Library."
            } else if let i = Lookup.isbn(in: s) {
                status = "Looking up ISBN \(i)…"
                if let b = await Lookup.book(isbn: i) {
                    applyBook(b, isbn: i)
                    status = kind == .incollection
                        ? "Book details filled in. Add the chapter's title, author(s) and pages."
                        : "Found the book. Check the details, then Add to Library."
                } else {
                    status = "No book found for ISBN \(i). Fill in the details by hand."
                }
            } else {
                status = "Searching Crossref for “\(s.prefix(60))”…"
                if let item = try await Lookup.crossref(search: s) {
                    apply(item)
                    status = (titleSearch ? "No DOI in the PDF, so this is Crossref's best match for its title. " : "Crossref's best match. ")
                        + "Make sure it's the right paper!"
                } else {
                    status = "Nothing found. Fill in the details by hand."
                }
            }
        } catch {
            status = "Lookup didn't work (\(error.localizedDescription)). Check the internet connection, or fill in the details by hand."
        }
    }

    /// Pasting a web address on the Add Web Page card starts at once.
    @MainActor
    func textChanged(_ new: String) {
        defer { lastText = new }
        guard web, !busy, new.count - lastText.count > 8, WebPage.webURL(new) != nil else { return }
        Task { await lookUp() }
    }

    /// A web page: saved as a PDF in reader view, with the details the page gives.
    @MainActor
    private func capture(_ u: URL) async {
        if u.pathExtension.lowercased() == "pdf" { await download(u); return }
        do {
            let c = try await WebCapture.capture(u) { [weak self] in self?.status = $0 }
            let d = c.details
            file = c.pdf
            captured = true
            move = true
            kind = .online
            title = d.title
            authors = d.authors.joined(separator: "; ")
            year = d.year
            container = d.site
            url = d.url
            urldate = WebPage.isoDay(Date())
            editors = ""; publisher = ""; place = ""; volume = ""; issue = ""; pages = ""; isbn = ""; doi = ""
            var note = "Saved the page as a PDF (\(c.pages) \(c.pages == 1 ? "page" : "pages"))."
            if !d.doi.isEmpty, let j = try? await Lookup.csl(doi: d.doi) {
                apply(j)
                url = d.url
                note += " Its DOI gave the details."
            } else if d.authors.isEmpty {
                note += " No author was found on the page."
            }
            status = note + " Check the details, then Add to Library."
        } catch {
            status = "Couldn’t save the page: \(error.localizedDescription)"
        }
    }

    /// An address that is a PDF: download it, then treat it like a dropped PDF.
    @MainActor
    private func download(_ u: URL) async {
        status = "Downloading the PDF…"
        do {
            var req = URLRequest(url: u)
            req.setValue(Lookup.userAgent, forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 60
            let (tmp, resp) = try await URLSession.shared.download(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
            let out = try WebCapture.folder().appendingPathComponent(UUID().uuidString + ".pdf")
            try FileManager.default.moveItem(at: tmp, to: out)
            guard code < 400, PDFDocument(url: out) != nil else {
                status = "That address didn’t give a PDF (\(code))."
                return
            }
            file = out
            captured = true
            move = true
            kind = .article
            await readPDF(out)
            if doi.isEmpty && url.isEmpty { url = WebPage.cleanURL(u).absoluteString }
        } catch {
            status = "Couldn’t download the PDF: \(error.localizedDescription)"
        }
    }

    private func apply(_ j: [String: Any]) {
        func str(_ k: String) -> String {
            if let s = j[k] as? String { return Lookup.clean(s) }
            if let a = j[k] as? [String], let f = a.first { return Lookup.clean(f) }
            if let n = j[k] as? NSNumber { return n.stringValue }
            return ""
        }
        func names(_ k: String) -> String {
            ((j[k] as? [[String: Any]]) ?? []).compactMap { p -> String? in
                if let fam = p["family"] as? String {
                    let given = (p["given"] as? String) ?? ""
                    return given.isEmpty ? fam : "\(fam), \(given)"
                }
                if let lit = (p["literal"] as? String) ?? (p["name"] as? String) { return Lookup.lastFirst(lit) }
                return nil
            }.joined(separator: "; ")
        }
        kind = Lookup.kind(str("type"))
        title = str("title")
        let sub = str("subtitle")
        if !sub.isEmpty && !title.lowercased().contains(sub.lowercased()) { title += ": " + sub }
        authors = names("author")
        editors = names("editor")
        year = ""
        for k in ["issued", "published-print", "published-online", "published", "created"] {
            if let d = j[k] as? [String: Any], let parts = d["date-parts"] as? [[Any]], let y = parts.first?.first {
                let ys = "\(y)"
                if ys.count == 4 { year = ys; break }
            }
        }
        container = str("container-title")
        publisher = str("publisher")
        place = str("publisher-place")
        volume = str("volume")
        issue = str("issue")
        pages = str("page")
        doi = str("DOI")
        isbn = str("ISBN")
        url = doi.isEmpty ? str("URL") : ""
        if kind == .thesis && container.isEmpty { container = publisher; publisher = "" }
    }

    private func applyBook(_ b: Lookup.Book, isbn i: String) {
        let names = b.authors.map(Lookup.lastFirst).joined(separator: "; ")
        if kind == .incollection {
            container = b.title
            editors = names
        } else {
            kind = .book
            title = b.title
            authors = names
        }
        publisher = b.publisher
        place = b.place
        year = b.year
        isbn = i
        doi = ""
    }

    var firstLastName: String {
        let lead = authors.isEmpty ? editors : authors
        let first = lead.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return BibEntry.lastName(first)
    }

    func key(existing: Set<String>) -> String {
        CiteKey.make(lastName: firstLastName, year: year, title: title, existing: existing)
    }

    /// The BibTeX fields for the chosen type.
    var fields: [String: String] {
        func people(_ s: String) -> String {
            s.components(separatedBy: CharacterSet(charactersIn: ";\n")).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " and ")
        }
        var f: [String: String] = ["title": title, "year": year]
        if !authors.isEmpty { f["author"] = people(authors) }
        switch kind {
        case .article:
            f["journal"] = container; f["volume"] = volume; f["number"] = issue; f["pages"] = pages
        case .inproceedings:
            f["booktitle"] = container; f["pages"] = pages; f["publisher"] = publisher; f["address"] = place
        case .book:
            f["publisher"] = publisher; f["address"] = place; f["isbn"] = isbn
            if !editors.isEmpty && authors.isEmpty { f["editor"] = people(editors) }
        case .incollection:
            f["booktitle"] = container; f["editor"] = people(editors); f["publisher"] = publisher
            f["address"] = place; f["pages"] = pages; f["isbn"] = isbn
        case .thesis:
            f["school"] = container
        case .online:
            f["organization"] = container
            if !url.isEmpty { f["url"] = url; f["urldate"] = urldate.isEmpty ? WebPage.isoDay(Date()) : urldate }
        case .misc:
            f["howpublished"] = container
        }
        if !doi.isEmpty { f["doi"] = doi } else if !url.isEmpty { f["url"] = url }
        return f.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// The Add to Library card: what was found, editable, then one button.
struct AddPaperView: View {
    @EnvironmentObject var lib: Library
    @StateObject private var m: AddPaperModel

    init(file: URL?, web: Bool = false) {
        _m = StateObject(wrappedValue: AddPaperModel(file: file, web: web))
    }

    var key: String { m.key(existing: lib.bib.libraryKeys) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(m.web ? "Add a Web Page" : m.file == nil ? "Add a Book or Chapter" : "Add to Library").font(.title2.weight(.semibold))
                Spacer()
                if m.captured, let host = URL(string: m.url)?.host {
                    Text(host).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .trailing)
                } else if let f = m.file {
                    Text(f.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .trailing)
                }
            }
            HStack(spacing: 8) {
                TextField(m.web ? "Web page address (https://…)" : "DOI, ISBN, arXiv ID, title or web address", text: $m.lookupText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !m.busy { Task { await m.lookUp() } } }
                    .onChange(of: m.lookupText) { m.textChanged($0) }
                Button("Look Up") { Task { await m.lookUp() } }
                    .disabled(m.busy || m.lookupText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 8) {
                if m.busy { ProgressView().controlSize(.small) }
                Text(m.status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 20, alignment: .leading)

            Form {
                Picker("Type", selection: $m.kind) {
                    ForEach(EntryKind.allCases) { Text($0.label).tag($0) }
                }
                TextField("Author(s)", text: $m.authors, prompt: Text("Last, First; Last, First"))
                if m.kind == .incollection || m.kind == .book {
                    TextField(m.kind == .book ? "Editor(s)" : "Book editor(s)", text: $m.editors, prompt: Text("Last, First; Last, First"))
                }
                TextField(m.kind == .incollection ? "Chapter title" : "Title", text: $m.title)
                TextField("Year", text: $m.year)
                if let label = m.kind.containerLabel {
                    TextField(label, text: $m.container)
                }
                if m.kind == .article {
                    HStack {
                        TextField("Volume", text: $m.volume)
                        TextField("Issue", text: $m.issue)
                    }
                }
                if [.article, .inproceedings, .incollection].contains(m.kind) {
                    TextField("Pages", text: $m.pages, prompt: Text("e.g. 12–34"))
                }
                if [.book, .incollection, .inproceedings].contains(m.kind) {
                    TextField("Publisher", text: $m.publisher)
                    TextField("Place", text: $m.place)
                }
                if [.book, .incollection].contains(m.kind) {
                    TextField("ISBN", text: $m.isbn)
                }
                TextField("DOI", text: $m.doi)
                if m.doi.isEmpty || m.kind == .online { TextField("URL", text: $m.url) }
            }
            .formStyle(.grouped)
            .frame(minHeight: 300)

            HStack(spacing: 6) {
                Text("Citation key").foregroundStyle(.secondary)
                Text("@" + key).font(.body.monospaced()).textSelection(.enabled)
            }
            if m.file != nil && !m.fileInLibrary && !m.captured {
                Toggle("Move the PDF into Papers/Library (uncheck to copy it instead)", isOn: $m.move)
                    .font(.callout)
            }
            HStack {
                Text(m.file == nil ? (m.web && m.title.isEmpty ? "The page is saved as a PDF, in reader view." : "Added to library.bib (no PDF).")
                     : "Saved as Papers/Library/\(key).pdf and added to library.bib.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { lib.addRequest = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Add to Library") {
                    if lib.addToLibrary(type: m.kind.bibType, key: key, fields: m.fields, file: m.file, move: m.move) {
                        lib.addRequest = nil
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(m.title.trimmingCharacters(in: .whitespaces).isEmpty || m.busy)
            }
        }
        .padding(20)
        .frame(width: 600)
        .task { await m.start() }
    }
}

// MARK: - Web pages (Add Web Page…: the article in reader view, saved as a PDF)

/// What a web page says about itself, and the clean reader-view page made from it.
/// (No Apple frameworks here, so it can be tested anywhere; WebCapture does the browsing and printing.)
enum WebPage {
    /// A web address pasted on the Add card: http(s)://… or www.…
    static func webURL(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: { $0.isWhitespace }) else { return nil }
        if t.lowercased().hasPrefix("www.") { t = "https://" + t }
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = u.host, host.contains(".") else { return nil }
        return u
    }

    /// Should this address be saved as a page? doi.org links and arXiv go to their own lookups instead;
    /// elsewhere a DOI in the address is looked up, unless the card is Add Web Page.
    static func shouldCapture(_ s: String, webCard: Bool) -> Bool {
        guard let u = webURL(s) else { return false }
        if (u.host ?? "").lowercased().hasSuffix("doi.org") || (u.host ?? "").lowercased().hasSuffix("arxiv.org") { return false }
        return webCard || Lookup.doi(in: s) == nil
    }

    /// The address without tracking bits (utm_…, fbclid…) or a #fragment.
    static func cleanURL(_ u: URL) -> URL {
        guard var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u }
        c.fragment = nil
        if let q = c.queryItems {
            let junk: Set<String> = ["fbclid", "gclid", "mc_cid", "mc_eid", "ref_src", "igshid", "si"]
            let kept = q.filter { !($0.name.lowercased().hasPrefix("utm_") || junk.contains($0.name.lowercased())) }
            c.queryItems = kept.isEmpty ? nil : kept
        }
        return c.url ?? u
    }

    struct Details {
        var title = ""
        var authors: [String] = []      // "Last, First"
        var date = ""                   // as the page gives it
        var year = ""
        var site = ""
        var url = ""
        var doi = ""
        var lang = ""
        var dir = ""
        var content = ""                // the article, as HTML (from Readability)
    }

    /// Reads what WebCapture.script returned. nil when Readability found no article.
    static func details(json: String, fallbackURL: URL) -> Details? {
        guard let data = json.data(using: .utf8),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func str(_ k: String, _ d: [String: Any]) -> String {
            ((d[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func list(_ k: String, _ d: [String: Any]) -> [String] {
            ((d[k] as? [Any]) ?? []).compactMap { $0 as? String }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        func first(_ xs: [String]) -> String { xs.first { !$0.isEmpty } ?? "" }
        guard let art = j["article"] as? [String: Any], !str("content", art).isEmpty else { return nil }
        let ld = (j["ld"] as? [String: Any]) ?? [:]
        var d = Details()
        d.content = str("content", art).replacingOccurrences(of: " loading=\"lazy\"", with: "")
        d.lang = str("lang", art)
        d.dir = str("dir", art)

        // the address: the page's own canonical one if it's on the same site, else where we ended up
        let here = URL(string: str("url", j)) ?? fallbackURL
        var page = here
        if let canon = URL(string: str("canonical", j)), ["http", "https"].contains(canon.scheme?.lowercased() ?? ""),
           let a = canon.host?.lowercased(), let b = here.host?.lowercased(),
           a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a) {
            page = canon
        }
        d.url = cleanURL(page).absoluteString

        var host = (page.host ?? "").lowercased()
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        d.site = first([str("siteName", j), str("siteName", art), str("publisher", ld), host])
        d.title = tidyTitle(first([str("citationTitle", j), str("headline", ld), str("title", art), str("ogTitle", j), str("docTitle", j)]),
                            site: d.site)

        // authors: scholarly tags first, then the page's structured data, then its byline
        var names = list("citationAuthors", j)
        if names.isEmpty { names = list("authors", ld) }
        if names.isEmpty { names = list("dcCreators", j) }
        if names.isEmpty { names = list("authorMeta", j).filter { !$0.contains("://") && !$0.hasPrefix("@") }.flatMap(people) }
        if names.isEmpty { names = people(str("byline", art)) }
        var seen = Set<String>()
        d.authors = names.map(tidyName).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }

        d.date = first([str("citationDate", j), str("date", ld), str("published", j), str("publishedTime", art)])
        d.year = d.date.range(of: "(19|20)[0-9]{2}", options: .regularExpression).map { String(d.date[$0]) } ?? ""
        d.doi = Lookup.doi(in: str("citationDOI", j)) ?? ""
        return d
    }

    /// "Noise and Failure | Test Site" → "Noise and Failure"
    static func tidyTitle(_ t: String, site: String) -> String {
        var s = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !site.isEmpty else { return s }
        for sep in [" | ", " - ", " – ", " — ", " · ", " :: "] {
            if s.lowercased().hasSuffix((sep + site).lowercased()) { s = String(s.dropLast(sep.count + site.count)); break }
        }
        return s
    }

    /// Names in a byline: "By Rosa Menkman and Kim Cascone | Staff" → ["Rosa Menkman", "Kim Cascone"]
    static func people(_ byline: String) -> [String] {
        var t = byline.replacingOccurrences(of: "\n", with: " ")
        for sep in [" | ", " · ", " — ", " – ", "\t"] {
            if let r = t.range(of: sep) { t = String(t[..<r.lowerBound]) }
        }
        t = t.replacingOccurrences(of: "^\\s*((written|words|text|story|posted)\\s+)?by[:\\s]+", with: "",
                                   options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "\\s*(,|;|\\band\\b|&)\\s*", with: "\u{1}", options: [.regularExpression, .caseInsensitive])
        let roles = ["staff", "editor", "writer", "reporter", "correspondent", "contributor", "updated", "published",
                     "minute", "read", "team", "desk", "news", "photo", "illustration"]
        return t.components(separatedBy: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { p in
            let words = p.split(separator: " ")
            let lower = p.lowercased()
            return (2...5).contains(words.count) && !p.contains(where: { $0.isNumber })
                && !roles.contains(where: { lower.contains($0) })
                && words.contains(where: { $0.first?.isUppercase ?? false })
        }
    }

    /// "ROSA MENKMAN" → "Menkman, Rosa"; "Menkman, Rosa" stays.
    static func tidyName(_ n: String) -> String {
        var s = n.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if s.count > 3, s == s.uppercased(), s.contains(where: { $0.isLetter }) { s = s.capitalized }
        return Lookup.lastFirst(s)
    }

    /// "Menkman, Rosa" → "Rosa Menkman", for the page heading.
    static func displayName(_ n: String) -> String {
        let parts = n.components(separatedBy: ", ")
        return parts.count == 2 ? parts[1] + " " + parts[0] : n
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// "2026-12-01"
    static func isoDay(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// "1 December 2026" (the reader's own long date style)
    static func longDay(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .none
        return f.string(from: d)
    }

    /// The page's own date, written out when it's a full date ("2011-03-04T…" → "4 March 2011").
    static func shownDate(_ raw: String, year: String) -> String {
        let raw = raw.replacingOccurrences(of: "/", with: "-")       // citation tags often write 2011/03/04
        if let r = raw.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}", options: .regularExpression) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            if let d = f.date(from: String(raw[r])) { return longDay(d) }
        }
        return year
    }

    /// The article as a clean page, like Safari's Reader: heading, byline, where it came from and when, then the text.
    static func readerHTML(_ d: Details, captured: Date) -> String {
        let when = shownDate(d.date, year: d.year)
        var head = "<header>"
        if !d.site.isEmpty { head += "<p class=\"site\">\(escape(d.site))</p>" }
        head += "<h1 class=\"title\">\(escape(d.title))</h1>"
        if !d.authors.isEmpty { head += "<p class=\"byline\">\(escape(d.authors.map(displayName).joined(separator: ", ")))</p>" }
        var source: [String] = []
        if !when.isEmpty { source.append(escape(when)) }
        source.append("<a href=\"\(escape(d.url))\">\(escape(d.url))</a>")
        head += "<p class=\"source\">\(source.joined(separator: " · "))<br>Saved \(escape(longDay(captured)))</p></header>"
        let lang = d.lang.isEmpty ? "" : " lang=\"\(escape(d.lang))\""
        let dir = d.dir.isEmpty ? "" : " dir=\"\(escape(d.dir))\""
        return """
        <!DOCTYPE html>
        <html\(lang)\(dir)><head><meta charset="utf-8"><title>\(escape(d.title))</title>
        <style>\(css)</style></head>
        <body><article>\(head)
        <div class="content">\(d.content)</div>
        </article></body></html>
        """
    }

    static let css = """
    html { -webkit-text-size-adjust: none; }
    body { margin: 0; color: #111; background: #fff;
           font: 11.5pt/1.55 "New York", "Iowan Old Style", Georgia, serif; }
    @media screen { body { padding: 48px 56px; } }
    header { margin: 0 0 1.4em; padding: 0 0 1em; border-bottom: 0.5pt solid #bbb; }
    .site { font: 600 8.5pt/1.3 -apple-system, "Helvetica Neue", sans-serif; letter-spacing: .05em;
            text-transform: uppercase; color: #666; margin: 0 0 .6em; }
    h1.title { font-size: 21pt; line-height: 1.2; margin: 0 0 .4em; }
    .byline { font-size: 12pt; margin: 0 0 .4em; }
    .source { font: 8.5pt/1.45 -apple-system, "Helvetica Neue", sans-serif; color: #666; margin: 0; overflow-wrap: anywhere; }
    .source a { color: #666; }
    .content h1, .content h2, .content h3, .content h4, .content h5 { line-height: 1.25; margin: 1.3em 0 .5em;
            break-after: avoid; page-break-after: avoid; }
    .content h1 { font-size: 17pt; } .content h2 { font-size: 15pt; } .content h3 { font-size: 13pt; }
    .content h4, .content h5 { font-size: 11.5pt; }
    p { margin: 0 0 .8em; orphans: 3; widows: 3; }
    a { color: #1a4f8b; text-decoration: none; }
    img, svg, video { max-width: 100%; height: auto; }
    figure { margin: 1em 0; break-inside: avoid; page-break-inside: avoid; }
    figure img, p > img:only-child { display: block; margin: 0 auto; max-height: 8in; object-fit: contain; }
    figcaption { font: 9pt/1.4 -apple-system, "Helvetica Neue", sans-serif; color: #555; margin-top: .4em; }
    blockquote { margin: 1em 0; padding: 0 0 0 1em; border-left: 2pt solid #ccc; color: #333; }
    pre, code, kbd { font: 9pt/1.4 Menlo, monospace; }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; background: #f4f4f4; padding: .6em .8em; break-inside: avoid; }
    table { border-collapse: collapse; font-size: 9.5pt; margin: 1em 0; max-width: 100%; }
    td, th { border: 0.5pt solid #ccc; padding: 3pt 5pt; vertical-align: top; }
    ul, ol { padding-left: 1.6em; } li { margin: 0 0 .3em; }
    hr { border: 0; border-top: 0.5pt solid #ccc; margin: 1.5em 0; }
    """
}

/// Add Web Page…: opens the page out of sight, finds the article with Mozilla's Readability (the code behind
/// Firefox's Reader View, bundled in the app as Readability.js), lays it out as a clean page and prints it to a PDF.
/// A saved page has no page numbers, so its PDF is marked (Creator and Keywords) and cited without them.
final class WebCapture: NSObject, WKNavigationDelegate {
    static let creator = "PDF Search web capture"

    struct Capture {
        let pdf: URL
        let details: WebPage.Details
        let pages: Int
        let paged: Bool         // false = printing didn't work, so it's one long page
    }

    enum Failure: LocalizedError {
        case noReadability, noArticle, noPDF
        var errorDescription: String? {
            switch self {
            case .noReadability: return "Readability.js is missing from the app. Build it again with build.sh."
            case .noArticle: return "no article was found on the page. If it needs a sign-in, open it in your browser, choose File ▸ Export as PDF, and drag that PDF here."
            case .noPDF: return "the PDF couldn't be made."
            }
        }
    }

    /// Is this PDF a saved web page? (Then it has no page numbers to cite.)
    static func isCapture(_ doc: PDFDocument?) -> Bool {
        guard let a = doc?.documentAttributes else { return false }
        if (a[PDFDocumentAttribute.creatorAttribute] as? String) == creator { return true }
        return a[PDFDocumentAttribute.keywordsAttribute].map { String(describing: $0).contains(creator) } ?? false
    }

    /// Where pages wait between being saved and Add to Library (which moves them into Papers/Library).
    static func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("PDF Search web pages", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Saves the page at `url`. `html`, if given, is used instead of fetching the page (the self-test).
    @MainActor
    static func capture(_ url: URL, html: String? = nil, progress: @escaping (String) -> Void) async throws -> Capture {
        guard let r = Bundle.main.url(forResource: "Readability", withExtension: "js"),
              let readability = try? String(contentsOf: r, encoding: .utf8) else { throw Failure.noReadability }
        let job = WebCapture()
        defer { job.done() }
        return try await job.run(url, html: html, readability: readability, progress: progress)
    }

    private let window: NSWindow
    private var waiting: CheckedContinuation<Void, Error>?
    private var loadGen = 0
    private var printed: CheckedContinuation<Bool, Never>?

    private override init() {
        // an invisible window off the screen: the page has to be in a window to be printed
        window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 760, height: 1000),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
    }

    private func done() {
        (window.contentView as? WKWebView)?.stopLoading()
        window.contentView = nil
        window.close()
    }

    private static func webView(javaScript: Bool) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()                         // nothing kept: no cookies, no history
        c.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        c.defaultWebpagePreferences.allowsContentJavaScript = javaScript
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 1000), configuration: c)
    }

    @MainActor
    private func run(_ url: URL, html: String?, readability: String, progress: @escaping (String) -> Void) async throws -> Capture {
        progress("Opening the page…")
        let page = WebCapture.webView(javaScript: true)
        page.navigationDelegate = self
        window.contentView = page
        window.orderBack(nil)
        try await load(timeout: 30) {
            if let h = html { page.loadHTMLString(h, baseURL: url) } else { page.load(URLRequest(url: url, timeoutInterval: 30)) }
        }
        if html == nil { try? await Task.sleep(nanoseconds: 1_500_000_000) }    // pages that fill themselves in after loading

        progress("Finding the article…")
        _ = try await evaluate(readability + "\n;'ok'", in: page)
        let json = try await evaluate(WebCapture.script, in: page)
        guard let d = WebPage.details(json: json, fallbackURL: page.url ?? url) else { throw Failure.noArticle }
        page.stopLoading()

        progress("Making the PDF…")
        let render = WebCapture.webView(javaScript: false)                   // the article's own scripts never run
        render.navigationDelegate = self
        window.contentView = render
        try await load(timeout: 30) {
            render.loadHTMLString(WebPage.readerHTML(d, captured: Date()), baseURL: URL(string: d.url) ?? url)
        }
        let out = try WebCapture.folder().appendingPathComponent(UUID().uuidString + ".pdf")
        var doc: PDFDocument?
        var paged = true
        if await printPDF(render, to: out), let p = PDFDocument(url: out), WebCapture.hasText(p) { doc = p }
        if doc == nil {
            paged = false
            if let data = try? await longPDF(render), let p = PDFDocument(data: data), WebCapture.hasText(p) { doc = p }
        }
        guard let pdf = doc else { throw Failure.noPDF }
        var a = pdf.documentAttributes ?? [:]
        a[PDFDocumentAttribute.titleAttribute] = d.title
        a[PDFDocumentAttribute.authorAttribute] = d.authors.map(WebPage.displayName).joined(separator: ", ")
        a[PDFDocumentAttribute.subjectAttribute] = d.url
        a[PDFDocumentAttribute.creatorAttribute] = WebCapture.creator
        a[PDFDocumentAttribute.keywordsAttribute] = [WebCapture.creator]
        pdf.documentAttributes = a
        guard pdf.write(to: out) else { throw Failure.noPDF }
        return Capture(pdf: out, details: d, pages: pdf.pageCount, paged: paged)
    }

    private static func hasText(_ doc: PDFDocument) -> Bool {
        doc.pageCount > 0 && !(doc.page(at: 0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: loading

    /// Starts a load and waits for it to finish. After `timeout` seconds it goes on with whatever has arrived.
    @MainActor
    private func load(timeout: Double, _ start: () -> Void) async throws {
        loadGen += 1
        let gen = loadGen
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            waiting = c
            start()
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if self?.loadGen == gen { self?.finish(nil) }
            }
        }
    }

    private func finish(_ error: Error?) {
        guard let c = waiting else { return }
        waiting = nil
        if let e = error { c.resume(throwing: e) } else { c.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }
    // after the page has started to arrive, a failure still leaves something to read
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }      // a redirect, or the page replacing itself
        finish(error)
    }

    /// Runs JavaScript in its own world (the page's scripts can't see or change it) and returns its text result.
    @MainActor
    private func evaluate(_ js: String, in web: WKWebView) async throws -> String {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            web.evaluateJavaScript(js, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let v): c.resume(returning: (v as? String) ?? "")
                case .failure(let e): c.resume(throwing: e)
                }
            }
        }
    }

    // MARK: printing

    /// Prints the page into pages (margins, nothing cut across a line), saved straight to `out`.
    @MainActor
    private func printPDF(_ web: WKWebView, to out: URL) async -> Bool {
        let info = NSPrintInfo(dictionary: [.jobSavingURL: out])
        info.jobDisposition = .save
        info.topMargin = 54
        info.bottomMargin = 54
        info.leftMargin = 64
        info.rightMargin = 64
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = web.bounds
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            printed = c
            // runModal(for:) is needed: a WKWebView printed with run() comes out blank
            op.runModal(for: window, delegate: self, didRun: #selector(printDidRun(_:success:contextInfo:)), contextInfo: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.printFinished(false) }
        }
    }

    @objc private func printDidRun(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        printFinished(success)
    }

    private func printFinished(_ ok: Bool) {
        guard let c = printed else { return }
        printed = nil
        c.resume(returning: ok)
    }

    /// If printing fails: the whole article as one long page.
    @MainActor
    private func longPDF(_ web: WKWebView) async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            web.createPDF(configuration: WKPDFConfiguration()) { c.resume(with: $0) }
        }
    }

    /// Runs after Readability.js: reads the page's citation tags and asks Readability for the article.
    /// Returns JSON for WebPage.details.
    static let script = #"""
    (() => {
      const tag = (n) => Array.from(document.querySelectorAll(`meta[name="${n}" i], meta[property="${n}" i]`))
        .map(m => (m.getAttribute('content') || '').trim()).filter(Boolean);
      const one = (...names) => { for (const n of names) { const v = tag(n)[0]; if (v) return v; } return ''; };
      const ld = {};
      for (const s of document.querySelectorAll('script[type="application/ld+json"]')) {
        try {
          const j = JSON.parse(s.textContent);
          const items = [].concat(j).flatMap(x => x && x['@graph'] ? x['@graph'] : [x]);
          for (const it of items) {
            if (!it) continue;
            const type = [].concat(it['@type'] || []).join(' ');
            if (!/Article|Posting|Report|WebPage|Blog/.test(type)) continue;
            if (!ld.headline && typeof it.headline === 'string') ld.headline = it.headline;
            if (!ld.authors) {
              const a = [].concat(it.author || []).map(x => typeof x === 'string' ? x : (x && x.name)).filter(x => typeof x === 'string');
              if (a.length) ld.authors = a;
            }
            if (!ld.date && it.datePublished) ld.date = String(it.datePublished);
            if (!ld.publisher && it.publisher) ld.publisher = typeof it.publisher === 'string' ? it.publisher : (it.publisher.name || '');
          }
        } catch (e) {}
      }
      const canon = document.querySelector('link[rel="canonical"]');
      const info = {
        url: location.href,
        canonical: canon ? canon.href : '',
        docTitle: document.title || '',
        citationTitle: one('citation_title', 'dc.title'),
        citationAuthors: tag('citation_author'),
        citationDate: one('citation_publication_date', 'citation_date', 'citation_online_date'),
        citationDOI: one('citation_doi', 'dc.identifier', 'prism.doi'),
        dcCreators: tag('dc.creator'),
        authorMeta: tag('author').concat(tag('article:author'), tag('parsely-author'), tag('sailthru.author')),
        ogTitle: one('og:title', 'twitter:title'),
        siteName: one('og:site_name', 'application-name'),
        published: one('article:published_time', 'date', 'dc.date', 'pubdate'),
        ld: ld,
        article: null,
      };
      try {
        const a = new Readability(document.cloneNode(true)).parse();
        if (a) info.article = { title: a.title || '', byline: a.byline || '', content: a.content || '',
          siteName: a.siteName || '', publishedTime: a.publishedTime || '', lang: a.lang || '', dir: a.dir || '' };
      } catch (e) { info.error = String(e); }
      return JSON.stringify(info);
    })()
    """#
}

// MARK: - Book pages from photos

/// One word or line read from a photo. Boxes are 0…1 of the image, measured from its bottom-left corner.
struct OCRWord { let text: String; let box: CGRect }
struct OCRLine { let text: String; let box: CGRect; let words: [OCRWord]; var confidence: Float = 1 }

/// The rules for reading a photographed page, kept apart from Apple's frameworks so --selftest can check them.
enum BookPages {
    static let noNumber = "?"
    static let cover = "cover"
    static let front = "front"
    static let back = "back"        // the back cover, which goes last

    /// "xiv" → 14. Lower case only, or ordinary capitalised words would count.
    static func roman(_ s: String) -> Int? {
        guard !s.isEmpty, s.count <= 8, s.allSatisfy({ "ivxlc".contains($0) }) else { return nil }
        let value: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
        let v = s.map { value[$0] ?? 0 }
        var total = 0
        for i in v.indices { total += (i + 1 < v.count && v[i] < v[i + 1]) ? -v[i] : v[i] }
        guard total > 0, romanText(total) == s else { return nil }
        return total
    }
    static func romanText(_ n: Int) -> String {
        var left = n, out = ""
        for (v, t) in [(100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")] {
            while left >= v { out += t; left -= v }
        }
        return out
    }
    private static func arabic(_ s: String) -> Int? {
        guard !s.isEmpty, s.count <= 4, s.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(s), n >= 1, n < 3000 else { return nil }
        return n
    }
    /// Where a page belongs in a book: cover, front matter, roman pages, then numbered pages. nil = unknown.
    static func rank(_ label: String) -> Double? {
        if label == cover { return -3 }
        if label == front { return -2 }
        if label == back { return 1_000_000 }
        if let n = arabic(label) { return Double(n) }
        if let n = roman(label) { return -1 + Double(n) / 10_000 }
        return nil
    }
    /// The page number `steps` pages after this one (for renumbering): "12" → "13", "ix" → "x".
    static func counted(_ label: String, by steps: Int) -> String? {
        if let n = arabic(label) { return String(n + steps) }
        if let n = roman(label) { return romanText(n + steps) }
        return nil
    }

    /// The number printed on a page: on its own in the top or bottom line, or at either end of a running head.
    /// `cropped` means the photo was trimmed to the page, so "near the edge" can be measured.
    static func printedNumber(_ lines: [OCRLine], cropped: Bool, handwritten: Bool = true) -> String? {
        let ordered = lines.sorted { $0.box.midY > $1.box.midY }
        func nearEdge(_ l: OCRLine, top: Bool) -> Bool {
            !cropped || (top ? l.box.midY >= 0.87 : l.box.midY <= 0.13)
        }
        let top = ordered.prefix(2).filter { nearEdge($0, top: true) }
        let bottom = ordered.suffix(2).reversed().filter { nearEdge($0, top: false) }
        func clean(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " .,:;·•-–—|[]()\t")) }
        // a number like 1984 at the foot of a copyright page is a year, not a page
        func folio(_ s: String) -> Bool { (arabic(s).map { $0 < 1500 } ?? false) || roman(s) != nil }
        for l in top + bottom {
            let t = clean(l.text)
            if folio(t) { return t }
            // a number written in by hand, like "P95", "p. 95" or "pg. 95"
            let s = t.lowercased()
            if handwritten, s.hasPrefix("p") {
                let n = String(s.drop(while: { $0 == "p" || $0 == "g" || $0 == "." || $0 == " " }))
                if arabic(n) != nil, folio(n) { return n }
            }
        }
        for (group, strict) in [(Array(top), false), (Array(bottom), true)] {
            for l in group {
                let parts = clean(l.text).split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard parts.count >= 2, parts.count <= 9 else { continue }
                for (n, rest) in [(parts[parts.count - 1], Array(parts.dropLast())), (parts[0], Array(parts.dropFirst()))] {
                    if folio(n), runningHead(rest, strict: strict) { return n }
                }
            }
        }
        return nil
    }
    /// Do these words look like a running head rather than a sentence, a footnote or "Chapter 3"?
    private static func runningHead(_ words: [String], strict: Bool) -> Bool {
        let last = (words.last ?? "").lowercased().trimmingCharacters(in: .punctuationCharacters)
        if ["chapter", "part", "section", "volume", "book", "figure", "fig", "table", "plate", "see"].contains(last) { return false }
        let letters = words.joined().filter { $0.isLetter }
        guard letters.count >= 3 else { return false }
        if letters.filter({ $0.isUppercase }).count * 10 >= letters.count * 7 { return true }
        if strict { return false }
        let wordsWithLetters = words.filter { $0.contains(where: { $0.isLetter }) }
        let capitalised = wordsWithLetters.filter { $0.first(where: { $0.isLetter })?.isUppercase == true }
        return !wordsWithLetters.isEmpty && (words.first?.first?.isUppercase ?? false) && capitalised.count * 10 >= wordsWithLetters.count * 6
    }

    /// Lines that could be a running head (a book or chapter title), without any page number.
    static func runningHeads(_ lines: [OCRLine], cropped: Bool) -> [String] {
        let ordered = lines.sorted { $0.box.midY > $1.box.midY }
        var out: [String] = []
        for l in ordered.prefix(2) where !cropped || l.box.midY >= 0.85 {
            var parts = l.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if let f = parts.first, arabic(f) != nil || roman(f) != nil { parts.removeFirst() }
            if let f = parts.last, arabic(f) != nil || roman(f) != nil { parts.removeLast() }
            if !parts.isEmpty { out.append(parts.joined(separator: " ")) }
        }
        return out
    }

    /// Tidy up a run of photos in page order: a misread number between two good ones is corrected, and a missing
    /// one is filled in only when its neighbours prove what it must be. Anything else stays unknown (nil).
    static func fillGaps(_ labels: [String?]) -> [String?] {
        var out = labels
        func number(_ i: Int) -> Int? { out[i].flatMap(arabic) }
        if out.count >= 3 {
            for i in 1..<(out.count - 1) {
                if let a = number(i - 1), let b = number(i + 1), b - a == 2, number(i) != a + 1 { out[i] = String(a + 1) }
            }
        }
        var i = 0
        while i < out.count {
            guard out[i] == nil else { i += 1; continue }
            var j = i
            while j < out.count && out[j] == nil { j += 1 }
            if i > 0, j < out.count, let a = number(i - 1), let b = number(j), b - a == j - i + 1 {
                for k in i..<j { out[k] = String(a + (k - i) + 1) }
            }
            i = j
        }
        return out
    }

    /// Where a page of this rank goes among pages already in the PDF (unknown pages are stepped over).
    static func insertionIndex(rank: Double, among ranks: [Double?]) -> Int {
        for (i, r) in ranks.enumerated() {
            if let r = r, r > rank { return i }
        }
        return ranks.count
    }

    /// A valid ISBN as 13 digits (ISBN-10s are converted), or nil if the check digit is wrong: a misread digit
    /// must never look up the wrong book.
    static func isbn13(_ s: String) -> String? {
        let t = s.filter { $0.isNumber || $0 == "X" || $0 == "x" }.uppercased()
        if t.count == 13, t.hasPrefix("978") || t.hasPrefix("979") {
            let d = t.compactMap { $0.wholeNumberValue }
            guard d.count == 13 else { return nil }
            let sum = d.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) }
            return sum % 10 == 0 ? t : nil
        }
        guard t.count == 10 else { return nil }
        let d = t.map { $0 == "X" ? 10 : ($0.wholeNumberValue ?? 0) }
        if t.dropLast().contains("X") { return nil }
        let sum = d.enumerated().reduce(0) { $0 + $1.element * (10 - $1.offset) }
        guard sum % 11 == 0 else { return nil }
        let body = "978" + t.dropLast()
        let b = body.compactMap { $0.wholeNumberValue }
        let check = (10 - b.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) } % 10) % 10
        return body + String(check)
    }
    /// Every valid ISBN printed in some text, as 13 digits. Bare 10-digit numbers only count right after "ISBN".
    static func isbns(in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "(?<![0-9])[0-9][0-9\\- ]{8,15}[0-9Xx](?![0-9])") else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let s = ns.substring(with: m.range)
            guard let i = isbn13(s), !out.contains(i) else { continue }
            let digits = s.filter { $0.isNumber || $0 == "X" || $0 == "x" }
            if digits.count == 10 {
                let start = max(0, m.range.location - 24)
                let before = ns.substring(with: NSRange(location: start, length: m.range.location - start))
                guard before.lowercased().contains("isbn") else { continue }
            }
            out.append(i)
        }
        return out
    }
    /// The ISBNs in a library.bib `isbn` field, which may hold several separated by spaces.
    static func isbnList(_ field: String) -> [String] {
        field.components(separatedBy: CharacterSet(charactersIn: " ,;\n\t")).compactMap(isbn13)
    }

    /// Did this title come from this PDF? Most of its words must be in the PDF's first pages. It stops a DOI from
    /// someone else's paper, or a wrong title match, filling in the wrong details with no card to catch it.
    static func titleAppears(_ title: String, in text: String) -> Bool {
        let wanted = Set(BibIndex.fold(title.precomposedStringWithCompatibilityMapping).split(separator: " "))
        let page = Set(BibIndex.fold(text.precomposedStringWithCompatibilityMapping).split(separator: " "))
        guard !wanted.isEmpty else { return false }
        return wanted.filter { page.contains($0) }.count * 10 >= wanted.count * 7
    }

    /// A book's short title, folded for matching: no subtitle, no leading "The".
    static func shortTitle(_ title: String) -> String {
        let main = title.components(separatedBy: CharacterSet(charactersIn: ":;")).first ?? title
        var f = BibIndex.fold(main)
        for a in ["the ", "a ", "an "] where f.hasPrefix(a) { f = String(f.dropFirst(a.count)); break }
        return f
    }
    /// Is this running head the book's title? Whole title only, so a chapter title can't match by a stray word.
    static func headMatches(_ head: String, title: String) -> Bool {
        let t = shortTitle(title), h = shortTitle(head)
        guard !t.isEmpty else { return false }
        if h == t { return true }
        return t.split(separator: " ").count >= 2 && (" " + h + " ").contains(" " + t + " ")
    }
    /// The one book that the most running heads point to, or nil if none does or two tie.
    static func bookForHeads(_ heads: [[String]], books: [(key: String, title: String)]) -> String? {
        var score: [String: Int] = [:]
        for page in heads {
            for b in books where page.contains(where: { headMatches($0, title: b.title) }) { score[b.key, default: 0] += 1 }
        }
        guard let best = score.values.max(), score.values.filter({ $0 == best }).count == 1 else { return nil }
        return score.first { $0.value == best }?.key
    }

    /// Photos from different books, dropped together: a new ISBN starts a new book, and an unnumbered photo
    /// just before it (its cover) goes with it. Returns the photos' positions, grouped by book.
    static func groups(_ shots: [(isbns: [String], numbered: Bool)]) -> [[Int]] {
        var out: [[Int]] = [], current: [Int] = []
        var seen = Set<String>()
        for (i, s) in shots.enumerated() {
            let new = Set(s.isbns)
            if !new.isEmpty, !seen.isEmpty, new.isDisjoint(with: seen) {
                var moved: [Int] = []
                while let l = current.last, !shots[l].numbered, shots[l].isbns.isEmpty { moved.insert(current.removeLast(), at: 0) }
                if !current.isEmpty { out.append(current) }
                current = moved
                seen = []
            }
            current.append(i)
            seen.formUnion(new)
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Labels for one book's photos, in order. `kinds` is what Claude said each photo shows (cover, back,
    /// copyright, page), when it read them: a front cover is the cover wherever it came in the batch, and a back
    /// cover goes last. Without Claude, the first photo counts as the cover if it has little text, no number and
    /// no ISBN, and the book has no cover yet. An ISBN page is front matter.
    static func labels(numbers: [String?], isbnPage: [Bool], characters: [Int], hasCover: Bool, kinds: [String?] = []) -> [String] {
        func kind(_ i: Int) -> String? { i < kinds.count ? kinds[i] : nil }
        let firstCover = numbers.indices.first { kind($0) == cover }
        // a cover has no page number, whatever was read on it
        let filled = fillGaps(numbers.indices.map { kind($0) == cover || kind($0) == back ? nil : numbers[$0] })
        return filled.indices.map { i in
            if kind(i) == cover { return i == firstCover ? cover : front }
            if kind(i) == back { return back }
            if let n = filled[i] { return n }
            if isbnPage[i] || kind(i) == "copyright" { return front }
            if firstCover == nil && i == 0 && !hasCover && characters[i] < 400 && kind(i) == nil { return cover }
            return noNumber
        }
    }

    /// The share of the picture a four-cornered shape covers (corners in order, 0…1).
    static func area(_ p: [CGPoint]) -> Double {
        guard p.count == 4 else { return 0 }
        var s = 0.0
        for i in 0..<4 {
            let a = p[i], b = p[(i + 1) % 4]
            s += Double(a.x * b.y - b.x * a.y)
        }
        return abs(s) / 2
    }

    /// Is this page lying on its side? Most of its longer lines run up the page rather than across it.
    /// How much this reads like the right way up. Sideways text comes back as one or two words to a line, and upside
    /// down text as nonsense, so whole lines of letters that contain everyday words only happen the right way up.
    static func readingScore(_ lines: [OCRLine]) -> Double {
        var score = 0.0, words = 0, everyday = 0
        for l in lines {
            let letters = l.text.filter { $0.isLetter }.count
            score += Double(letters) * Double(l.confidence) * (l.words.count >= 3 ? 1 : 0.1)
            words += l.words.count
            everyday += l.words.filter { commonWords.contains($0.text.lowercased().trimmingCharacters(in: .punctuationCharacters)) }.count
        }
        return score * (1 + 3 * Double(everyday) / Double(max(words, 1)))
    }
    private static let commonWords: Set<String> = ["the", "of", "and", "to", "in", "is", "that", "for", "it", "as", "with", "on", "be", "by", "this", "which", "are", "not",
                                                   "de", "la", "le", "et", "les", "des", "der", "die", "und", "das", "el", "que", "en", "il", "di", "che", "o", "e", "a"]
    /// Which of the four turns to use (0 is as it came). One of the others has to be clearly better.
    static func bestTurn(_ scores: [Double]) -> Int {
        guard let first = scores.first, let top = scores.max(), let best = scores.firstIndex(of: top) else { return 0 }
        return top > first * 1.3 + 1 ? best : 0
    }

    /// What a page's ink says when it is held one way round.
    struct InkReading {
        var lines: Double       // how sharply the ink falls into rows
        var lean: Double        // ink just above the body of the letters over ink just below it
    }
    /// Reads the ink of a page, about 1400 pixels on its long side. Printed lines make rows of ink, so `lines` is high when
    /// the page is level and low when it's on its side. More letters rise above the line (b, d, h, capitals) than drop
    /// below it (g, p, y), so `lean` is above 1 the right way up and below 1 upside down.
    /// Works in eight narrow strips, so a curved or slanted line of print still counts.
    static func inkReading(rgba: [UInt8], width w: Int, height h: Int) -> InkReading {
        guard w > 40, h > 40, rgba.count >= w * h * 4 else { return InkReading(lines: 0, lean: 1) }
        var sums = [Double](repeating: 0, count: (w + 1) * (h + 1))
        var gray = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            var row = 0.0
            for x in 0..<w {
                let p = (y * w + x) * 4
                let g = 0.299 * Double(rgba[p]) + 0.587 * Double(rgba[p + 1]) + 0.114 * Double(rgba[p + 2])
                gray[y * w + x] = g
                row += g
                sums[(y + 1) * (w + 1) + x + 1] = sums[y * (w + 1) + x + 1] + row
            }
        }
        // ink: clearly darker than its surroundings, so shadows don't count
        let r = max(w, h) / 40
        func isInk(_ x: Int, _ y: Int) -> Bool {
            let x0 = max(0, x - r), x1 = min(w, x + r + 1), y0 = max(0, y - r), y1 = min(h, y + r + 1)
            let total = sums[y1 * (w + 1) + x1] - sums[y0 * (w + 1) + x1] - sums[y1 * (w + 1) + x0] + sums[y0 * (w + 1) + x0]
            return gray[y * w + x] < total / Double((x1 - x0) * (y1 - y0)) * 0.75
        }
        // the middle of the picture: the edges are where neighbouring pages and tables show
        let left = w * 15 / 100, right = w * 85 / 100, top = h * 10 / 100, bottom = h * 90 / 100
        let strips = 8, strip = (right - left) / strips, rows = bottom - top
        guard strip > 0, rows > 8 else { return InkReading(lines: 0, lean: 1) }
        var lines = 0.0, above = 0.0, below = 0.0
        for s in 0..<strips {
            // lines of print on a photo slant a little, and not all the same way, so each strip is levelled first
            let x0 = left + s * strip
            var points: [(x: Int, y: Int)] = []
            for y in 0..<rows {
                for x in x0..<(x0 + strip) where isInk(x, top + y) { points.append((x - x0 - strip / 2, y)) }
            }
            var raw = [Double](repeating: 0, count: rows), sharpest = -1.0
            for step in -7...7 {
                var trial = [Double](repeating: 0, count: rows)
                let slant = Double(step) * 0.02
                for p in points {
                    let y = p.y + Int((Double(p.x) * slant).rounded())
                    if y >= 0, y < rows { trial[y] += 1 }
                }
                let sharpness = trial.reduce(0) { $0 + $1 * $1 }
                if sharpness > sharpest { sharpest = sharpness; raw = trial }
            }
            var p = [Double](repeating: 0, count: rows)
            for y in 0..<rows {
                p[y] = raw[y] * 0.5 + (y > 0 ? raw[y - 1] * 0.25 : 0) + (y < rows - 1 ? raw[y + 1] * 0.25 : 0)
            }
            let mean = p.reduce(0, +) / Double(rows)
            guard mean > 0 else { continue }
            lines += p.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(rows) / (mean * mean + 1e-6)
            // the body of each line of print: rows of more than half the usual full row of ink
            let sorted = p.sorted()
            let at = 0.85 * Double(rows - 1), low = Int(at), high = min(low + 1, rows - 1)
            let threshold = (sorted[low] + (sorted[high] - sorted[low]) * (at - Double(low))) * 0.5
            var y = 0
            while y < rows {
                guard p[y] > threshold else { y += 1; continue }
                var end = y
                while end < rows, p[end] > threshold { end += 1 }
                if y > 0, end < rows, (3...30).contains(end - y) {
                    let reach = max(2, (end - y) / 2)
                    above += p[max(0, y - reach)..<y].reduce(0, +)
                    below += p[end..<min(rows, end + reach)].reduce(0, +)
                }
                y = end
            }
        }
        return InkReading(lines: lines / Double(strips), lean: above / (below + 1))
    }
    /// Which way round to hold a page, from its ink read four ways, each a quarter turn on from the last.
    /// nil if the way it came is as good as any.
    static func turnFromInk(_ r: [InkReading]) -> Int? {
        guard r.count == 4 else { return nil }
        // rows of print across the other way: certainly on its side, so the only question is which side
        if min(r[1].lines, r[3].lines) > max(r[0].lines, r[2].lines) * 2 { return r[1].lean >= r[3].lean ? 1 : 3 }
        guard let top = r.map({ $0.lean }).max(), let best = r.firstIndex(where: { $0.lean == top }), best != 0 else { return nil }
        return top >= 1.08 && top >= r[0].lean + 0.1 && r[best].lines >= r[0].lines * 0.8 ? best : nil
    }

    /// The spaces-apart pieces of a line.
    static func wordRanges(_ s: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var start: String.Index?
        var i = s.startIndex
        while i < s.endIndex {
            if s[i].isWhitespace {
                if let b = start { out.append(b..<i); start = nil }
            } else if start == nil { start = i }
            i = s.index(after: i)
        }
        if let b = start { out.append(b..<s.endIndex) }
        return out
    }
    /// Boxes for words when the OCR gives only the line's: share the line out by length.
    static func spread(_ words: [String], across box: CGRect) -> [OCRWord] {
        let total = words.reduce(0) { $0 + $1.count + 1 }
        guard total > 0 else { return [] }
        var x = box.minX
        return words.map { w in
            let width = box.width * CGFloat(w.count) / CGFloat(total)
            defer { x += box.width * CGFloat(w.count + 1) / CGFloat(total) }
            return OCRWord(text: w, box: CGRect(x: x, y: box.minY, width: width, height: box.height))
        }
    }

    /// How a hidden page marker is written inside the PDF.
    static let markerPrefix = "PDFSearch page: "
    static let photoMarkerPrefix = "PDFSearch photo page: "
    static func markerText(_ label: String, photo: Bool) -> String { (photo ? photoMarkerPrefix : markerPrefix) + label }
    static func markerLabel(_ contents: String) -> String? {
        for p in [photoMarkerPrefix, markerPrefix] where contents.hasPrefix(p) { return String(contents.dropFirst(p.count)) }
        return nil
    }
}

/// One passage you marked on a page: a yellow streak in the margin beside underlined lines.
/// Boxes are 0…1 of the page, from its bottom-left corner, one per line.
struct MarkedPassage {
    let boxes: [CGRect]
    let text: String
    let marginNotes: [String]
    var tags: [String] = []
    var corrected: String? = nil    // the exact text, when Claude has read the page
    var termOnly = false            // made just to hold a tag: no yellow mark beside it
}

/// Words you put in big pen parentheses, with where they are on the page.
struct KeyTerm {
    let tag: String
    let box: CGRect
    let text: String
    var boxes: [CGRect]? = nil      // one per line, when it's known to run across lines
}

/// Finds marked passages in a page's pixels. A yellow streak says "look here"; the pen underlines beside it say
/// where the passage starts and ends, because the streak itself is drawn roughly. Underlines with no yellow beside
/// them are left alone. `rgba` is 4 bytes a pixel, top row first.
enum BookMarks {
    /// The note a passage starts with: its #tags, and your handwriting beside it, if any was found.
    static func comment(_ p: MarkedPassage) -> String {
        var parts = p.tags.map { "#" + $0 }
        if !p.marginNotes.isEmpty { parts.append("Margin note (uncertain): " + p.marginNotes.joined(separator: " ")) }
        return parts.joined(separator: "\n")
    }

    /// A tag from the words inside parentheses: lower case, hyphens for spaces, no leading "a" or "the". It stops at
    /// punctuation that ends the term. nil if nothing in it is a real word (a stray mark around "of the").
    static func tag(_ words: [String], whole: Bool = false) -> (tag: String, used: Int)? {
        var kept: [String] = []
        var used = 0
        for w in words {
            used += 1
            let clean = w.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if !clean.isEmpty { kept.append(clean) }
            if !whole, let end = w.last, ")]:;,.!?".contains(end) { break }
        }
        let small: Set<String> = ["a", "an", "the", "of", "to", "and", "or", "in", "on", "by", "for", "at", "as", "with", "its", "their", "that", "this", "which", "these", "those"]
        while let f = kept.first, small.contains(f) { kept.removeFirst() }
        while let l = kept.last, small.contains(l) { kept.removeLast() }
        guard kept.contains(where: { $0.count >= 5 && !small.contains($0) }) else { return nil }
        return (kept.joined(separator: "-"), used)
    }

    /// Finds words in big pen parentheses. A parenthesis is a dark stroke taller than the print that bows outward: left
    /// for "(", right for ")". The bow is what tells it from a margin line or a printed stem.
    static func keyTerms(rgba: [UInt8], width w: Int, height h: Int, lines: [OCRLine]) -> [KeyTerm] {
        guard w > 0, h > 0, rgba.count >= w * h * 4 else { return [] }
        let printed = lines.filter { $0.words.count >= 3 }
        // sizes come from the distance between lines: how tall a word's box is depends on what measured it
        let middles = printed.map { (1 - $0.box.midY) * CGFloat(h) }.sorted()
        let gaps = zip(middles, middles.dropFirst()).map { $1 - $0 }.filter { $0 > CGFloat(h) / 200 }.sorted()
        guard !gaps.isEmpty else { return [] }
        let lineGap = gaps[gaps.count / 2]
        let wordHeight = lineGap * 0.72, tallest = max(8, Int(wordHeight * 1.25))
        // pen and print: darker than their surroundings
        var gray = [Int](repeating: 0, count: w * h)
        for i in 0..<(w * h) { gray[i] = Int(rgba[i * 4]) + Int(rgba[i * 4 + 1]) + Int(rgba[i * 4 + 2]) }
        var sum = [Int](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row = 0
            for x in 0..<w {
                row += gray[y * w + x]
                sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + row
            }
        }
        let radius = max(3, h * 25 / 2400)
        var dark = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - radius), y1 = min(h, y + radius + 1)
            for x in 0..<w {
                let x0 = max(0, x - radius), x1 = min(w, x + radius + 1)
                let total = sum[y1 * (w + 1) + x1] - sum[y0 * (w + 1) + x1] - sum[y1 * (w + 1) + x0] + sum[y0 * (w + 1) + x0]
                dark[y * w + x] = gray[y * w + x] * (x1 - x0) * (y1 - y0) * 100 < total * 80
            }
        }
        // for each dark pixel, the longest stroke ending there, allowed to lean a little on each row
        let steps = [0, 1, -1, 2, -2]
        var length = [Int32](repeating: 0, count: w * h)
        var from = [Int8](repeating: 0, count: w * h)
        for x in 0..<w where dark[x] { length[x] = 1 }
        for y in 1..<h {
            for x in 0..<w where dark[y * w + x] {
                var best: Int32 = 0, step: Int8 = 0
                for (k, s) in steps.enumerated() {
                    let px = x - s
                    if px >= 0, px < w, length[(y - 1) * w + px] > best { best = length[(y - 1) * w + px]; step = Int8(k) }
                }
                length[y * w + x] = best + 1
                from[y * w + x] = step
            }
        }
        // take the longest strokes first, and trace each back to measure its bow
        struct Stroke { let left: Int, right: Int, top: Int, bottom: Int, bow: Double }
        var ends: [Int] = []
        for i in 0..<(w * h) where Int(length[i]) >= tallest { ends.append(i) }
        ends.sort { length[$0] > length[$1] }
        var taken = [Bool](repeating: false, count: (h / 8 + 2) * (w / 8 + 2))
        let cells = w / 8 + 2
        var strokes: [Stroke] = []
        for e in ends {
            let y = e / w, x = e % w
            if taken[(y / 8) * cells + x / 8] { continue }
            let n = Int(length[e])
            var path: [Int] = []
            var px = x, py = y
            for _ in 0..<n {
                path.append(px)
                px -= steps[Int(from[py * w + px])]
                py -= 1
                if px < 0 || px >= w || py < 0 { break }
            }
            path.reverse()
            let low = path.min() ?? x, high = path.max() ?? x
            for row in max(0, (y - n) / 8)...(y / 8) {
                for col in max(0, low / 8 - 1)...min(cells - 1, high / 8 + 1) { taken[row * cells + col] = true }
            }
            guard let first = path.first, let last = path.last else { continue }
            let bow = Double(path[path.count / 2]) - Double(first + last) / 2
            strokes.append(Stroke(left: low, right: high, top: y - n, bottom: y, bow: bow))
        }
        var out: [KeyTerm] = []
        for line in printed {
            let middle = Int((1 - line.box.midY) * CGFloat(h))
            let a = Int(line.box.minX * CGFloat(w)), b = Int(line.box.maxX * CGFloat(w)), slack = Int(wordHeight)
            let here = strokes.filter { $0.top < middle && middle < $0.bottom && $0.left >= a - slack && $0.left <= b + slack }
            let rights = here.filter { $0.bow >= 3 }.map { $0.right }.sorted()
            var seen = Set<String>()
            for l in here.filter({ $0.bow <= -3 }).map({ $0.left }).sorted() {
                guard let r = rights.first(where: { $0 > l + slack }) else { continue }
                let inside = line.words.filter { let c = Int($0.box.midX * CGFloat(w)); return c > l && c < r }
                guard !inside.isEmpty, inside.count <= 6, let t = tag(inside.map { $0.text }), seen.insert(t.tag).inserted,
                      let one = inside.first else { continue }
                let used = inside.prefix(t.used)
                out.append(KeyTerm(tag: t.tag, box: used.dropFirst().reduce(one.box) { $0.union($1.box) }, text: used.map { $0.text }.joined(separator: " ")))
            }
        }
        return out.count > 5 ? [] : out      // that many on a page means a dark or blurred photo, not parentheses
    }

    /// Puts each term's tag on the passage it's inside; a term in no passage gets a small highlight of its own.
    static func attach(_ terms: [KeyTerm], to passages: [MarkedPassage]) -> [MarkedPassage] {
        var out = passages
        for t in terms {
            let centre = CGPoint(x: t.box.midX, y: t.box.midY)
            if let i = out.firstIndex(where: { p in p.boxes.contains { $0.insetBy(dx: -0.01, dy: -0.004).contains(centre) } }) {
                if !out[i].tags.contains(t.tag) { out[i].tags.append(t.tag) }
            } else {
                out.append(MarkedPassage(boxes: t.boxes ?? [t.box], text: t.text, marginNotes: [], tags: [t.tag],
                                         corrected: t.boxes == nil ? nil : t.text, termOnly: true))
            }
        }
        return out
    }

    /// A corrected quote is kept after your note in the highlight's comment, so it stays in the PDF and is searchable.
    static let quoteMark = "Edited quote: "
    static func splitContents(_ contents: String) -> (note: String, quote: String?) {
        let found = contents.hasPrefix(quoteMark) ? contents.range(of: quoteMark)
                                                  : contents.range(of: "\n" + quoteMark, options: .backwards)
        guard let r = found else { return (contents, nil) }
        let quote = contents[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let note = contents[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return (note, quote.isEmpty ? nil : quote)
    }
    static func joinContents(note: String, quote: String?) -> String {
        guard let q = quote, !q.isEmpty else { return note }
        return note.isEmpty ? quoteMark + q : note + "\n\n" + quoteMark + q
    }

    /// Boxes on the same line joined into one, top line first, so a highlight that's been extended stays one
    /// box per line and its quote reads in order. (PDF boxes: y counts up from the bottom.)
    static func mergeLines(_ boxes: [CGRect]) -> [CGRect] {
        var out: [CGRect] = []
        for b in boxes.sorted(by: { $0.midY > $1.midY }) {
            if let l = out.last {
                let shared = min(l.maxY, b.maxY) - max(l.minY, b.minY)
                if shared * 2 >= min(l.height, b.height) { out[out.count - 1] = l.union(b); continue }
            }
            out.append(b)
        }
        return out
    }

    /// The rows each yellow streak covers, as (top, bottom) pixel rows.
    static func streaks(rgba: [UInt8], width w: Int, height h: Int) -> [(top: Int, bottom: Int)] {
        var rows = [Int](repeating: 0, count: h)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
                if r > 140, g > 128, b * 100 < 62 * min(r, g) { rows[y] += 1 }
            }
        }
        let enough = max(4, w * 12 / 1000), gap = max(2, h / 120), tallest = max(4, h / 50)
        var out: [(top: Int, bottom: Int)] = []
        var start: Int?, last = 0
        for y in 0..<h where rows[y] >= enough {
            if let s = start, y - last > gap {
                if last - s >= tallest { out.append((s, last)) }
                start = y
            } else if start == nil { start = y }
            last = y
        }
        if let s = start, last - s >= tallest { out.append((s, last)) }
        return out
    }

    /// Pen strokes: pixels darker than their surroundings (so shadows don't count), in long level runs. Letters
    /// are too short to count, which leaves the underlines.
    static func strokes(rgba: [UInt8], width w: Int, height h: Int) -> [Bool] {
        var gray = [Int](repeating: 0, count: w * h)
        for i in 0..<(w * h) { gray[i] = Int(rgba[i * 4]) + Int(rgba[i * 4 + 1]) + Int(rgba[i * 4 + 2]) }
        var sum = [Int](repeating: 0, count: (w + 1) * (h + 1))        // running totals, for a quick local average
        for y in 0..<h {
            var row = 0
            for x in 0..<w {
                row += gray[y * w + x]
                sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + row
            }
        }
        let radius = max(3, h * 25 / 2400), longest = max(6, h * 36 / 2400)
        var out = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - radius), y1 = min(h, y + radius + 1)
            var run = 0
            for x in 0...w {
                var dark = false
                if x < w {
                    let x0 = max(0, x - radius), x1 = min(w, x + radius + 1)
                    let total = sum[y1 * (w + 1) + x1] - sum[y0 * (w + 1) + x1] - sum[y1 * (w + 1) + x0] + sum[y0 * (w + 1) + x0]
                    dark = gray[y * w + x] * (x1 - x0) * (y1 - y0) * 100 < total * 72
                }
                if dark { run += 1; continue }
                if run >= longest { for k in (x - run)..<x { out[y * w + k] = true } }
                run = 0
            }
        }
        return out
    }

    /// Is this word underlined? Looks in a band under it for pen strokes along at least half its width.
    private static func underlined(_ word: OCRWord, strokes: [Bool], width w: Int, height h: Int) -> Bool {
        let wordHeight = word.box.height * CGFloat(h)
        let bottom = (1 - word.box.minY) * CGFloat(h)
        let y0 = max(0, Int(bottom - wordHeight * 0.25)), y1 = min(h, Int(bottom + wordHeight * 0.75))
        let x0 = max(0, Int(word.box.minX * CGFloat(w))), x1 = min(w, Int(word.box.maxX * CGFloat(w)))
        guard x1 > x0, y1 > y0 else { return false }
        var covered = 0
        for x in x0..<x1 {
            for y in y0..<y1 where strokes[y * w + x] { covered += 1; break }
        }
        return covered * 2 >= x1 - x0
    }

    static func passages(rgba: [UInt8], width w: Int, height h: Int, lines: [OCRLine], underlines: Bool = true) -> [MarkedPassage] {
        guard w > 0, h > 0, rgba.count >= w * h * 4 else { return [] }
        let found = streaks(rgba: rgba, width: w, height: h)
        guard !found.isEmpty else { return [] }
        let ink = strokes(rgba: rgba, width: w, height: h)
        // the text column, so handwriting in the margin isn't taken for the book
        let printed = lines.filter { $0.words.count >= 4 }
        let lefts = printed.map { $0.box.minX }.sorted(), rights = printed.map { $0.box.maxX }.sorted()
        guard !lefts.isEmpty else { return [] }
        let left = lefts[lefts.count / 2], right = rights[rights.count / 2]
        func inMargin(_ l: OCRLine) -> Bool { l.box.maxX < left || l.box.minX > right }
        func row(_ l: OCRLine) -> CGFloat { (1 - l.box.midY) * CGFloat(h) }
        var out: [MarkedPassage] = []
        for s in found {
            func beside(_ l: OCRLine, _ slack: CGFloat) -> Bool {
                let pad = l.box.height * CGFloat(h) * slack
                return row(l) >= CGFloat(s.top) - pad && row(l) <= CGFloat(s.bottom) + pad
            }
            let near = lines.filter { !inMargin($0) && beside($0, 0.5) }.sorted { row($0) < row($1) }
            let marks = near.map { l in l.words.map { underlines && underlined($0, strokes: ink, width: w, height: h) } }
            var chosen: [(line: OCRLine, from: Int)] = []
            // one stray word doesn't start a passage: the first line needs two
            let start = marks.firstIndex { m in m.filter { $0 }.count >= 2 } ?? marks.firstIndex { $0.contains(true) }
            if let first = start, let last = marks.lastIndex(where: { $0.contains(true) }), first <= last {
                // the first line starts at its first underlined word; the rest are whole lines
                for i in first...last { chosen.append((near[i], i == first ? (marks[i].firstIndex(of: true) ?? 0) : 0)) }
            } else {
                chosen = near.filter { beside($0, 0) }.map { ($0, 0) }     // yellow with no underline: trust the yellow
            }
            var boxes: [CGRect] = []
            var words: [String] = []
            for c in chosen {
                let part = c.line.words.dropFirst(c.from)
                guard let one = part.first else { continue }
                boxes.append(part.dropFirst().reduce(one.box) { $0.union($1.box) })
                words += part.map { $0.text }
            }
            guard !boxes.isEmpty else { continue }
            let notes = lines.filter { inMargin($0) && beside($0, 1) }.map { $0.text }
            out.append(MarkedPassage(boxes: boxes, text: words.joined(separator: " "), marginNotes: notes))
        }
        return out
    }
}

/// What Claude read from a page photo, if you've added an API key in Settings.
struct ClaudePage {
    var number: String?
    var turn = 0                    // degrees clockwise the photo must turn to read the right way up
    var kind: String?               // "cover", "back", "copyright" or "page"
    var passages: [(text: String, note: String)]
    var terms: [String]
    var before: [String] = []       // for each term, the printed words just before it
}

/// The request and reply for Claude reading a page, kept apart from the network so --selftest can check them.
enum ClaudeReading {
    static func prompt(style: MarkingStyle = .mine) -> String {
        let number = style.handwrittenPageNumbers ? "printed or written in by hand (for example, P95, p. 95 and pg. 95 all mean 95)" : "as printed"
        let terms = style.parenthesisTags
            ? "one object for each word or phrase the reader enclosed in big hand-drawn parentheses or a hand-drawn circle: {\"term\": ..., \"before\": ...}. term: all the printed words inside the marks, exactly as printed, from just after the opening mark to just before the closing mark, even across lines. before: the three printed words just before the term. Ignore printed parentheses. An empty list if there are none."
            : "an empty list."
        var passages = "an empty list."
        if style.marginStreaks {
            let extent = style.underlines
                ? "Each passage runs from the first printed word the pen underline reaches beside the streak to the last underlined word. Follow the pen line from line to line: it can wander or cut through the letters. If it carries on past the end of the streak without a break, keep following it to where it stops. Leave out words beside the streak with no underline. If nothing beside the streak is underlined, take the whole lines beside it."
                : "Each passage is the whole lines beside the streak."
            passages = """
            one object for each coloured streak in the margin, top to bottom, including pale or short ones: {"text": ..., "note": ...}. Two streaks are two passages, even when close together.
            \(extent)
            text: the exact printed words of that passage, with its printed spelling, accents and punctuation, and with no line-end hyphens. Leave out footnote numbers.
            note: everything written or drawn by hand in the margin beside that passage: words as written, a star as *, a question mark as ?, an arrow as →. An empty string if there is nothing.
            """
        }
        var s = """
        This is a photo of a page from a printed book that a reader may have marked, or of the book's cover. Look closely: the pen lines are thin. Reply with JSON only, no other text:
        {"turn": ..., "kind": ..., "page": ..., "terms": [...], "passages": [...]}

        turn: how many degrees the photo must be turned clockwise so that its print reads the right way up: 0, 90, 180 or 270. Judge by the printed letters, not by how the photo is framed; an upside-down page is 180. Answer everything else as if the photo had been turned.
        kind: "cover" for the front cover or dust jacket of the book, "back" for the back cover, "copyright" for the page with the publisher's details and ISBN, or "page" for any other page.
        page: the page number, \(number), as a string of digits or lower-case roman numerals. null if there is none, and always null for a cover.
        terms: \(terms)
        passages: \(passages)
        """
        let more = style.noteForClaude.trimmingCharacters(in: .whitespacesAndNewlines)
        if !more.isEmpty { s += "\n\nHow this reader marks pages, in their own words: " + more }
        return s
    }

    /// Reads Claude's reply, tolerating anything around the JSON. nil if it can't be understood.
    static func parse(_ reply: String) -> ClaudePage? {
        guard let a = reply.firstIndex(of: "{"), let b = reply.lastIndex(of: "}"), a < b,
              let data = String(reply[a...b]).data(using: .utf8),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var number = (j["page"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        if let n = j["page"] as? Int { number = String(n) }
        if let n = number, BookPages.rank(n) == nil || [BookPages.cover, BookPages.front, BookPages.back].contains(n) { number = nil }
        // the turn as a quarter of a circle, however it's written: 180, "180", -90, 270.0
        var degrees = 0.0
        if let n = j["turn"] as? NSNumber { degrees = n.doubleValue }
        else if let t = j["turn"] as? String, let n = Double(t.trimmingCharacters(in: .whitespaces)) { degrees = n }
        let quarters = Int((degrees / 90).rounded()) % 4
        let turn = ((quarters + 4) % 4) * 90
        var kind = (j["kind"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        if let k = kind, ![BookPages.cover, BookPages.back, "copyright", "page"].contains(k) { kind = nil }
        let raw = (j["terms"] as? [Any]) ?? []
        let terms = raw.map { ($0 as? String) ?? (($0 as? [String: Any])?["term"] as? String) ?? "" }
        let before = raw.map { (($0 as? [String: Any])?["before"] as? String) ?? "" }
        let passages = ((j["passages"] as? [[String: Any]]) ?? []).map {
            (text: ($0["text"] as? String) ?? "", note: ($0["note"] as? String) ?? "")
        }
        return ClaudePage(number: kind == BookPages.cover || kind == BookPages.back ? nil : number, turn: turn, kind: kind,
                          passages: passages, terms: terms, before: before)
    }

    /// The page's words in reading order, broken at punctuation, so "politics—which" matches however it was read.
    private struct Piece { let text: [UInt32]; let row: Int; let word: Int }
    private static func rows(_ lines: [OCRLine]) -> [[OCRWord]] {
        var out: [[OCRWord]] = []
        var last: OCRLine?
        for l in lines.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let p = last, !out.isEmpty, abs(p.box.midY - l.box.midY) < min(p.box.height, l.box.height) / 2 { out[out.count - 1] += l.words }
            else { out.append(l.words) }
            last = l
        }
        return out.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }
    private static func pieces(_ text: String) -> [[UInt32]] {
        BibIndex.fold(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.unicodeScalars.map { $0.value } }
    }
    /// Close enough to be the same word misread: 2 for the same, 1 for a slip or two, -1 for different.
    private static func likeness(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a == b { return 2 }
        guard min(a.count, b.count) >= 4, abs(a.count - b.count) <= 2 else { return -1 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let saved = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = saved
            }
        }
        return row[b.count] * 4 <= max(a.count, b.count) ? 1 : -1
    }
    /// Every place these words appear on the page, best first, none overlapping.
    private static func places(_ wanted: [[UInt32]], in page: [Piece]) -> [(start: Int, end: Int, score: Int)] {
        let n = wanted.count, m = page.count
        guard n > 0, m > 0 else { return [] }
        var score = [Int](repeating: 0, count: m + 1), from = Array(0...m)
        for i in 1...n {
            var nextScore = [Int](repeating: -i, count: m + 1), nextFrom = from
            for j in 1...m {
                let across = score[j - 1] + likeness(wanted[i - 1], page[j - 1].text)
                let down = score[j] - 1, along = nextScore[j - 1] - 1
                if across >= down && across >= along { nextScore[j] = across; nextFrom[j] = from[j - 1] }
                else if down >= along { nextScore[j] = down; nextFrom[j] = from[j] }
                else { nextScore[j] = along; nextFrom[j] = nextFrom[j - 1] }
            }
            score = nextScore; from = nextFrom
        }
        var found = (1...m).filter { score[$0] >= max(2, n) && from[$0] < $0 }.map { (start: from[$0], end: $0 - 1, score: score[$0]) }
        found.sort { $0.score != $1.score ? $0.score > $1.score : $0.start < $1.start }
        var kept: [(start: Int, end: Int, score: Int)] = []
        for f in found where !kept.contains(where: { $0.start <= f.end && f.start <= $0.end }) { kept.append(f) }
        return kept
    }
    /// One box for each line these pieces of the page cover, top line first.
    private static func boxes(_ start: Int, _ end: Int, _ page: [Piece], _ rows: [[OCRWord]]) -> [CGRect] {
        var out: [CGRect] = []
        var i = start
        while i <= end {
            let row = page[i].row, first = page[i].word
            var last = first
            while i <= end, page[i].row == row { last = page[i].word; i += 1 }
            let words = rows[row][first...last]
            if let one = words.first { out.append(words.dropFirst().reduce(one.box) { $0.union($1.box) }) }
        }
        return out
    }
    private static func index(_ rows: [[OCRWord]]) -> [Piece] {
        var page: [Piece] = []
        for (r, row) in rows.enumerated() {
            for (w, word) in row.enumerated() { page += pieces(word.text).map { Piece(text: $0, row: r, word: w) } }
        }
        return page
    }

    /// Where a passage is on the page, one box per line. The words came from Claude and the positions from the Mac's
    /// reading, so they're matched allowing for misread words. Empty if it can't be found.
    static func locate(_ text: String, in lines: [OCRLine]) -> [CGRect] {
        let layout = rows(lines), page = index(layout)
        guard let best = places(pieces(text), in: page).first else { return [] }
        return boxes(best.start, best.end, page, layout)
    }
    /// Where a term is. The words before it tell one appearance from another.
    static func locate(term: String, before: String, in lines: [OCRLine]) -> [CGRect] {
        let layout = rows(lines), page = index(layout)
        let found = places(pieces(term), in: page)
        let context = pieces(before)
        func fit(_ f: (start: Int, end: Int, score: Int)) -> Int {
            let lead = page[max(0, f.start - context.count - 2)..<f.start]
            return context.filter { c in lead.contains { likeness($0.text, c) > 0 } }.count
        }
        guard let top = found.first else { return [] }
        let best = found.reduce(top) { fit($1) > fit($0) ? $1 : $0 }
        return boxes(best.start, best.end, page, layout)
    }

    static let longestTag = 12     // words

    /// Uses what Claude read: which passages are marked and where they start and stop, their exact words, margin
    /// notes and tags. What software found stays only if Claude found no passages at all.
    static func apply(_ page: ClaudePage, to passages: [MarkedPassage], lines: [OCRLine]) -> [MarkedPassage] {
        var out: [MarkedPassage] = []
        for p in page.passages {
            let text = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let note = p.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = locate(text, in: lines)
            // a quote that can't be placed still shouldn't be lost: it goes on the top line
            let boxes = found.isEmpty ? Array(lines.sorted { $0.box.midY > $1.box.midY }.prefix(1).map { $0.box }) : found
            guard !boxes.isEmpty else { continue }
            out.append(MarkedPassage(boxes: boxes, text: text, marginNotes: note.isEmpty ? [] : [note], tags: [], corrected: text))
        }
        if out.isEmpty {
            out = passages.filter { !$0.termOnly }
            out = out.map { MarkedPassage(boxes: $0.boxes, text: $0.text, marginNotes: $0.marginNotes, tags: [], corrected: $0.corrected) }
        }
        var terms: [KeyTerm] = []
        for (i, t) in page.terms.enumerated() {
            let words = t.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let before = i < page.before.count ? page.before[i] : ""
            let boxes = locate(term: t, before: before, in: lines)
            guard let first = boxes.first else { continue }
            // a whole sentence in parentheses is a passage, not a tag
            if words.count > longestTag {
                out.append(MarkedPassage(boxes: boxes, text: t, marginNotes: [], tags: [], corrected: t))
                continue
            }
            guard let tag = BookMarks.tag(words, whole: true)?.tag else { continue }
            terms.append(KeyTerm(tag: tag, box: first, text: t, boxes: boxes))
        }
        // a marked word that's also a tag needs only the one highlight
        let same = Set(terms.map { BibIndex.fold($0.text) })
        out.removeAll { $0.marginNotes.isEmpty && same.contains(BibIndex.fold($0.text)) }
        return BookMarks.attach(terms, to: out)
    }
}


/// How someone marks their books, so that one person's habits aren't built into the app. It's a small file in the
/// Book Photos folder, which Settings edits. With no file, nothing is looked for and photos become plain pages.
struct MarkingStyle: Codable, Equatable {
    var marginStreaks = false           // a coloured streak in the margin marks a passage
    var underlines = false              // pen underlines beside the streak pick out the exact words
    var parenthesisTags = false         // big pen parentheses around a term make it a #tag
    var handwrittenPageNumbers = false  // a page number written in by hand, like P95
    var noteForClaude = ""              // anything else, in plain words, for Claude to go by

    static let fileName = "Marking Style.json"
    /// Everything on, the way the code was first written. Only the tests rely on it.
    static var mine: MarkingStyle { MarkingStyle(marginStreaks: true, underlines: true, parenthesisTags: true, handwrittenPageNumbers: true) }
    init(marginStreaks: Bool = false, underlines: Bool = false, parenthesisTags: Bool = false, handwrittenPageNumbers: Bool = false, noteForClaude: String = "") {
        self.marginStreaks = marginStreaks; self.underlines = underlines; self.parenthesisTags = parenthesisTags
        self.handwrittenPageNumbers = handwrittenPageNumbers; self.noteForClaude = noteForClaude
    }
    /// A file edited by hand can leave things out: whatever's missing counts as off.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        marginStreaks = (try? c.decode(Bool.self, forKey: .marginStreaks)) ?? false
        underlines = (try? c.decode(Bool.self, forKey: .underlines)) ?? false
        parenthesisTags = (try? c.decode(Bool.self, forKey: .parenthesisTags)) ?? false
        handwrittenPageNumbers = (try? c.decode(Bool.self, forKey: .handwrittenPageNumbers)) ?? false
        noteForClaude = (try? c.decode(String.self, forKey: .noteForClaude)) ?? ""
    }
    static func load(from folder: String) -> MarkingStyle {
        guard let d = FileManager.default.contents(atPath: folder + "/" + fileName),
              let s = try? JSONDecoder().decode(MarkingStyle.self, from: d) else { return MarkingStyle() }
        return s
    }
    @discardableResult func save(to folder: String) -> Bool {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(self), (try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)) != nil else { return false }
        return (try? d.write(to: URL(fileURLWithPath: folder + "/" + MarkingStyle.fileName), options: .atomic)) != nil
    }
}

/// Straightens a photographed page using its own lines of print, which ought to be straight and level. Works out how
/// the photo bends them, and undoes that: gently, on this Mac, moving the pixels and adding nothing, so pen marks survive.
enum PageFlattener {
    struct Model {
        var degree: Int
        var px: [Double], py: [Double]              // where each straight point came from in the photo
        var left: Double, right: Double, top: Double, bottom: Double     // the text block once straight
    }
    private static func powers(_ degree: Int) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        for i in 0...degree { for j in 0...degree where i + j <= degree + 1 { out.append((i, j)) } }
        return out
    }
    private static func basis(_ u: Double, _ v: Double, _ m: (left: Double, right: Double, top: Double, bottom: Double), _ terms: [(Int, Int)]) -> [Double] {
        let a = (u - (m.left + m.right) / 2) / max((m.right - m.left) / 2, 1), b = (v - (m.top + m.bottom) / 2) / max((m.bottom - m.top) / 2, 1)
        var ua = [1.0], vb = [1.0]
        for k in 1..<8 { ua.append(ua[k - 1] * a); vb.append(vb[k - 1] * b) }
        return terms.map { ua[$0.0] * vb[$0.1] }
    }
    /// Solves the best fit of rows × answer = wanted. nil if the rows don't pin it down.
    private static func solve(_ rows: [[Double]], _ wanted: [[Double]]) -> [[Double]]? {
        guard let n = rows.first?.count else { return nil }
        let answers = wanted.count
        var a = [[Double]](repeating: [Double](repeating: 0, count: n + answers), count: n)
        for (r, row) in rows.enumerated() {
            for i in 0..<n {
                for j in 0..<n { a[i][j] += row[i] * row[j] }
                for k in 0..<answers { a[i][n + k] += row[i] * wanted[k][r] }
            }
        }
        for i in 0..<n { a[i][i] += 1e-9 * Double(rows.count) }
        for i in 0..<n {
            var pivot = i
            for r in i..<n where abs(a[r][i]) > abs(a[pivot][i]) { pivot = r }
            guard abs(a[pivot][i]) > 1e-12 else { return nil }
            a.swapAt(i, pivot)
            for r in 0..<n where r != i {
                let f = a[r][i] / a[i][i]
                if f != 0 { for c in i..<(n + answers) { a[r][c] -= f * a[i][c] } }
            }
        }
        return (0..<answers).map { k in (0..<n).map { a[$0][n + k] / a[$0][$0] } }
    }
    private static func median(_ xs: [Double]) -> Double { let s = xs.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }

    /// The edge of the text block: where most lines end, line by line. Short lines and indents are ignored.
    private static func edge(_ ends: [Double], rows: [Double], outward: Double, tolerance: Double) -> [Double]? {
        let order = rows.indices.sorted { rows[$0] < rows[$1] }
        let bands = 5
        guard order.count >= bands * 2 else { return nil }
        var points: [(y: Double, x: Double)] = []
        for b in 0..<bands {
            let part = order[(b * order.count / bands)..<((b + 1) * order.count / bands)]
            let xs = part.map { ends[$0] * outward }.sorted()
            points.append((rows[part[part.startIndex + part.count / 2]], xs[xs.count * 4 / 5] * outward))
        }
        let mid = median(rows), span = max((rows.max() ?? 1) - (rows.min() ?? 0), 1)
        func term(_ y: Double) -> Double { (y - mid) / span }
        guard var c = solve(points.map { [1, term($0.y)] }, [points.map { $0.x }])?.first else { return nil }
        c.append(0)
        for _ in 0..<3 {
            func at(_ y: Double) -> Double { c[0] + c[1] * term(y) + c[2] * term(y) * term(y) }
            let near = rows.indices.filter { abs(ends[$0] - at(rows[$0])) < tolerance }
            guard near.count >= 6, let f = solve(near.map { [1, term(rows[$0]), term(rows[$0]) * term(rows[$0])] }, [near.map { ends[$0] }])?.first else { return nil }
            c = f
        }
        return [c[0], c[1], c[2], mid, span]
    }
    private static func edgeAt(_ c: [Double], _ y: Double) -> Double { let t = (y - c[3]) / c[4]; return c[0] + c[1] * t + c[2] * t * t }

    /// Works out how the page is bent. nil if there isn't enough print to go on, or the answer isn't believable.
    static func fit(_ lines: [OCRLine], width w: Int, height h: Int) -> Model? {
        // left and right ends of each word, in pixels from the top left; a line with no real word positions says nothing
        struct Line { var x0: [Double], x1: [Double], y: [Double] }
        let W = Double(w), H = Double(h)
        let all: [Line] = lines.compactMap { l in
            let ws = l.words.filter { $0.box.width > 0 }.sorted { $0.box.minX < $1.box.minX }
            guard ws.count >= 3 else { return nil }
            let ys = ws.map { (1 - Double($0.box.midY)) * H }
            if ws.count >= 5, Set(ys).count == 1 { return nil }
            return Line(x0: ws.map { Double($0.box.minX) * W }, x1: ws.map { Double($0.box.maxX) * W }, y: ys)
        }
        let wide = all.filter { $0.y.count >= 5 }
        guard wide.count >= 10 else { return nil }
        let a0 = median(wide.compactMap { $0.x0.first }), b0 = median(wide.compactMap { $0.x1.last })
        let column = b0 - a0
        guard column > W * 0.3 else { return nil }
        // only this page's text: a neighbouring page's lines start past it
        let body = all.filter { l in
            guard let s = l.x0.first, let e = l.x1.last else { return false }
            return s < b0 - column * 0.25 && e > a0 && e < b0 + column * 0.12 && s > a0 - column * 0.12
        }
        guard body.count >= 10 else { return nil }
        let xm = (a0 + b0) / 2
        let rows: [Double] = body.map { l in
            let cx = zip(l.x0, l.x1).map { ($0 + $1) / 2 }
            let n = Double(cx.count), mx = cx.reduce(0, +) / n, my = l.y.reduce(0, +) / n
            let d = cx.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
            let slope = d > 0 ? zip(cx, l.y).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / d : 0
            return my + slope * (min(max(xm, cx.min() ?? xm), cx.max() ?? xm) - mx)
        }
        guard let cL = edge(body.compactMap { $0.x0.first }, rows: rows, outward: -1, tolerance: column * 0.03),
              let cR = edge(body.compactMap { $0.x1.last }, rows: rows, outward: 1, tolerance: column * 0.03) else { return nil }
        let middle = median(rows), XL = edgeAt(cL, middle), XR = edgeAt(cR, middle)
        guard XR - XL > column * 0.7 else { return nil }
        var ids: [Int] = [], sx: [Double] = [], sy: [Double] = []
        for (i, l) in body.enumerated() {
            for k in l.y.indices { for x in [l.x0[k], l.x1[k]] { ids.append(i); sx.append(x); sy.append(l.y[k]) } }
        }
        func attempt(_ degree: Int) -> Model? {
            let terms = powers(degree)
            var rows = rows
            var keep = [Bool](repeating: true, count: sx.count)
            var px: [Double] = [], py: [Double] = []
            var frame = (left: XL, right: XR, top: rows.min() ?? 0, bottom: rows.max() ?? H)
            for _ in 0..<8 {
                frame = (XL, XR, rows.min() ?? 0, rows.max() ?? H)
                let us: [Double] = sx.indices.map { i in
                    let y = rows[ids[i]], l = edgeAt(cL, y), r = edgeAt(cR, y)
                    return XL + (sx[i] - l) / max(r - l, 1) * (XR - XL)
                }
                let table = sx.indices.map { basis(us[$0], rows[ids[$0]], frame, terms) }
                let used = sx.indices.filter { keep[$0] }
                guard used.count > terms.count * 4,
                      let f = solve(used.map { table[$0] }, [used.map { sx[$0] }, used.map { sy[$0] }]) else { return nil }
                px = f[0]; py = f[1]
                var ex = [Double](repeating: 0, count: sx.count), ey = ex
                for i in sx.indices {
                    ex[i] = zip(table[i], px).reduce(0) { $0 + $1.0 * $1.1 } - sx[i]
                    ey[i] = zip(table[i], py).reduce(0) { $0 + $1.0 * $1.1 } - sy[i]
                }
                var off = [[Double]](repeating: [], count: body.count)
                for i in used { off[ids[i]].append(ey[i]) }
                for i in rows.indices where off[i].count >= 2 { rows[i] -= median(off[i]) }
                let errors = sx.indices.map { (ex[$0] * ex[$0] + ey[$0] * ey[$0]).squareRoot() }
                let sigma = median(used.map { errors[$0] }) * 1.48
                for i in sx.indices { keep[i] = errors[i] < max(3 * sigma, H * 0.002) }
            }
            let m = Model(degree: degree, px: px, py: py, left: frame.left, right: frame.right, top: frame.top, bottom: frame.bottom)
            return believable(m, height: H) ? m : nil
        }
        return attempt(3) ?? attempt(2)
    }
    private static func source(_ m: Model, _ terms: [(Int, Int)], _ u: Double, _ v: Double) -> (x: Double, y: Double) {
        let c = min(max(u, m.left), m.right), d = min(max(v, m.top), m.bottom)
        let b = basis(c, d, (m.left, m.right, m.top, m.bottom), terms)
        return (zip(b, m.px).reduce(0) { $0 + $1.0 * $1.1 } + u - c, zip(b, m.py).reduce(0) { $0 + $1.0 * $1.1 } + v - d)
    }
    /// A page bends gently: nothing moves far, folds over, or is squeezed or stretched much.
    private static func believable(_ m: Model, height H: Double) -> Bool {
        let terms = powers(m.degree)
        let n = 14
        let du = (m.right - m.left) / Double(n), dv = (m.bottom - m.top) / Double(n)
        guard du > 0, dv > 0 else { return false }
        for i in 0...n {
            for j in 0...n {
                let u = m.left + du * Double(i), v = m.top + dv * Double(j)
                let p = source(m, terms, u, v)
                guard ((p.x - u) * (p.x - u) + (p.y - v) * (p.y - v)).squareRoot() < H * 0.15 else { return false }
                if i < n { let g = (source(m, terms, u + du, v).x - p.x) / du; guard g > 0.55, g < 1.8 else { return false } }
                if j < n { let g = (source(m, terms, u, v + dv).y - p.y) / dv; guard g > 0.7, g < 1.4 else { return false } }
            }
        }
        return true
    }

    /// Makes the straightened picture. Anything that would come from beyond the photo is left white.
    static func flatten(rgba: [UInt8], width w: Int, height h: Int, _ m: Model) -> [UInt8] {
        let terms = powers(m.degree), step = 16
        let gw = w / step + 2, gh = h / step + 2
        var gx = [Float](repeating: 0, count: gw * gh), gy = gx
        for j in 0..<gh {
            for i in 0..<gw {
                let p = source(m, terms, Double(i * step), Double(j * step))
                gx[j * gw + i] = Float(p.x); gy[j * gw + i] = Float(p.y)
            }
        }
        var out = [UInt8](repeating: 255, count: w * h * 4)
        rgba.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let j = y / step
                    let fy = Float(y - j * step) / Float(step)
                    for x in 0..<w {
                        let i = x / step
                        let fx = Float(x - i * step) / Float(step)
                        let a = j * gw + i, b = a + 1, c = a + gw, d = c + 1
                        let top = gx[a] + (gx[b] - gx[a]) * fx, low = gx[c] + (gx[d] - gx[c]) * fx
                        let ox = top + (low - top) * fy
                        let top2 = gy[a] + (gy[b] - gy[a]) * fx, low2 = gy[c] + (gy[d] - gy[c]) * fx
                        let oy = top2 + (low2 - top2) * fy
                        guard ox >= 0, oy >= 0, ox < Float(w - 1), oy < Float(h - 1) else { continue }
                        let ix = Int(ox), iy = Int(oy)
                        let tx = ox - Float(ix), ty = oy - Float(iy)
                        let p = (iy * w + ix) * 4, q = p + w * 4
                        for k in 0..<3 {
                            let t = Float(src[p + k]) + (Float(src[p + 4 + k]) - Float(src[p + k])) * tx
                            let l = Float(src[q + k]) + (Float(src[q + 4 + k]) - Float(src[q + k])) * tx
                            dst[(y * w + x) * 4 + k] = UInt8(t + (l - t) * ty + 0.5)
                        }
                    }
                }
            }
        }
        return out
    }

    /// Makes the paper white and takes out shadows: each colour is divided by the bare paper around it, so pen and
    /// print stay dark and yellow stays yellow, however dim the photo.
    static func whiten(rgba: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        let s = 8, sw = w / s + 1, sh = h / s + 1
        var out = rgba
        var shape = [Double](repeating: 0, count: 4096)
        for i in shape.indices { shape[i] = pow(Double(i) / 4095, 1.3) * 255 }
        for k in 0..<3 {
            // a small copy, the brightest nearby paper in it, softened
            var small = [Float](repeating: 0, count: sw * sh), count = small
            for y in 0..<h { for x in 0..<w { let c = y / s * sw + x / s; small[c] += Float(rgba[(y * w + x) * 4 + k]); count[c] += 1 } }
            for i in small.indices where count[i] > 0 { small[i] /= count[i] }
            func sweep(_ a: [Float], radius r: Int, combine: ([Float]) -> Float) -> [Float] {
                var b = a
                for y in 0..<sh {
                    for x in 0..<sw {
                        var part: [Float] = []
                        for d in -r...r { let t = x + d; if t >= 0, t < sw { part.append(a[y * sw + t]) } }
                        b[y * sw + x] = combine(part)
                    }
                }
                var c = b
                for y in 0..<sh {
                    for x in 0..<sw {
                        var part: [Float] = []
                        for d in -r...r { let t = y + d; if t >= 0, t < sh { part.append(b[t * sw + x]) } }
                        c[y * sw + x] = combine(part)
                    }
                }
                return c
            }
            var paper = sweep(small, radius: 6) { $0.max() ?? 0 }
            for _ in 0..<3 { paper = sweep(paper, radius: 4) { $0.reduce(0, +) / Float($0.count) } }
            for y in 0..<h {
                let v = Float(y) / Float(s), j = min(Int(v), sh - 2), fy = v - Float(j)
                for x in 0..<w {
                    let u = Float(x) / Float(s), i = min(Int(u), sw - 2), fx = u - Float(i)
                    let a = j * sw + i
                    let top = paper[a] + (paper[a + 1] - paper[a]) * fx, low = paper[a + sw] + (paper[a + sw + 1] - paper[a + sw]) * fx
                    let bare = max(top + (low - top) * fy, 30)
                    let p = (y * w + x) * 4 + k
                    out[p] = UInt8(shape[min(4095, Int(Float(rgba[p]) / bare * 1.04 * 4095))] + 0.5)
                }
            }
        }
        return out
    }

    /// Where to trim a neighbouring page off the sides, as pixel columns. Trims only at the dark fold between pages, and
    /// only if printed lines lie beyond it and no yellow does, so notes in the margin stay.
    static func pageEdges(rgba: [UInt8], width w: Int, height h: Int, lines: [OCRLine]) -> (left: Int, right: Int) {
        var out = (left: 0, right: w)
        let wide = lines.filter { $0.words.count >= 5 }
        guard wide.count >= 10, w > 40, h > 40 else { return out }
        let W = Double(w)
        let a0 = median(wide.map { Double($0.box.minX) * W }), b0 = median(wide.map { Double($0.box.maxX) * W })
        let margin = (b0 - a0) * 0.01
        // brightness of each column, over the middle of the page, softened so one pen line doesn't count as a fold
        var level = [Double](repeating: 0, count: w)
        for y in stride(from: h / 10, to: h * 9 / 10, by: 4) {
            for x in 0..<w { let p = (y * w + x) * 4; level[x] += Double(rgba[p]) + Double(rgba[p + 1]) + Double(rgba[p + 2]) }
        }
        let r = max(4, w / 120)
        var sum = [Double](repeating: 0, count: w + 1)
        for x in 0..<w { sum[x + 1] = sum[x] + level[x] }
        let soft = (0..<w).map { x -> Double in let a = max(0, x - r), b = min(w, x + r + 1); return (sum[b] - sum[a]) / Double(b - a) }
        let paper = median(Array(soft[max(0, Int(a0))..<min(w, max(Int(a0) + 1, Int(b0)))]))
        func yellow(_ range: Range<Int>) -> Bool {
            var n = 0
            for y in stride(from: 0, to: h, by: 3) {
                for x in stride(from: range.lowerBound, to: range.upperBound, by: 3) {
                    let p = (y * w + x) * 4
                    let a = Int(rgba[p]), g = Int(rgba[p + 1]), b = Int(rgba[p + 2])
                    if a > 140, g > 128, b * 100 < 62 * min(a, g) { n += 1 }
                }
            }
            return n > 40
        }
        func spread(_ ls: [OCRLine]) -> Double { (ls.map { Double($0.box.midY) }.max() ?? 0) - (ls.map { Double($0.box.midY) }.min() ?? 0) }
        let beyondR = lines.filter { Double($0.box.minX) * W > b0 + margin * 2 }
        if beyondR.count >= 5, spread(beyondR) > 0.25, let near = beyondR.map({ Double($0.box.minX) * W }).min() {
            let a = Int(b0 + margin), b = min(w, Int(near))
            if a < b, let dark = (a..<b).min(by: { soft[$0] < soft[$1] }), soft[dark] < paper * 0.85 {
                // never through a note: past anything that starts before the fold and runs across it
                let across = lines.filter { Double($0.box.minX) * W < Double(dark) && Double($0.box.maxX) * W > Double(dark) }
                let cut = Int(across.map { Double($0.box.maxX) * W }.max() ?? Double(dark)) + 4
                if cut < b, !yellow(cut..<w) { out.right = cut }
            }
        }
        let beyondL = lines.filter { Double($0.box.maxX) * W < a0 - margin * 2 }
        if beyondL.count >= 5, spread(beyondL) > 0.25, let near = beyondL.map({ Double($0.box.maxX) * W }).max() {
            let a = max(0, Int(near)), b = Int(a0 - margin)
            if a < b, let dark = (a..<b).min(by: { soft[$0] < soft[$1] }), soft[dark] < paper * 0.85 {
                let across = lines.filter { Double($0.box.minX) * W < Double(dark) && Double($0.box.maxX) * W > Double(dark) }
                let cut = Int(across.map { Double($0.box.minX) * W }.min() ?? Double(dark)) - 4
                if cut > a, !yellow(0..<cut) { out.left = cut }
            }
        }
        return out
    }

    /// The same lines measured on the page after trimming. Anything left outside goes.
    static func trimmed(_ lines: [OCRLine], width w: Int, left: Int, right: Int) -> [OCRLine] {
        let a = CGFloat(left) / CGFloat(w), k = CGFloat(w) / CGFloat(max(right - left, 1))
        func moved(_ b: CGRect) -> CGRect { CGRect(x: (b.minX - a) * k, y: b.minY, width: b.width * k, height: b.height) }
        return lines.compactMap { l in
            let words = l.words.filter { $0.box.midX > a && ($0.box.midX - a) * k < 1 }.map { OCRWord(text: $0.text, box: moved($0.box)) }
            guard let first = words.first else { return nil }
            return OCRLine(text: words.map { $0.text }.joined(separator: " "), box: words.dropFirst().reduce(first.box) { $0.union($1.box) }, words: words, confidence: l.confidence)
        }
    }
}

/// Printed page numbers kept inside the PDF: one hidden marker per page, so a number stays with its page when
/// pages are added or moved, and survives every save. (Real PDF page labels can't be written with PDFKit.)
/// A marker is a 1-point, invisible square annotation, a type the notes code ignores.
enum PageLabels {
    static func isMarker(_ a: PDFAnnotation) -> Bool { BookPages.markerLabel(a.contents ?? "") != nil }
    static func marked(_ page: PDFPage) -> String? {
        for a in page.annotations {
            if let l = BookPages.markerLabel(a.contents ?? "") { return l }
        }
        return nil
    }
    /// The page number to cite: our marker, else the PDF's own page label, else the page's position.
    /// A saved web page has none: "".
    static func label(of page: PDFPage, index: Int) -> String {
        if WebCapture.isCapture(page.document) { return "" }
        return marked(page) ?? page.label.flatMap { $0.isEmpty ? nil : $0 } ?? String(index + 1)
    }
    static func isPhotoPage(_ page: PDFPage) -> Bool {
        page.annotations.contains { ($0.contents ?? "").hasPrefix(BookPages.photoMarkerPrefix) }
    }
    static func set(_ label: String, on page: PDFPage, photo: Bool) {
        for a in page.annotations where isMarker(a) { page.removeAnnotation(a) }
        let corner = page.bounds(for: .mediaBox).origin
        let a = PDFAnnotation(bounds: CGRect(origin: corner, size: CGSize(width: 1, height: 1)), forType: .square, withProperties: nil)
        a.contents = BookPages.markerText(label, photo: photo)
        a.color = .clear
        a.shouldDisplay = false
        a.shouldPrint = false
        page.addAnnotation(a)
    }
}

/// 2.26: pages of an ordinary PDF are cited by the numbers printed on them, not by where they fall in the file.
/// The numbers are read from the text at the top and bottom of each page (`BookPages.folio`); where enough pages in a
/// row agree (`plan`), every page gets the hidden marker `PageLabels.set` writes, with its printed number. Pages before
/// printed p. 1 that have no number of their own get an empty marker (cited with no page); unnumbered pages between two
/// runs that count differently (inserted plates) get "?", so no wrong number is ever cited. Left alone: PDFs that already
/// have markers (photo books, Set Printed Page Number…, an earlier pass), saved web pages, and PDFs whose own page labels
/// already agree with their printed numbers (most publishers' books).
enum PrintedPages {
    enum Outcome: Equatable {
        case set(pdfPage: Int, label: String)   // markers written; the first numbered page and its number
        case same                               // already cited by its printed numbers
        case unsure                             // no page numbers found, or not enough pages agree
        case noText                             // a scan without a text layer
        case skipped                            // web page, already has markers, can't be opened
        case failed                             // the new copy didn't check out; the file is untouched
    }

    /// The pass over every PDF has been done on this Mac (set when it finishes).
    static let doneKey = "printedPagesChecked"
    /// The file open in the reading window (kept here so background work can avoid it without waiting on the window).
    private static let lock = NSLock()
    private static var openPath: String?
    static func setOpen(_ path: String?) { lock.lock(); openPath = path; lock.unlock() }
    static func isOpen(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return openPath == path }

    /// The lines of text in the top and bottom 18% of a page, outermost first (at most two of each).
    static func edgeLines(_ page: PDFPage) -> (top: [String], bottom: [String]) {
        guard page.rotation % 180 == 0 else { return ([], []) }
        let box = page.bounds(for: .cropBox)
        guard box.height > 0 else { return ([], []) }
        let band = box.height * 0.18
        func lines(_ r: CGRect) -> [(text: String, y: CGFloat)] {
            guard let sel = page.selection(for: r) else { return [] }
            return sel.selectionsByLine().compactMap { l in
                let t = (l.string ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
                return t.isEmpty ? nil : (t, l.bounds(for: page).midY)
            }
        }
        let top = lines(CGRect(x: box.minX, y: box.maxY - band, width: box.width, height: band)).sorted { $0.y > $1.y }
        let bottom = lines(CGRect(x: box.minX, y: box.minY, width: box.width, height: band)).sorted { $0.y < $1.y }
        return (top.prefix(2).map(\.text), bottom.prefix(2).map(\.text))
    }

    struct Run: Equatable {
        var first: Int, last: Int           // page indexes of its first and last numbered page
        let offset: Int                     // page index − printed number
        let firstValue: Int
        var lastValue: Int
        var count: Int
    }

    /// Numbered pages that count on together. A single misread number inside a run is passed over. Only runs of
    /// `minimum` or more are kept, biggest first, and a run that would number pages backwards against a bigger one
    /// (a contents page's "Index 248" at the top) is dropped.
    static func runs(_ found: [(index: Int, value: Int)], minimum: Int) -> [Run] {
        var out: [Run] = []
        var cur: Run?
        for (k, d) in found.enumerated() {
            let o = d.index - d.value
            if var c = cur, o == c.offset {
                c.last = d.index; c.lastValue = d.value; c.count += 1
                cur = c
                continue
            }
            if let c = cur, k + 1 < found.count, found[k + 1].index - found[k + 1].value == c.offset { continue }
            if let c = cur { out.append(c) }
            cur = Run(first: d.index, last: d.index, offset: o, firstValue: d.value, lastValue: d.value, count: 1)
        }
        if let c = cur { out.append(c) }
        var kept: [Run] = []
        for r in out.filter({ $0.count >= minimum }).sorted(by: { $0.count != $1.count ? $0.count > $1.count : $0.first < $1.first }) {
            if kept.allSatisfy({ k in (k.last < r.first && k.lastValue < r.firstValue) || (r.last < k.first && r.lastValue < k.firstValue) }) {
                kept.append(r)
            }
        }
        return kept.sorted { $0.first < $1.first }
    }

    /// The number to cite for every page, from the number found on each (nil: none), or nil if the numbers found
    /// don't agree well enough to trust.
    static func plan(_ found: [String?]) -> [String]? {
        let count = found.count
        let minimum = count <= 6 ? 2 : 3
        let arabic = found.enumerated().compactMap { i, f in f.flatMap(BookPages.arabicValue).map { (index: i, value: $0) } }
        let roman = found.enumerated().compactMap { i, f in f.flatMap(BookPages.roman).map { (index: i, value: $0) } }
        let a = runs(arabic, minimum: minimum)
        guard let start = a.first, a.reduce(0, { $0 + $1.count }) * 2 >= arabic.count else { return nil }
        let r = runs(roman, minimum: minimum).filter { $0.last < start.first }
        return (0..<count).map { i -> String in
            let p = a.last { $0.first <= i }, q = a.first { $0.last >= i }
            var n: Int?
            if let p = p, let q = q {
                if p == q {
                    n = i - p.offset
                } else {
                    let x = i - p.offset, y = i - q.offset
                    if p.offset == q.offset || (p.lastValue < x && x < q.firstValue) { n = x }
                    else if p.lastValue < y && y < q.firstValue { n = y }
                    else { return BookPages.noNumber }
                }
            } else if let p = p {
                n = i - p.offset
            } else if let q = q, i - q.offset >= 1 {
                n = i - q.offset
            }
            if let n = n { return String(n) }
            if let rr = r.last(where: { $0.first <= i }) ?? r.first(where: { $0.last >= i }), i - rr.offset >= 1 {
                return BookPages.romanText(i - rr.offset)
            }
            return ""
        }
    }

    /// Whether the PDF has page labels of its own (PDFKit reports "1", "2"… for a PDF that has none).
    static func hasOwnLabels(_ doc: PDFDocument) -> Bool {
        guard let catalog = doc.documentRef?.catalog else { return false }
        var d: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(catalog, "PageLabels", &d)
    }

    /// The numbers to put on the PDF's pages, or nil and why not.
    static func check(_ doc: PDFDocument) -> (labels: [String]?, outcome: Outcome) {
        guard !doc.isLocked, doc.pageCount > 0, !WebCapture.isCapture(doc) else { return (nil, .skipped) }
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        guard pages.count == doc.pageCount else { return (nil, .skipped) }
        if pages.contains(where: { $0.annotations.contains(where: PageLabels.isMarker) }) { return (nil, .skipped) }
        let found: [String?] = pages.map { p in
            autoreleasepool { () -> String? in
                let e = edgeLines(p)
                return BookPages.folio(top: e.top, bottom: e.bottom)
            }
        }
        guard let planned = plan(found) else {
            let text = pages.prefix(3).reduce(0) { $0 + ($1.string?.count ?? 0) }
            return (nil, text < 50 * min(3, pages.count) ? .noText : .unsure)
        }
        let now = pages.enumerated().map { PageLabels.label(of: $1, index: $0) }
        if hasOwnLabels(doc) {
            // a publisher's labels that agree with the printed numbers are kept (they also know about blank pages);
            // labels that just count 1, 2, 3… from the first page, or say something else, are replaced
            let seen = found.indices.filter { found[$0] != nil }
            let agree = seen.filter { now[$0] == found[$0] }.count
            if agree * 2 >= seen.count && now != (1...pages.count).map { String($0) } { return (nil, .same) }
        }
        if planned == now { return (nil, .same) }
        let first = planned.enumerated().first { BookPages.arabicValue($0.element) != nil || BookPages.roman($0.element) != nil }
        return (planned, .set(pdfPage: (first?.offset ?? 0) + 1, label: first?.element ?? ""))
    }

    static func apply(_ labels: [String], to doc: PDFDocument) {
        for (i, l) in labels.enumerated() {
            if let p = doc.page(at: i) { PageLabels.set(l, on: p, photo: false) }
        }
    }

    /// Check one PDF on disk and, if its printed numbers aren't what's cited now, write the markers into it. With
    /// `backup`, the original is copied there first (keeping its place under the Papers folder). The new copy
    /// replaces the file only once it has been read back with every page, highlight and note, and the new numbers.
    /// The file keeps its creation date.
    static func fix(_ url: URL, backup: URL?) -> Outcome {
        guard let doc = PDFDocument(url: url) else { return .skipped }
        let (labels, outcome) = check(doc)
        guard let labels = labels else { return outcome }
        apply(labels, to: doc)
        func marks(_ d: PDFDocument, _ i: Int) -> [String] {
            d.page(at: i)?.annotations.filter(SavedMarks.ours).map(SavedMarks.mark).sorted() ?? []
        }
        let expect = (0..<doc.pageCount).map { marks(doc, $0) }
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).pdfsearch-saving")
        guard doc.write(to: tmp), let back = PDFDocument(url: tmp), back.pageCount == labels.count,
              (0..<back.pageCount).allSatisfy({ marks(back, $0) == expect[$0] }),
              (0..<back.pageCount).allSatisfy({ i in back.page(at: i).map { PageLabels.label(of: $0, index: i) } == labels[i] })
        else {
            try? fm.removeItem(at: tmp)
            return .failed
        }
        let created = (try? fm.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
        if let b = backup {
            let rel = Paths.relative(url.path)
            let dest = b.appendingPathComponent(rel.hasPrefix("/") ? "Elsewhere" + rel : rel)
            if !fm.fileExists(atPath: dest.path) {
                do {
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: url, to: dest)
                } catch {
                    try? fm.removeItem(at: tmp)
                    return .failed
                }
            }
        }
        do { _ = try fm.replaceItemAt(url, withItemAt: tmp) } catch {
            try? fm.removeItem(at: tmp)
            return .failed
        }
        if let c = created { try? fm.setAttributes([.creationDate: c], ofItemAtPath: url.path) }
        return outcome
    }

    /// Where the originals of PDFs changed by the pass are kept: Papers/.page-numbers-backup-<date>.
    static func backupFolder() -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return URL(fileURLWithPath: Paths.papers).appendingPathComponent(".page-numbers-backup-" + f.string(from: Date()), isDirectory: true)
    }

    /// The report the pass leaves in the Papers folder.
    static var reportPath: String { Paths.papers + "/Page Numbers Report.md" }
    static func report(set: [(path: String, outcome: Outcome)], noText: [String], failed: [String],
                       same: Int, unsure: Int, skipped: Int, backup: URL) -> String {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .short
        func name(_ p: String) -> String { Paths.relative(p) }
        var out = "# Printed page numbers\n\n"
        out += "PDF Search \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") checked "
        out += "\(set.count + noText.count + failed.count + same + unsure + skipped) PDFs on \(f.string(from: Date())). "
        out += "Highlights, notes and citations in the PDFs below now use the numbers printed on the pages.\n\n"
        out += "## Set from the printed numbers (\(set.count))\n\n"
        for s in set.sorted(by: { name($0.path).localizedStandardCompare(name($1.path)) == .orderedAscending }) {
            if case let .set(pdfPage, label) = s.outcome {
                out += "- `\(name(s.path))`: PDF page \(pdfPage) is p. \(label)\n"
            }
        }
        if set.isEmpty { out += "None.\n" }
        out += "\n## No text to read, so not checked (\(noText.count))\n\n"
        out += "Scans without a text layer. To fix one, open it, go to the page printed 1 (or the first numbered page) and use File ▸ Set Printed Page Number….\n\n"
        for p in noText.sorted(by: { name($0).localizedStandardCompare(name($1)) == .orderedAscending }) { out += "- `\(name(p))`\n" }
        if !failed.isEmpty {
            out += "\n## Couldn't be saved (\(failed.count))\n\nThese are unchanged. Use File ▸ Set Printed Page Number… on them.\n\n"
            for p in failed.sorted() { out += "- `\(name(p))`\n" }
        }
        out += "\n## Left as they were\n\n"
        out += "- \(same) already cited by their printed numbers (including publishers' page labels that match the pages)\n"
        out += "- \(unsure) with no page numbers PDF Search could be sure of (many conference papers and web pages have none)\n"
        out += "- \(skipped) already numbered in PDF Search (book photos, Set Printed Page Number…), saved web pages, or not readable\n"
        out += "\nThe originals of the changed PDFs are in `\(backup.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))`.\n"
        return out
    }
}

extension BookPages {
    static func arabicValue(_ s: String) -> Int? { arabic(s) }

    /// 2.26: the number printed on a page of an ordinary PDF, from its top and bottom lines (outermost first): a
    /// number on its own, or at either end of a running head (as `printedNumber`), then "3 of 26", "Page 3", and a
    /// top line that begins or ends with a number, like "458 Dylan van der Schyff". Not handwriting. Footnotes at the
    /// foot of a page ("12 Ibid., 46.") don't count.
    static func folio(top: [String], bottom: [String]) -> String? {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " .,:;·•-–—|[]()\t")) }
        func isFolio(_ s: String) -> Bool { (arabic(s).map { $0 < 1500 } ?? false) || roman(s) != nil }
        func words(_ s: String) -> [String] { s.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
        for l in top + bottom where isFolio(clean(l)) { return clean(l) }
        for (group, strict) in [(top, false), (bottom, true)] {
            for l in group {
                let parts = words(clean(l))
                guard parts.count >= 2, parts.count <= 9 else { continue }
                for (n, rest) in [(parts[parts.count - 1], Array(parts.dropLast())), (parts[0], Array(parts.dropFirst()))] {
                    if isFolio(n), runningHead(rest, strict: strict) { return n }
                }
            }
        }
        for l in top + bottom {
            let w = words(clean(l).lowercased())
            if w.count >= 3, w[w.count - 2] == "of", arabic(w[w.count - 1]) != nil, arabic(w[w.count - 3]) != nil, isFolio(w[w.count - 3]) {
                return w[w.count - 3]
            }
            if w.count == 2, ["page", "p.", "p", "pg.", "pg"].contains(w[0]), arabic(w[1]) != nil, isFolio(w[1]) { return w[1] }
        }
        if let l = top.first {
            let t = clean(l)
            let parts = words(t)
            if parts.count >= 3, parts.count <= 12, !t.hasSuffix(".") {
                for (n, rest) in [(parts[0], Array(parts.dropFirst())), (parts[parts.count - 1], Array(parts.dropLast()))] {
                    if let v = arabic(n), v < 1500, rest.joined().filter({ $0.isLetter }).count >= 3,
                       rest[0].first?.isUppercase == true { return n }
                }
            }
        }
        return nil
    }
}

// MARK: - Printed page numbers in every PDF (2.26)

extension Library {
    /// On launch, once per Mac: check every PDF PDF Search knows about (after the index is up to date).
    func numberPagesOnceAtLaunch() {
        guard !UserDefaults.standard.bool(forKey: PrintedPages.doneKey), !CommandLine.arguments.contains("--selftest") else { return }
        writeQ.async { DispatchQueue.main.async { self.numberAllPDFs(asked: false) } }
    }

    /// File ▸ Use Printed Page Numbers in All PDFs (and the launch pass): every indexed PDF is checked with
    /// `PrintedPages.fix`; changed ones are backed up first, re-indexed after (so My Notes shows the new numbers),
    /// and listed in Papers/Page Numbers Report.md. The PDF open in the window is done there instead, so a save from
    /// the window can't undo it.
    func numberAllPDFs(asked: Bool) {
        guard !numberingPages else {
            if asked { showFlash("Already checking page numbers") }
            return
        }
        numberingPages = true
        showFlash("Checking the printed page numbers in your PDFs…", seconds: 6)
        writeQ.async {
            let paths = Array(self.writer.knownFiles().keys).sorted()
            DispatchQueue.global(qos: .utility).async {
                let backup = PrintedPages.backupFolder()
                let lock = NSLock()
                var set: [(path: String, outcome: PrintedPages.Outcome)] = []
                var noText: [String] = [], failed: [String] = []
                var same = 0, unsure = 0, skipped = 0, done = 0
                var openOne: String?
                let ops = OperationQueue()
                ops.maxConcurrentOperationCount = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
                for p in paths {
                    ops.addOperation {
                        var outcome = PrintedPages.Outcome.skipped
                        var deferred = false
                        if PrintedPages.isOpen(p) {
                            deferred = true
                        } else if FileManager.default.fileExists(atPath: p) {
                            outcome = autoreleasepool { PrintedPages.fix(URL(fileURLWithPath: p), backup: backup) }
                        }
                        lock.lock()
                        if deferred { openOne = p }
                        switch outcome {
                        case .set: set.append((p, outcome))
                        case .same: same += 1
                        case .unsure: unsure += 1
                        case .noText: noText.append(p)
                        case .failed: failed.append(p)
                        case .skipped: if !deferred { skipped += 1 }
                        }
                        done += 1
                        let d = done
                        lock.unlock()
                        if d % 100 == 0 {
                            DispatchQueue.main.async { self.showFlash("Checking printed page numbers… \(d) of \(paths.count) PDFs", seconds: 30) }
                        }
                    }
                }
                ops.waitUntilAllOperationsAreFinished()
                let text = PrintedPages.report(set: set, noText: noText, failed: failed, same: same, unsure: unsure,
                                               skipped: skipped, backup: backup)
                try? text.write(toFile: PrintedPages.reportPath, atomically: true, encoding: .utf8)
                let changed = set.map { URL(fileURLWithPath: $0.path) }
                DispatchQueue.main.async {
                    self.numberingPages = false
                    UserDefaults.standard.set(true, forKey: PrintedPages.doneKey)
                    if let o = openOne, let v = Viewer.current, v.path == o { v.numberOpenPDF() }
                    let n = set.count + (openOne == nil ? 0 : 1)
                    self.showFlash(n == 0 ? "Page numbers checked: all PDFs already cite their printed numbers"
                                          : "Printed page numbers set in \(set.count) PDFs. See Papers/Page Numbers Report.md",
                                   seconds: 12)
                    self.writeQ.async { self.index(changed) }
                }
            }
        }
    }

    /// A PDF new to the index (added, downloaded, or in a folder just added) gets its printed numbers before it is
    /// read. Runs on the index's queue. True if the file was changed.
    static func numberNewPDF(_ path: String) -> Bool {
        guard UserDefaults.standard.bool(forKey: PrintedPages.doneKey),          // otherwise the pass will do it
              !CommandLine.arguments.contains("--selftest") else { return false }
        if PrintedPages.isOpen(path) {
            DispatchQueue.main.async { if let v = Viewer.current, v.path == path { v.numberOpenPDF() } }
            return false
        }
        if case .set = PrintedPages.fix(URL(fileURLWithPath: path), backup: nil) { return true }
        return false
    }
}

extension Viewer {
    /// The open PDF gets its printed numbers in the window (then saved like any other change), so the window's next
    /// save keeps them. The pages are read from a copy of the file, away from the main thread.
    func numberOpenPDF() {
        guard let p = path, let doc = pdfView.document, doc.documentURL?.path == p else { return }
        let count = doc.pageCount
        DispatchQueue.global(qos: .userInitiated).async {
            guard let copy = PDFDocument(url: URL(fileURLWithPath: p)), copy.pageCount == count,
                  let labels = PrintedPages.check(copy).labels else { return }
            DispatchQueue.main.async { self.applyPrintedPages(labels, path: p) }
        }
    }
}

/// One photographed page, cleaned up and read.
struct PagePhoto {
    let source: URL
    let jpeg: Data
    let original: Data      // the page before whitening: what Claude reads, if you've added a key
    let lines: [OCRLine]
    let cropped: Bool
    var isbns: [String]
    var passages: [MarkedPassage] = []
    var text: String { lines.map { $0.text }.joined(separator: "\n") }
    /// The page as photographed, without whitened paper: how a cover goes into the PDF.
    var unwhitened: PagePhoto {
        PagePhoto(source: source, jpeg: original, original: original, lines: lines, cropped: cropped, isbns: isbns, passages: passages)
    }
}

/// Signing in to Claude with Anthropic's `ant` command-line tool (`ant auth login`), so no API key is needed.
/// `ant auth print-credentials --access-token` prints a short-lived token, renewing it first when it is about to run out;
/// it goes in `Authorization: Bearer`, not `x-api-key`. A Mac app doesn't get Terminal's PATH, so `ant` is looked for
/// where Homebrew and `go install` put it. Off when Settings ▸ "Use my sign-in from Anthropic's ant tool" is off.
enum AntLogin {
    static var wanted: Bool { UserDefaults.standard.object(forKey: "claudeViaAnt") as? Bool ?? true }
    static var tool: String? {
        let places = ["/opt/homebrew/bin/ant", "/usr/local/bin/ant", NSHomeDirectory() + "/go/bin/ant"]
        return places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    private static let lock = NSLock()
    private static var cached: (token: String, at: Date)?
    /// The sign-in's access token, or nil if ant isn't installed, isn't signed in, or is turned off in Settings.
    /// Kept for five minutes, so a batch of pages asks ant once.
    static func token() -> String? {
        guard wanted, let tool = AntLogin.tool else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let c = cached, Date().timeIntervalSince(c.at) < 300 { return c.token }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["auth", "print-credentials", "--access-token"]
        var env = ProcessInfo.processInfo.environment     // a key or token in the environment would win over the sign-in
        env["ANTHROPIC_API_KEY"] = nil
        env["ANTHROPIC_AUTH_TOKEN"] = nil
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let t = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !t.isEmpty, !t.contains(where: { $0.isWhitespace }) else { return nil }
        cached = (t, Date())
        return t
    }
    static func forget() { lock.lock(); cached = nil; lock.unlock() }
    /// One line for Settings saying where the sign-in stands and what to type if it isn't there.
    static func statusLine() async -> String {
        await Task.detached(priority: .userInitiated) { () -> String in
            guard AntLogin.tool != nil else {
                return "Anthropic's ant tool isn't installed. In Terminal, run “brew install anthropics/tap/ant”, then “ant auth login”."
            }
            return AntLogin.token() != nil
                ? "✓ Signed in with the ant tool. Claude reads photos with no API key."
                : "The ant tool is installed but not signed in. In Terminal, run “ant auth login”."
        }.value
    }
}

/// The optional Claude step. Signed in with the ant tool (`AntLogin`), or with an API key in Settings, each page photo
/// is read by Claude for exact quotes, handwriting, parentheses and page numbers. The sign-in is used first; a key
/// is the fallback. With neither, nothing leaves the Mac. The key is kept in a private file rather than the Keychain,
/// which would ask for permission again after every build.
enum ClaudeReader {
    static let model = "claude-sonnet-5-5"
    private static var keyFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PDF Search/claude-api-key")
    }
    static var key: String? {
        let k = (try? String(contentsOf: keyFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (k ?? "").isEmpty ? nil : k
    }
    static func setKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        if k.isEmpty { try? fm.removeItem(at: keyFile); return }
        try? fm.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? k.write(to: keyFile, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
    }

    /// Whether Claude can be asked at all: a key in Settings, or the ant tool to sign in with.
    static var available: Bool { key != nil || (AntLogin.wanted && AntLogin.tool != nil) }
    /// The header that proves who is asking: the ant sign-in if there is one, otherwise the key.
    static func credential() -> (field: String, value: String, signedIn: Bool)? {
        if let t = AntLogin.token() { return ("Authorization", "Bearer " + t, true) }
        if let k = key { return ("x-api-key", k, false) }
        return nil
    }
    static let noCredential = "there's no sign-in. In Terminal, run “ant auth login”, or paste an API key in PDF Search ▸ Settings"

    static func read(_ photo: PagePhoto, style: MarkingStyle) async -> ClaudePage? {
        guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { return nil }
        guard var cred = credential() else { problem = noCredential; return nil }
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.httpMethod = "POST"
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = [
            "model": model, "max_tokens": 4000,
            "messages": [["role": "user", "content": [
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": photo.original.base64EncodedString()]],
                ["type": "text", "text": ClaudeReading.prompt(style: style)]
            ] as [Any]]]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data
        for attempt in 0..<5 {
            var wait = attempt + 1
            req.setValue(nil, forHTTPHeaderField: "x-api-key")
            req.setValue(nil, forHTTPHeaderField: "Authorization")
            req.setValue(cred.value, forHTTPHeaderField: cred.field)
            if let got = try? await URLSession.shared.data(for: req), let answer = got.1 as? HTTPURLResponse {
                if answer.statusCode == 200 {
                    if let j = (try? JSONSerialization.jsonObject(with: got.0)) as? [String: Any],
                       let content = j["content"] as? [[String: Any]],
                       let page = ClaudeReading.parse(content.compactMap { $0["text"] as? String }.joined()) { return page }
                    problem = "its reply couldn't be understood"
                } else if answer.statusCode == 429 || answer.statusCode >= 500 {     // busy: wait and try again
                    problem = "the service was busy (\(answer.statusCode))"
                    wait = max((attempt + 1) * 8, Int(answer.value(forHTTPHeaderField: "retry-after") ?? "") ?? 0)
                } else if answer.statusCode == 401 && cred.signedIn && attempt == 0 {     // the token may have just run out
                    AntLogin.forget()
                    guard let fresh = credential() else { problem = noCredential; return nil }
                    cred = fresh
                    wait = 0
                } else {
                    problem = ClaudeReader.explain(answer.statusCode, got.0, signedIn: cred.signedIn)
                    return nil
                }
            } else {
                problem = "no connection"
            }
            try? await Task.sleep(nanoseconds: UInt64(min(wait, 60)) * 1_000_000_000)
        }
        return nil
    }
    /// Why the last page failed, for the message when a batch ends.
    static var problem = ""

    /// What a refusal means, in words, with Anthropic's own message.
    static func explain(_ status: Int, _ body: Data, signedIn: Bool = false) -> String {
        let said = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])
            .flatMap { $0["error"] as? [String: Any] }.flatMap { $0["message"] as? String } ?? ""
        let quoted = said.isEmpty ? "" : ": “\(said)”"
        switch status {
        case 401 where signedIn: return "Anthropic didn't accept your sign-in from the ant tool (401\(quoted)). In Terminal, run “ant auth login” again"
        case 401: return "Anthropic didn't accept the API key in Settings (401\(quoted)). To skip keys, sign in once with Anthropic's ant tool: in Terminal, run “brew install anthropics/tap/ant”, then “ant auth login”"
        case 403 where signedIn: return "your ant sign-in isn't allowed to do this (403\(quoted))"
        case 403: return "the API key isn't allowed to do this (403\(quoted))"
        case 400 where said.lowercased().contains("credit"): return "the API account is out of credit (400\(quoted)). Add credit at console.anthropic.com ▸ Billing"
        default: return "the service said no (\(status)\(quoted))"
        }
    }
}

/// Everything that touches Apple's image and text recognition. All of it runs on this Mac.
enum BookPhotos {
    private static let context = CIContext()
    private static let longSide: CGFloat = 2400     // pixels kept per page
    private static let pageLongSide: CGFloat = 720  // points, so a page opens at about book size

    private static func zeroed(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// Reads one photo: one page, or two if it shows an open book. Empty if the file can't be read as a picture.
    static func read(_ url: URL, style: MarkingStyle) -> [PagePhoto] {
        guard let raw = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return [] }
        let image = zeroed(raw)
        let crop = pageCrop(image)
        let (page, lines) = upright(crop ?? image)
        let printed = barcodes(image)
        func photo(_ i: CIImage, _ l: [OCRLine]) -> PagePhoto? {
            made(i, l, source: url, cropped: crop != nil, printed: printed, style: style)
        }
        // wider than tall: an open book, if both halves are full of text
        if page.extent.width > page.extent.height * 1.1 {
            let w = page.extent.width / 2, h = page.extent.height
            let left = zeroed(page.cropped(to: CGRect(x: 0, y: 0, width: w, height: h)))
            let right = zeroed(page.cropped(to: CGRect(x: w, y: 0, width: w, height: h)))
            let l = recognise(left), r = recognise(right)
            if characters(l) >= 200, characters(r) >= 200 {
                return [photo(left, l), photo(right, r)].compactMap { $0 }
            }
        }
        return photo(page, lines).map { [$0] } ?? []
    }

    /// One page from an upright picture of it and its reading. Your marks are read from the straightened photo;
    /// the PDF gets the same page with whitened paper.
    private static func made(_ i: CIImage, _ l: [OCRLine], source url: URL, cropped: Bool, printed: [String], style: MarkingStyle) -> PagePhoto? {
        guard let page = straightened(i, l), let flat = picture(page.rgba, page.w, page.h),
              let white = picture(PageFlattener.whiten(rgba: page.rgba, width: page.w, height: page.h), page.w, page.h),
              let original = jpeg(CIImage(cgImage: flat)), let j = jpeg(CIImage(cgImage: white)) else { return nil }
        var found = printed
        for n in BookPages.isbns(in: page.lines.map { $0.text }.joined(separator: "\n")) where !found.contains(n) { found.append(n) }
        return PagePhoto(source: url, jpeg: j, original: original, lines: page.lines, cropped: cropped, isbns: found,
                         passages: marked(original, clean: j, page.lines, style))
    }

    /// Makes a page again after Claude has looked at it: turned the right way up (`turn` degrees clockwise), and,
    /// for a cover, cut out of the photo and left in its own colours (whitening is for paper). Starts from the
    /// page before whitening. nil if it can't be made, when the page stays as it was.
    static func redo(_ p: PagePhoto, turn: Int, cover: Bool, style: MarkingStyle) -> PagePhoto? {
        guard let raw = CIImage(data: p.original) else { return nil }
        var image = zeroed(raw)
        let way: [Int: CGImagePropertyOrientation] = [90: .right, 180: .down, 270: .left]
        if let o = way[turn] { image = zeroed(image.oriented(o)) }
        guard cover else {
            return made(image, recognise(image), source: p.source, cropped: p.cropped, printed: p.isbns, style: style)
        }
        var cut = image, cropped = p.cropped
        if !cropped, let c = pageCrop(image) ?? coverCrop(image) { cut = c; cropped = true }
        // the camera's colours, gently corrected: exposure and colour balance, never red-eye or faces
        for f in cut.autoAdjustmentFilters(options: [.redEye: false]) {
            f.setValue(cut, forKey: kCIInputImageKey)
            if let out = f.outputImage { cut = zeroed(out) }
        }
        guard let j = jpeg(cut, quality: 0.85) else { return nil }
        return PagePhoto(source: p.source, jpeg: j, original: j, lines: recognise(cut), cropped: cropped, isbns: p.isbns)
    }

    /// A cover is a firm rectangle, so when the page finder misses it, the largest rectangle in the photo is tried.
    private static func coverCrop(_ image: CIImage) -> CIImage? {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.4
        request.maximumAspectRatio = 1
        request.minimumSize = 0.4
        request.maximumObservations = 1
        request.minimumConfidence = 0.6
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        try? handler.perform([request])
        guard let r = request.results?.first else { return nil }
        let share = BookPages.area([r.topLeft, r.topRight, r.bottomRight, r.bottomLeft])
        guard share > 0.25, share < 0.995 else { return nil }
        let size = image.extent.size
        func v(_ p: CGPoint) -> CIVector { CIVector(x: p.x * size.width, y: p.y * size.height) }
        let out = image.applyingFilter("CIPerspectiveCorrection", parameters: [
            "inputTopLeft": v(r.topLeft), "inputTopRight": v(r.topRight),
            "inputBottomRight": v(r.bottomRight), "inputBottomLeft": v(r.bottomLeft)])
        return out.extent.isInfinite || out.extent.isEmpty ? nil : zeroed(out)
    }

    /// Straightens a page by its lines of print and trims off any neighbouring page, then reads it again, so the words
    /// sit exactly where they now are. A page that wouldn't read as well straightened stays as it was.
    private static func straightened(_ image: CIImage, _ lines: [OCRLine]) -> (rgba: [UInt8], w: Int, h: Int, lines: [OCRLine])? {
        guard let master = jpeg(image, quality: 0.95), let px = pixels(master) else { return nil }
        var rgba = px.rgba, read = lines
        let w = px.w, h = px.h
        let wanted = UserDefaults.standard.object(forKey: "straightenPages") as? Bool ?? true
        if wanted, let model = PageFlattener.fit(lines, width: w, height: h) {
            let flat = PageFlattener.flatten(rgba: rgba, width: w, height: h, model)
            if let shown = picture(flat, w, h) {
                let again = recognise(CIImage(cgImage: shown))
                if BookPages.readingScore(again) >= BookPages.readingScore(lines) * 0.9 { rgba = flat; read = again }
            }
        }
        let keep = PageFlattener.pageEdges(rgba: rgba, width: w, height: h, lines: read)
        guard keep.left > 0 || keep.right < w else { return (rgba, w, h, read) }
        let width = keep.right - keep.left
        var cut = [UInt8](repeating: 255, count: width * h * 4)
        for y in 0..<h {
            let from = (y * w + keep.left) * 4
            cut.replaceSubrange((y * width * 4)..<((y + 1) * width * 4), with: rgba[from..<(from + width * 4)])
        }
        return (cut, width, h, PageFlattener.trimmed(read, width: w, left: keep.left, right: keep.right))
    }

    private static func picture(_ rgba: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData), let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The passages marked on a page of text, going by how this person marks their books.
    /// Yellow is read from the photo; pen parentheses from the whitened page, where they're clearest.
    private static func marked(_ jpeg: Data, clean: Data, _ lines: [OCRLine], _ style: MarkingStyle) -> [MarkedPassage] {
        guard lines.count >= 8 else { return [] }
        let passages = style.marginStreaks ? pixels(jpeg).map { BookMarks.passages(rgba: $0.rgba, width: $0.w, height: $0.h, lines: lines, underlines: style.underlines) } ?? [] : []
        let terms = style.parenthesisTags ? pixels(clean).map { BookMarks.keyTerms(rgba: $0.rgba, width: $0.w, height: $0.h, lines: lines) } ?? [] : []
        return BookMarks.attach(terms, to: passages)
    }

    private static func pixels(_ jpeg: Data) -> (rgba: [UInt8], w: Int, h: Int)? {
        guard let source = CGDataProvider(data: jpeg as CFData),
              let picture = CGImage(jpegDataProviderSource: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = picture.width, h = picture.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? (rgba, w, h) : nil
    }

    /// Writes marked passages onto a PDF page as Interesting highlights, one per passage, flagged to be checked.
    static func highlight(_ passages: [MarkedPassage], on page: PDFPage) {
        let size = page.bounds(for: .mediaBox).size
        for p in passages {
            let rects = p.boxes.map { CGRect(x: $0.minX * size.width, y: $0.minY * size.height,
                                             width: $0.width * size.width, height: $0.height * size.height) }
            guard let first = rects.first else { continue }
            let box = rects.dropFirst().reduce(first) { $0.union($1) }
            let a = PDFAnnotation(bounds: box, forType: .highlight, withProperties: nil)
            a.color = HighlightLevel.interesting.nsColor
            a.quadrilateralPoints = rects.flatMap { r -> [NSValue] in
                let x0 = r.minX - box.minX, x1 = r.maxX - box.minX
                let y0 = r.minY - box.minY, y1 = r.maxY - box.minY
                return [NSValue(point: NSPoint(x: x0, y: y1)), NSValue(point: NSPoint(x: x1, y: y1)),
                        NSValue(point: NSPoint(x: x0, y: y0)), NSValue(point: NSPoint(x: x1, y: y0))]
            }
            let note = BookMarks.joinContents(note: BookMarks.comment(p), quote: p.corrected)
            if !note.isEmpty { a.contents = note }
            a.userName = NSFullUserName()
            a.modificationDate = Date()
            page.addAnnotation(a)
        }
    }

    private static func characters(_ lines: [OCRLine]) -> Int { lines.reduce(0) { $0 + $1.text.count } }

    /// Finds the page in the photo and squares it up. nil if no clear page is found (the whole photo is used).
    private static func pageCrop(_ image: CIImage) -> CIImage? {
        let request = VNDetectDocumentSegmentationRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        try? handler.perform([request])
        guard let r = request.results?.first, r.confidence > 0.5 else { return nil }
        let share = BookPages.area([r.topLeft, r.topRight, r.bottomRight, r.bottomLeft])
        guard share > 0.2, share < 0.995 else { return nil }
        let size = image.extent.size
        // the shape found can cut across a curled corner, so it's opened out a little
        let cx = (r.topLeft.x + r.topRight.x + r.bottomLeft.x + r.bottomRight.x) / 4
        let cy = (r.topLeft.y + r.topRight.y + r.bottomLeft.y + r.bottomRight.y) / 4
        func v(_ p: CGPoint) -> CIVector {
            CIVector(x: min(1, max(0, cx + (p.x - cx) * 1.06)) * size.width, y: min(1, max(0, cy + (p.y - cy) * 1.06)) * size.height)
        }
        let out = image.applyingFilter("CIPerspectiveCorrection", parameters: [
            "inputTopLeft": v(r.topLeft), "inputTopRight": v(r.topRight),
            "inputBottomRight": v(r.bottomRight), "inputBottomLeft": v(r.bottomLeft)])
        return out.extent.isInfinite || out.extent.isEmpty ? nil : zeroed(out)
    }

    /// Turns the page the right way up and reads it. A phone held flat saves pictures any way round, and the saved
    /// orientation can't be trusted, so a small copy is read all four ways round.
    private static func upright(_ image: CIImage) -> (CIImage, [OCRLine]) {
        let small = smallCopy(image)
        // little print (a cover, a picture): the ink and reading tests are fooled by pictures and by a short title,
        // so the way the phone saved it stands. Vision reads sideways print too, so a page of text on its side
        // still has plenty here and goes on to be turned.
        if characters(recognise(small)) < BookPhotos.littlePrint { return (image, recognise(image)) }
        // Vision reads sideways print almost as well as upright print, so the ink decides first
        if let quarter = BookPages.turnFromInk(inkReadings(small)) {
            let turned = zeroed(image.oriented(quarters[quarter]))
            return (turned, recognise(turned))
        }
        let turns: [CGImagePropertyOrientation] = [.up, .right, .left, .down]
        let turn = BookPages.bestTurn(turns.map { BookPages.readingScore(recognise(zeroed(small.oriented($0)))) })
        let turned = turn == 0 ? image : zeroed(image.oriented(turns[turn]))
        return (turned, recognise(turned))
    }

    private static let quarters: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
    /// fewer characters than this read off a photo: a cover or a picture, not a page of print
    static let littlePrint = 300

    private static func smallCopy(_ image: CIImage) -> CIImage {
        let scale = min(1, 1400 / max(image.extent.width, image.extent.height, 1))
        return zeroed(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
    }

    private static func inkReadings(_ small: CIImage) -> [BookPages.InkReading] {
        quarters.compactMap { q in
            jpeg(zeroed(small.oriented(q)), quality: 0.9).flatMap(pixels).map { BookPages.inkReading(rgba: $0.rgba, width: $0.w, height: $0.h) }
        }
    }

    static func recognise(_ image: CIImage) -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        try? handler.perform([request])
        var out: [OCRLine] = []
        for o in request.results ?? [] {
            guard let t = o.topCandidates(1).first else { continue }
            let s = t.string
            let ranges = BookPages.wordRanges(s)
            let boxes = ranges.map { r in (try? t.boundingBox(for: r))?.boundingBox }
            // Vision sometimes gives every word the whole line's box
            let good = !boxes.contains { $0 == nil }
                && !(ranges.count >= 3 && boxes.contains { ($0?.width ?? 0) > o.boundingBox.width * 0.9 })
            let words = good ? zip(ranges, boxes).map { OCRWord(text: String(s[$0]), box: $1 ?? o.boundingBox) }
                             : BookPages.spread(ranges.map { String(s[$0]) }, across: o.boundingBox)
            out.append(OCRLine(text: s, box: o.boundingBox, words: words, confidence: t.confidence))
        }
        return out
    }

    /// An ISBN from a barcode (a back cover), if the photo shows one.
    private static func barcodes(_ image: CIImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.ean13]
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        try? handler.perform([request])
        return (request.results ?? []).compactMap { $0.payloadStringValue }.compactMap(BookPages.isbn13)
    }

    private static func jpeg(_ image: CIImage, quality level: CGFloat = 0.72) -> Data? {
        let long = max(image.extent.width, image.extent.height)
        let s = min(1, longSide / max(long, 1))
        let scaled = zeroed(image.transformed(by: CGAffineTransform(scaleX: s, y: s)))
        let box = CGRect(origin: .zero, size: CGSize(width: floor(scaled.extent.width), height: floor(scaled.extent.height)))
        guard box.width >= 1, box.height >= 1, let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: scaled.cropped(to: box), colorSpace: sRGB, options: [quality: level])
    }

    /// A one-page PDF: the words first, then the picture on top of them. The words can't be seen, but search,
    /// selection and highlighting all use them.
    static func pageData(_ p: PagePhoto) -> Data? {
        guard let source = CGDataProvider(data: p.jpeg as CFData),
              let picture = CGImage(jpegDataProviderSource: source, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let px = CGSize(width: picture.width, height: picture.height)
        let k = pageLongSide / max(px.width, px.height)
        var box = CGRect(x: 0, y: 0, width: px.width * k, height: px.height * k)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let c = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        c.beginPDFPage(nil)
        for line in p.lines {
            for w in line.words {
                let r = CGRect(x: w.box.minX * box.width, y: w.box.minY * box.height,
                               width: w.box.width * box.width, height: w.box.height * box.height)
                guard r.width > 0, r.height > 0 else { continue }
                func typeset(_ text: String, size: CGFloat) -> CTLine {
                    let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
                    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]) as CFAttributedString)
                }
                // sized to fit the word's width: stretching the text instead breaks words into s p a c e d letters
                let natural = r.height * 0.9
                let width = CTLineGetTypographicBounds(typeset(w.text, size: natural), nil, nil, nil)
                guard width > 0 else { continue }
                c.textPosition = CGPoint(x: r.minX, y: r.minY + r.height * 0.2)
                CTLineDraw(typeset(w.text + " ", size: natural * r.width / CGFloat(width)), c)     // the space keeps words apart in copied text
            }
        }
        c.draw(picture, in: box)
        c.endPDFPage()
        c.closePDF()
        return data as Data
    }

    /// Adds pages to a book's PDF (making it if needed), each where its page number says it goes. A page already
    /// there is replaced by a new photo of it, unless it has highlights, when the new one goes next to it.
    /// Returns where the first new page is, how many went in and where the new pages with no number ended up,
    /// or nil if the PDF couldn't be written.
    static func add(_ pages: [(photo: PagePhoto, label: String)], to url: URL) -> (first: Int, placed: Int, unnumbered: [Int])? {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: url.path)
        let opened = exists ? PDFDocument(url: url) : PDFDocument()
        guard let doc = opened, !doc.isLocked else { return nil }
        var held: [PDFDocument] = []          // a page needs its own document alive until the save
        var first: Int?
        var placed = 0
        var previous: Double?
        var unknowns = 0.0
        var blank: [PDFPage] = []           // new pages with no number, to ask about once the batch is in
        for (taken, label) in pages {
            let photo = label == BookPages.cover ? taken.unwhitened : taken
            guard let data = pageData(photo), let single = PDFDocument(data: data), let page = single.page(at: 0) else { continue }
            held.append(single)
            var at: Int?
            if label != BookPages.noNumber && label != BookPages.front {
                for i in 0..<doc.pageCount {
                    guard let old = doc.page(at: i), PageLabels.marked(old) == label else { continue }
                    if old.annotations.contains(where: Marginalia.isMarkup) { at = i + 1 } else { doc.removePage(at: i); at = i }
                    break
                }
            }
            if at == nil {
                let rank: Double
                if let r = BookPages.rank(label) { rank = r; unknowns = 0 } else { unknowns += 0.001; rank = (previous ?? .greatestFiniteMagnitude) + unknowns }
                let ranks = (0..<doc.pageCount).map { i in doc.page(at: i).flatMap(PageLabels.marked).flatMap(BookPages.rank) }
                at = BookPages.insertionIndex(rank: rank, among: ranks)
            }
            guard let index = at else { continue }
            doc.insert(page, at: index)
            if let placed = doc.page(at: index) {
                PageLabels.set(label, on: placed, photo: true)
                highlight(photo.passages, on: placed)
                if label == BookPages.noNumber { blank.append(placed) }
            }
            if let r = BookPages.rank(label) { previous = r }
            first = min(first ?? index, index)
            placed += 1
        }
        guard let start = first else { return nil }
        keepSummaryOnFirstPage(doc)
        let unnumbered = blank.map { doc.index(for: $0) }.filter { $0 != NSNotFound && $0 < doc.pageCount }.sorted()
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).pdfsearch-saving")
        guard withExtendedLifetime(held, { doc.write(to: tmp) }) else { try? fm.removeItem(at: tmp); return nil }
        do {
            if exists { _ = try fm.replaceItemAt(url, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: url) }
        } catch {
            try? fm.removeItem(at: tmp)
            return nil
        }
        return (start, placed, unnumbered)
    }

    /// Gives photo pages the numbers you typed and moves each to its place in the book. A page is found where it
    /// was when you were asked, or by its words if pages have gone in since, and only while it still has no number.
    /// Returns where the first of them is afterwards, or nil if the PDF couldn't be opened or saved.
    static func number(_ wanted: [(index: Int, text: String, label: String, turn: Int, remove: Bool)], in url: URL) -> Int? {
        guard let doc = PDFDocument(url: url), !doc.isLocked else { return nil }
        // the pages themselves, before anything moves
        var waiting = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.filter {
            PageLabels.isPhotoPage($0) && PageLabels.marked($0) == BookPages.noNumber
        }
        var pages: [(page: PDFPage, label: String)] = []
        var gone: [PDFPage] = []
        for w in wanted {
            func fits(_ p: PDFPage) -> Bool { waiting.contains(where: { $0 === p }) && (p.string ?? "") == w.text }
            var found: PDFPage?
            if let p = doc.page(at: w.index), fits(p) { found = p }
            if found == nil { found = waiting.first(where: fits) }
            guard let page = found else { continue }
            waiting.removeAll { $0 === page }
            if w.remove { gone.append(page); continue }
            if w.turn % 360 != 0 { page.rotation = ((page.rotation + w.turn) % 360 + 360) % 360 }
            pages.append((page: page, label: w.label))
        }
        guard !pages.isEmpty || !gone.isEmpty else { return nil }
        // a page taken out: "About this paper" moves on first if it was on that page
        for page in gone {
            let at = doc.index(for: page)
            guard at != NSNotFound, doc.pageCount > 1 else { continue }
            if at == 0, let next = doc.page(at: 1) {
                for a in page.annotations where Marginalia.isSummary(a) { page.removeAnnotation(a); next.addAnnotation(a) }
            }
            doc.removePage(at: at)
        }
        for p in pages where !p.label.isEmpty { PageLabels.set(p.label, on: p.page, photo: true) }
        for p in pages {
            guard !p.label.isEmpty, let rank = BookPages.rank(p.label) else { continue }
            let at = doc.index(for: p.page)
            guard at != NSNotFound else { continue }
            doc.removePage(at: at)
            let ranks = (0..<doc.pageCount).map { i in doc.page(at: i).flatMap(PageLabels.marked).flatMap(BookPages.rank) }
            doc.insert(p.page, at: BookPages.insertionIndex(rank: rank, among: ranks))
        }
        keepSummaryOnFirstPage(doc)
        let first = pages.map { doc.index(for: $0.page) }.filter { $0 != NSNotFound }.min() ?? 0
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).pdfsearch-saving")
        guard doc.write(to: tmp) else { try? fm.removeItem(at: tmp); return nil }
        do { _ = try fm.replaceItemAt(url, withItemAt: tmp) } catch { try? fm.removeItem(at: tmp); return nil }
        return first
    }

    /// A picture turned clockwise by a number of degrees (90, 180, 270), to show a page as it will be turned.
    static func turned(_ image: NSImage, by degrees: Int) -> NSImage {
        let d = ((degrees % 360) + 360) % 360
        guard d != 0, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let way: CGImagePropertyOrientation = d == 90 ? .right : d == 180 ? .down : .left
        let ci = zeroed(CIImage(cgImage: cg).oriented(way))
        guard let out = context.createCGImage(ci, from: ci.extent) else { return image }
        return NSImage(cgImage: out, size: NSSize(width: ci.extent.width, height: ci.extent.height))
    }

    /// Small pictures of a PDF's pages, with their words, for asking about them.
    static func pictures(of indices: [Int], in url: URL) -> [Int: (picture: NSImage, text: String)] {
        guard let doc = PDFDocument(url: url) else { return [:] }
        var out: [Int: (picture: NSImage, text: String)] = [:]
        for i in indices {
            guard let p = doc.page(at: i) else { continue }
            out[i] = (picture: p.thumbnail(of: NSSize(width: 480, height: 640), for: .mediaBox), text: p.string ?? "")
        }
        return out
    }

    /// Photo pages that are still waiting for a number.
    static func unnumbered(in url: URL) -> [Int] {
        guard let doc = PDFDocument(url: url) else { return [] }
        return (0..<doc.pageCount).filter { i in
            guard let p = doc.page(at: i) else { return false }
            return PageLabels.isPhotoPage(p) && PageLabels.marked(p) == BookPages.noNumber
        }
    }

    /// "About this paper" is read from page 1, so it has to stay there when a page goes in front of it.
    static func keepSummaryOnFirstPage(_ doc: PDFDocument) {
        guard doc.pageCount > 1, let top = doc.page(at: 0) else { return }
        for i in 1..<doc.pageCount {
            guard let p = doc.page(at: i) else { continue }
            for a in p.annotations where Marginalia.isSummary(a) { p.removeAnnotation(a); top.addAnnotation(a) }
        }
    }

    /// Moves a photo into a folder, never over another file. False if it couldn't be moved.
    static func move(_ url: URL, into folder: String) -> Bool {
        let fm = FileManager.default
        guard (try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)) != nil else { return false }
        let stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var dest = URL(fileURLWithPath: folder).appendingPathComponent(url.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = URL(fileURLWithPath: folder).appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        return (try? fm.moveItem(at: url, to: dest)) != nil
    }

    static func hasCover(_ url: URL) -> Bool {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return false }
        return PageLabels.marked(page) == BookPages.cover
    }
    /// A PDF made from photos, which can grow, rather than a full book or chapter, which is left alone.
    static func isPhotoBook(_ url: URL) -> Bool {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0, let page = doc.page(at: 0) else { return false }
        return PageLabels.isPhotoPage(page)
    }
}

extension BookPhotos {
    /// Whether books from photos get the publisher's cover (Settings, on unless turned off).
    static var coversFromInternet: Bool { UserDefaults.standard.object(forKey: "coverFromInternet") as? Bool ?? true }

    /// The publisher's cover, from Open Library or Google Books (`Thumbnails.cover`, large), made into the book's
    /// first page and labelled cover. A photographed cover at the front is replaced, unless it has highlights or
    /// notes. A cover page with no words is taken to be from the internet already and kept, unless `again`.
    /// Returns how many pages the old first page moved down (1, or 0 if a cover was replaced), or nil if nothing
    /// changed (no cover found, no connection, or nothing to do).
    static func coverFromInternet(isbns: String, book: String?, in url: URL, again: Bool = false) -> Int? {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0, let top = doc.page(at: 0) else { return nil }
        var replace = false
        if PageLabels.marked(top) == BookPages.cover {
            if top.annotations.contains(where: Marginalia.isMarkup) { return nil }
            let words = (top.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty && !again { return nil }
            replace = true
        }
        guard case .found(let data) = Thumbnails.cover(isbns, book: book, large: true),
              let image = CIImage(data: data), let picture = jpeg(image, quality: 0.92) else { return nil }
        let photo = PagePhoto(source: url, jpeg: picture, original: picture, lines: [], cropped: true, isbns: [])
        guard let pdfData = pageData(photo), let single = PDFDocument(data: pdfData), let page = single.page(at: 0) else { return nil }
        doc.insert(page, at: 0)
        if let placed = doc.page(at: 0) { PageLabels.set(BookPages.cover, on: placed, photo: true) }
        keepSummaryOnFirstPage(doc)         // "About this paper" moves onto the new first page
        if replace { doc.removePage(at: 1) }
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).pdfsearch-saving")
        guard withExtendedLifetime(single, { doc.write(to: tmp) }) else { try? fm.removeItem(at: tmp); return nil }
        do { _ = try fm.replaceItemAt(url, withItemAt: tmp) } catch { try? fm.removeItem(at: tmp); return nil }
        return replace ? 0 : 1
    }
}

extension Library {
    /// File ▸ Get Cover from the Internet: the open book from photos gets the publisher's cover as page 1.
    func coverForOpenBook() {
        guard let path = Viewer.current?.path, !path.isEmpty else { showFlash("Open a book made from photos first."); return }
        let url = URL(fileURLWithPath: path)
        guard BookPhotos.isPhotoBook(url) else { showFlash("This only changes books made from photos."); return }
        let e = bib.entry(forPath: path)
        let isbns = Thumbnails.isbns(e?.fields["isbn"]) ?? ""
        let book = e.flatMap { $0.title.isEmpty ? nil : $0.title + "|" + ($0.people.first.map(BibEntry.lastName) ?? "") }
        guard !isbns.isEmpty || book != nil else { showFlash("This book has no ISBN or title in library.bib to look up.", seconds: 8); return }
        showFlash("Looking for the cover…", seconds: 40)
        let before = photoTask
        photoTask = Task { @MainActor in
            await before?.value
            // this PDF may be open: save it and close it, so nothing can write the old copy back over the new one
            if Viewer.current?.path == path { Viewer.current?.close() } else { Viewer.current?.flushSave() }
            let moved = await Task.detached(priority: .userInitiated) {
                BookPhotos.coverFromInternet(isbns: isbns, book: book, in: url, again: true)
            }.value
            openPage(path, 0)
            guard moved != nil else {
                showFlash("No cover was found at Open Library or Google Books, or there's no connection. Nothing changed.", seconds: 8)
                return
            }
            refresh()
            showFlash("The publisher's cover is now page 1.", seconds: 6)
        }
    }

    /// The cover for books filed from photos: ISBNs and "title|author" for `Thumbnails.cover`.
    fileprivate static func coverQuery(_ fields: [String: String]) -> (isbns: String, book: String?) {
        let title = fields["title"] ?? ""
        let first = (fields["author"] ?? fields["editor"] ?? "").components(separatedBy: " and ").first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return (Thumbnails.isbns(fields["isbn"]) ?? "", title.isEmpty ? nil : title + "|" + (first.isEmpty ? "" : BibEntry.lastName(first)))
    }
}

extension Library {
    static let photoTypes: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"]
    static func isPhoto(_ url: URL) -> Bool { photoTypes.contains(url.pathExtension.lowercased()) }

    func choosePhotos() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        panel.prompt = "Add"
        panel.message = "Choose photos of book pages. Include the copyright page for a new book."
        if panel.runModal() == .OK { addPhotos(panel.urls) }
    }

    /// The one place to put photos of book pages. PDF Search empties it whenever it comes to the front:
    /// filed photos go to Done/<key>, photos it couldn't file go to Not Filed/<key> (or the ISBN, or
    /// "Unknown book <date>"). Your originals are never deleted.
    static var photoInbox: String { Paths.papers + "/Book Photos" }

    func openPhotoInbox() {
        try? FileManager.default.createDirectory(atPath: Library.photoInbox, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: Library.photoInbox, isDirectory: true))
    }

    /// Photos waiting in the inbox, with their sizes.
    private func inboxPhotos() -> [URL: Int] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: Library.photoInbox, isDirectory: true),
                                                                  includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        var out: [URL: Int] = [:]
        for u in items where Library.isPhoto(u) && !photoQueued.contains(u.path) {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), let size = v.fileSize, size > 0 else { continue }
            // Finder dates a file 1984 while it's still copying
            if let d = v.contentModificationDate, d.timeIntervalSince1970 < 473_385_600 { continue }
            out[u] = size
        }
        return out
    }

    /// Looks in the inbox (when the app comes to the front). A photo is taken once its size has stopped
    /// changing, so one still being copied waits.
    func checkPhotoInbox() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.papers) else { return }     // the stick isn't plugged in
        try? fm.createDirectory(atPath: Library.photoInbox, withIntermediateDirectories: true)
        let first = inboxPhotos()
        guard !first.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let second = self.inboxPhotos()
            let ready = second.filter { first[$0.key] == $0.value }.map { $0.key }
            if !ready.isEmpty { self.addPhotos(ready) }
            if ready.count < second.count { self.checkPhotoInbox() }
        }
    }

    /// Finds citation details for imported PDFs in the background, with no cards. Only details that match the PDF
    /// are kept; anything else stays searchable with no entry. `inPlace` leaves files where they are (a folder you
    /// added); otherwise each is copied into Papers/Library, and your original stays put but is no longer searched.
    func lookUpDetails(_ urls: [URL], inPlace: Bool) {
        let before = photoTask
        photoTask = Task { @MainActor in
            await before?.value
            let wanted = urls.filter { bib.entry(forPath: $0.standardizedFileURL.path) == nil }
            guard !wanted.isEmpty else { return }
            var found = 0
            for (i, u) in wanted.enumerated() {
                showFlash("Looking up details: \(i + 1) of \(wanted.count)…", seconds: 60)
                if let m = await details(for: u) {
                    let key = m.key(existing: bib.libraryKeys)
                    if addToLibrary(type: m.kind.bibType, key: key, fields: m.fields, file: u, move: false, inPlace: inPlace, quiet: true) { found += 1 }
                }
                try? await Task.sleep(nanoseconds: 300_000_000)     // be gentle with the lookup services
            }
            reloadBib(force: true)
            refresh()
            let missed = wanted.count - found
            showFlash("Found details for \(found) of \(wanted.count) PDFs." + (missed == 0 ? "" : " To fix the rest, right-click ▸ Look Up Citation Details…"), seconds: 15)
        }
    }

    @MainActor
    private func details(for url: URL) async -> AddPaperModel? {
        let m = AddPaperModel(file: url)
        await m.start()
        guard !m.title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if !m.isbn.isEmpty && m.doi.isEmpty { return m }     // a book, found by its ISBN (checked by its check digit)
        let front = await Task.detached(priority: .utility) { () -> String in
            guard let doc = PDFDocument(url: url) else { return "" }
            return (0..<min(8, doc.pageCount)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
        }.value
        return BookPages.titleAppears(m.title, in: front) ? m : nil
    }

    /// Turns photos into book pages. Batches run one after another, in the background.
    func addPhotos(_ urls: [URL]) {
        let fresh = urls.filter { !photoQueued.contains($0.path) }
        guard !fresh.isEmpty else { return }
        photoQueued.formUnion(fresh.map { $0.path })
        let before = photoTask
        photoTask = Task { @MainActor in
            await before?.value
            await importPhotos(fresh)
        }
    }

    @MainActor
    private func importPhotos(_ urls: [URL]) async {
        // right after launch the bibliography may not be loaded yet, and a known book would look new
        var waited = 0
        while bib.entries.isEmpty, waited < 50, FileManager.default.fileExists(atPath: Paths.libraryBib) {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
        if bib.entries.isEmpty, FileManager.default.fileExists(atPath: Paths.libraryBib) {
            photoQueued.subtract(urls.map { $0.path })
            showFlash("Couldn't read library.bib, so the photos weren't filed.", seconds: 15)
            return
        }
        Viewer.current?.flushSave()
        let style = MarkingStyle.load(from: Library.photoInbox)
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var photos: [PagePhoto] = []
        var unreadable: [URL] = []
        var read = [[PagePhoto]](repeating: [], count: sorted.count)
        showFlash("Reading photo 1 of \(sorted.count)…", seconds: 120)
        await withTaskGroup(of: (Int, [PagePhoto]).self) { group -> Void in     // four photos at a time, kept in order
            var next = 0, finished = 0
            while next < min(4, sorted.count) {
                let i = next, u = sorted[i]
                next += 1
                group.addTask(priority: .userInitiated) { (i, BookPhotos.read(u, style: style)) }
            }
            while let done = await group.next() {
                read[done.0] = done.1
                finished += 1
                showFlash("Reading photo \(min(finished + 1, sorted.count)) of \(sorted.count)…", seconds: 120)
                if next < sorted.count {
                    let i = next, u = sorted[i]
                    next += 1
                    group.addTask(priority: .userInitiated) { (i, BookPhotos.read(u, style: style)) }
                }
            }
        }
        for (i, u) in sorted.enumerated() {
            if read[i].isEmpty { unreadable.append(u) }
            photos += read[i]
        }
        var numbers = photos.map { BookPages.printedNumber($0.lines, cropped: $0.cropped, handwritten: style.handwrittenPageNumbers) }
        var kinds = [String?](repeating: nil, count: photos.count)      // cover, back, copyright or page, from Claude
        var turns = [Int](repeating: 0, count: photos.count)
        var unread = 0
        if ClaudeReader.available {
            func use(_ i: Int, _ page: ClaudePage) {
                photos[i].passages = ClaudeReading.apply(page, to: photos[i].passages, lines: photos[i].lines)
                if let n = page.number { numbers[i] = n }
                kinds[i] = page.kind
                turns[i] = page.turn
                if page.kind == BookPages.cover || page.kind == BookPages.back { numbers[i] = nil }
            }
            // every page, covers and nearly empty pages too: Claude says which way up each one is and what it is
            let wanted = Array(photos.indices)
            var finished = 0
            var missed: [Int] = []
            for batch in stride(from: 0, to: wanted.count, by: 8) {     // eight pages at a time
                showFlash("Claude is reading page \(min(finished + 1, wanted.count)) of \(wanted.count)…", seconds: 180)
                let some = wanted[batch..<min(batch + 8, wanted.count)]
                let answers = await withTaskGroup(of: (Int, ClaudePage?).self) { group -> [(Int, ClaudePage?)] in
                    for i in some { let p = photos[i]; group.addTask { (i, await ClaudeReader.read(p, style: style)) } }
                    var all: [(Int, ClaudePage?)] = []
                    for await a in group { all.append(a) }
                    return all
                }
                for (i, answer) in answers {
                    finished += 1
                    guard let page = answer else { missed.append(i); continue }
                    use(i, page)
                }
            }
            // anything that failed in the rush gets a turn of its own
            for i in missed.sorted() {
                showFlash("Claude is rereading a page…", seconds: 180)
                guard let page = await ClaudeReader.read(photos[i], style: style) else { unread += 1; continue }
                use(i, page)
            }
            // a page the wrong way up is turned and read again, and Claude checks it once more; a cover is cut out
            // and keeps its colours
            for i in photos.indices where turns[i] != 0 || kinds[i] == BookPages.cover {
                showFlash(turns[i] != 0 ? "Turning a page the right way up…" : "Tidying the cover…", seconds: 180)
                for _ in 0..<3 {
                    let turn = turns[i], cover = kinds[i] == BookPages.cover, before = photos[i]
                    guard let again = await Task.detached(priority: .userInitiated, operation: {
                        BookPhotos.redo(before, turn: turn, cover: cover, style: style)
                    }).value else { break }
                    photos[i] = again
                    turns[i] = 0
                    guard turn != 0, let page = await ClaudeReader.read(again, style: style) else { break }
                    use(i, page)
                    // done once it reads the right way up and is still what it was taken for
                    if turns[i] == 0 && (kinds[i] == BookPages.cover) == cover { break }
                }
            }
        }
        // an ISBN on a numbered page is another book being mentioned, not this one's
        for i in photos.indices where numbers[i] != nil { photos[i].isbns = [] }
        let shots = photos.indices.map { (isbns: photos[$0].isbns, numbered: numbers[$0] != nil) }
        var messages: [String] = []
        var asks: [(path: String, pages: [Int])] = []                // pages to ask you the numbers of, at the end
        var outcome: [URL: (folder: String, filed: Bool)] = [:]     // where each photo goes next
        for group in BookPages.groups(shots) {
            let pages = group.map { photos[$0] }
            let done = await fileBook(pages, numbers: group.map { numbers[$0] }, kinds: group.map { kinds[$0] })
            messages.append(done.message)
            if let path = done.path, !done.unnumbered.isEmpty { asks.append((path: path, pages: done.unnumbered)) }
            for p in pages where outcome[p.source]?.filed != true { outcome[p.source] = (done.folder, done.filed) }
        }
        if !unreadable.isEmpty { messages.append("\(unreadable.count) file\(unreadable.count == 1 ? "" : "s") couldn't be read as a photo.") }
        if unread > 0 { messages.append("Claude couldn't read \(unread) page\(unread == 1 ? "" : "s"), so they use the Mac's reading: \(ClaudeReader.problem).") }
        // empty the inbox into a folder named for the book; a photo that can't be moved stays queued, so it
        // isn't read again and again
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let nameless = "Unknown book " + f.string(from: Date())
        var parked = Set<String>()
        for u in urls {
            let inInbox = u.deletingLastPathComponent().path == URL(fileURLWithPath: Library.photoInbox).path
            guard inInbox else { photoQueued.remove(u.path); continue }
            let filed = outcome[u]?.filed == true
            let name = (outcome[u]?.folder).flatMap { $0.isEmpty ? nil : $0 } ?? nameless
            if !filed { parked.insert(name) }
            if BookPhotos.move(u, into: Library.photoInbox + (filed ? "/Done/" : "/Not Filed/") + name) { photoQueued.remove(u.path) }
        }
        if !parked.isEmpty { messages.append("Not filed: see Book Photos/Not Filed/" + parked.sorted().joined(separator: ", ") + ".") }
        showFlash(messages.joined(separator: " "), seconds: 20)
        await askPageNumbers(asks)
    }

    /// Shows each page that has no number, one at a time, and asks what number is printed on it. Pages you skip
    /// keep "?" until File ▸ Number Pages Without Numbers…
    @MainActor
    func askPageNumbers(_ asks: [(path: String, pages: [Int])]) async {
        var questions: [PageQuestion] = []
        for a in asks {
            let url = URL(fileURLWithPath: a.path), pages = a.pages
            let pictures = BookPhotos.pictures(of: pages, in: url)      // a few small pictures: quick enough here
            let book = (a.path as NSString).lastPathComponent.replacingOccurrences(of: ".pdf", with: "")
            for i in pages {
                guard let shown = pictures[i] else { continue }
                questions.append(PageQuestion(path: a.path, book: book, index: i, text: shown.text, picture: shown.picture))
            }
        }
        guard !questions.isEmpty else { return }
        // still asking about an earlier batch: ask about those pages and these together
        let asking = (pageQuestions?.questions ?? []).filter { q in !questions.contains { $0.path == q.path && $0.text == q.text } }
        pageQuestions = PageQuestions(questions: asking + questions)
    }

    /// File ▸ Number Pages Without Numbers…: asks about the open book's photo pages that are still "?".
    func askUnnumbered() {
        guard let path = Viewer.current?.path, !path.isEmpty else { showFlash("Open a book made from photos first."); return }
        Viewer.current?.flushSave()
        let pages = BookPhotos.unnumbered(in: URL(fileURLWithPath: path))
        guard !pages.isEmpty else { showFlash("Every photo page in this PDF has a number."); return }
        Task { @MainActor in await askPageNumbers([(path: path, pages: pages)]) }
    }

    /// Saves the numbers you gave, moves those pages to their places, and opens the book at the first of them.
    func numberPages(_ answers: [PageAnswer]) {
        let byBook = Dictionary(grouping: answers, by: { $0.question.path })
        guard !byBook.isEmpty else { return }
        let before = photoTask
        photoTask = Task { @MainActor in
            await before?.value
            for (path, list) in byBook {
                // this PDF may be open: save it and close it, so nothing can write the old copy back over the new one
                if Viewer.current?.path == path { Viewer.current?.close() } else { Viewer.current?.flushSave() }
                let url = URL(fileURLWithPath: path)
                let wanted = list.map { (index: $0.question.index, text: $0.question.text, label: $0.label, turn: $0.turn, remove: $0.remove) }
                guard let first = await Task.detached(priority: .userInitiated, operation: { BookPhotos.number(wanted, in: url) }).value else {
                    showFlash("Couldn't save the page numbers to \(url.lastPathComponent).", seconds: 10)
                    continue
                }
                refresh()
                if let doc = PDFDocument(url: url), !Marginalia.collect(doc).isEmpty {
                    afterSave(path: path, notes: Marginalia.collect(doc), summary: Marginalia.summary(doc))
                }
                openPage(path, first)
                let removed = list.filter { $0.remove }.count, numbered = list.filter { !$0.remove && !$0.label.isEmpty }.count
                let turned = list.filter { !$0.remove && $0.turn != 0 }.count
                var said: [String] = []
                if numbered > 0 { said.append(numbered == 1 ? "Page number saved" : "\(numbered) page numbers saved") }
                if turned > 0 { said.append(turned == 1 ? "1 page turned" : "\(turned) pages turned") }
                if removed > 0 { said.append(removed == 1 ? "1 page taken out (its photo is still in Book Photos ▸ Done)" : "\(removed) pages taken out (their photos are still in Book Photos ▸ Done)") }
                let sentence = said.isEmpty ? "Nothing changed." : said.joined(separator: "; ") + "."
                showFlash(sentence, seconds: 6)
            }
        }
    }

    /// What's known about the book in a batch: an entry already in library.bib, or the details of a new one.
    private enum Book { case known(BibEntry), new(type: String, key: String, fields: [String: String]), unknown(String) }

    @MainActor
    private func identify(_ photos: [PagePhoto]) async -> Book {
        let books = bib.entries.filter { $0.inLibrary && $0.type == "book" }
        var wanted: [String] = []
        for p in photos { for i in p.isbns where !wanted.contains(i) { wanted.append(i) } }
        for i in wanted {
            if let e = books.first(where: { BookPages.isbnList($0.fields["isbn"] ?? "").contains(i) }) { return .known(e) }
        }
        for i in wanted {
            guard let b = await Lookup.book(isbn: i) else { continue }
            let title = Lookup.clean(b.title)
            let names = b.authors.map(Lookup.lastFirst)
            let last = names.first.map(BibEntry.lastName) ?? ""
            let same = books.first { e in
                BookPages.shortTitle(e.title) == BookPages.shortTitle(title)
                    && (last.isEmpty || e.people.contains { BibIndex.fold(BibEntry.lastName($0)) == BibIndex.fold(last) })
                    && (e.fields["isbn"] == nil || e.year == b.year)      // a different edition has different pages
            }
            if let e = same { return .known(e) }
            var f: [String: String] = ["title": title, "year": b.year, "publisher": b.publisher, "address": b.place, "isbn": i]
            if !names.isEmpty { f["author"] = names.joined(separator: " and ") }
            let key = CiteKey.make(lastName: last, year: b.year, title: title, existing: bib.libraryKeys)
            return .new(type: "book", key: key, fields: f.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty })
        }
        if !wanted.isEmpty { return .unknown("No details found online for ISBN \(wanted[0]).") }
        let heads = photos.map { BookPages.runningHeads($0.lines, cropped: $0.cropped) }
        if let key = BookPages.bookForHeads(heads, books: books.map { (key: $0.key, title: $0.title) }),
           let e = books.first(where: { $0.key == key }) { return .known(e) }
        return .unknown("No ISBN, and the page headers didn't match a book in your library.")
    }

    /// Files one book's photos, and says what happened and whether they were filed.
    @MainActor
    private func fileBook(_ photos: [PagePhoto], numbers: [String?], kinds: [String?]) async
        -> (message: String, filed: Bool, folder: String, path: String?, unnumbered: [Int]) {
        showFlash("Finding the book…", seconds: 120)
        let book = await identify(photos)
        let fm = FileManager.default
        func labelled(cover has: Bool) -> [(photo: PagePhoto, label: String)] {
            let labels = BookPages.labels(numbers: numbers, isbnPage: photos.map { !$0.isbns.isEmpty },
                                          characters: photos.map { $0.text.count }, hasCover: has, kinds: kinds)
            return Array(zip(photos, labels)).map { (photo: $0.0, label: $0.1) }
        }
        func place(_ pages: [(photo: PagePhoto, label: String)], in url: URL) async -> (first: Int, placed: Int, unnumbered: [Int])? {
            await Task.detached(priority: .userInitiated) { BookPhotos.add(pages, to: url) }.value
        }
        // so highlights reach the paper note and My Notes straight away
        func mirror(_ path: String) {
            guard photos.contains(where: { !$0.passages.isEmpty }), let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return }
            afterSave(path: path, notes: Marginalia.collect(doc), summary: Marginalia.summary(doc))
        }
        // the publisher's cover goes in front (Settings); pages to ask about move down with it
        func publisherCover(_ fields: [String: String], in url: URL, _ done: inout (first: Int, placed: Int, unnumbered: [Int])) async -> String {
            guard BookPhotos.coversFromInternet else { return "" }
            let q = Library.coverQuery(fields)
            guard !q.isbns.isEmpty || q.book != nil else { return "" }
            showFlash("Getting the book's cover…", seconds: 40)
            guard let moved = await Task.detached(priority: .userInitiated, operation: {
                BookPhotos.coverFromInternet(isbns: q.isbns, book: q.book, in: url)
            }).value else { return "" }
            done.unnumbered = done.unnumbered.map { $0 + moved }
            done.first = moved == 0 ? done.first : done.first + moved
            return " The publisher's cover is page 1."
        }
        func summary(_ pages: [(photo: PagePhoto, label: String)], placed: Int, _ key: String) -> String {
            let blank = pages.filter { $0.label == BookPages.noNumber }.count
            let note = blank == 0 ? "" : " \(blank) with no readable page number: you'll be asked for \(blank == 1 ? "it" : "them")."
            let lost = pages.count - placed
            let failed = lost == 0 ? "" : " \(lost) couldn't be added."
            let marked = photos.reduce(0) { $0 + $1.passages.count }
            let found = marked == 0 ? "" : " \(marked) marked passage\(marked == 1 ? "" : "s") highlighted."
            return "Added \(placed) page\(placed == 1 ? "" : "s") to @\(key).\(found)\(note)\(failed)"
        }
        switch book {
        case .unknown(let why):
            let isbn = photos.lazy.flatMap({ $0.isbns }).first
            return (why + " Nothing was filed. Add a photo of the book's copyright page and try again.", false, isbn.map { "ISBN " + $0 } ?? "", nil, [])
        case .known(let e):
            let dest = URL(fileURLWithPath: Paths.libraryFolder + "/" + e.key + ".pdf")
            let own = e.file.map { URL(fileURLWithPath: $0) } ?? dest
            if fm.fileExists(atPath: own.path), !BookPhotos.isPhotoBook(own) {
                return ("You already have @\(e.key) as a PDF, so these photos were not added to it.", false, e.key, nil, [])
            }
            do { try fm.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true) } catch { return ("Couldn't save the pages: \(error.localizedDescription)", false, e.key, nil, []) }
            // this PDF may be open: save it and close it, so nothing can write the old copy back over the new one
            if Viewer.current?.path == own.path { Viewer.current?.close() } else { Viewer.current?.flushSave() }
            let pages = labelled(cover: BookPhotos.hasCover(own))
            guard var done = await place(pages, in: own) else { return ("Couldn't save the pages to @\(e.key).", false, e.key, nil, []) }
            let got = await publisherCover(e.fields, in: own, &done)
            refresh()
            mirror(own.path)
            openPage(own.path, done.first)
            return (summary(pages, placed: done.placed, e.key) + got, true, e.key, own.path, done.unnumbered)
        case .new(let type, let key, let fields):
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString + ".pdf")
            let pages = labelled(cover: false)
            guard var done = await place(pages, in: tmp) else { return ("Couldn't make a PDF for @\(key).", false, key, nil, []) }
            let got = await publisherCover(fields, in: tmp, &done)
            guard addToLibrary(type: type, key: key, fields: fields, file: tmp, move: true) else { return ("Couldn't add @\(key).", false, key, nil, []) }
            let path = Paths.libraryFolder + "/" + key + ".pdf"
            mirror(path)
            return (summary(pages, placed: done.placed, key) + got, true, key, path, done.unnumbered)
        }
    }

    private func openPage(_ path: String, _ index: Int) {
        linkRequest = LinkRequest(path: path, page: index + 1, n: (linkRequest?.n ?? 0) + 1)
    }
}

// MARK: - SQLite (full-text index)

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private let PAGE_SLOTS = 100_000  // fts rowid = fileID * PAGE_SLOTS + page  (page 0 = file name)
private let NOTE_SLOTS = 10_000   // notes rowid = fileID * NOTE_SLOTS + n (PDF notes), or negative for your Markdown notes

/// A note that matched a search (see DB.searchNotes).
struct NoteRow {
    let rowid: Int
    let filePath: String        // the PDF ("h", "s")
    let notePath: String        // the .md file ("o")
    let pdf: String             // "o": its frontmatter pdf (relative to Papers, as written)
    let key: String             // "o": its citekey or file name
    let kind: String
    let page: Int
    let label: String
    let quote: String
    let comment: String
    let quoteHL: String         // snippets with \u{2}…\u{3} around matches
    let commentHL: String
    let score: Double
}

final class Stmt {
    let s: OpaquePointer
    init(_ s: OpaquePointer) { self.s = s }
    deinit { sqlite3_finalize(s) }

    func bind(_ args: [Any?]) {
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            if let v = a as? Int { sqlite3_bind_int64(s, idx, Int64(v)) }
            else if let v = a as? Double { sqlite3_bind_double(s, idx, v) }
            else if let v = a as? String { sqlite3_bind_text(s, idx, v, -1, SQLITE_TRANSIENT) }
            else { sqlite3_bind_null(s, idx) }
        }
    }
    @discardableResult func step() -> Bool { sqlite3_step(s) == SQLITE_ROW }
    func reset() { sqlite3_reset(s); sqlite3_clear_bindings(s) }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    func text(_ i: Int32) -> String {
        guard let c = sqlite3_column_text(s, i) else { return "" }
        return String(cString: c)
    }
}

final class DB {
    private var db: OpaquePointer?

    init(path: String) {
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            db = nil
        }
        sqlite3_busy_timeout(db, 5000)
    }

    private var lastError: String { db == nil ? "can't open file" : String(cString: sqlite3_errmsg(db)) }

    @discardableResult private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    /// While set, a query on this connection stops (SQLITE_INTERRUPT, so `step` returns false) as soon as `check`
    /// returns true. Searches use it so one overtaken by more typing doesn't run to the end (2.22.1).
    /// Set and cleared on one queue only (Library's readQ).
    private var stopCheck: (() -> Bool)?
    func stopWhen(_ check: (() -> Bool)?) {
        stopCheck = check
        guard let db = db else { return }
        if check == nil { sqlite3_progress_handler(db, 0, nil, nil); return }
        sqlite3_progress_handler(db, 1000, { ctx in
            guard let ctx = ctx else { return 0 }
            return Unmanaged<DB>.fromOpaque(ctx).takeUnretainedValue().stopCheck?() == true ? 1 : 0
        }, Unmanaged.passUnretained(self).toOpaque())
    }
    private func prepare(_ sql: String, _ args: [Any?] = []) -> Stmt? {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s = s else { return nil }
        let st = Stmt(s)
        st.bind(args)
        return st
    }
    private func run(_ sql: String, _ args: [Any?] = []) { prepare(sql, args)?.step() }

    func setup() -> String? {
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA synchronous=NORMAL")
        let ok = exec("""
            CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL,
                                             mtime REAL, size INTEGER, npages INTEGER, chars INTEGER);
            CREATE TABLE IF NOT EXISTS folders(path TEXT PRIMARY KEY, name TEXT);
            CREATE TABLE IF NOT EXISTS excluded(path TEXT PRIMARY KEY);
            CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(body, tokenize = 'unicode61 remove_diacritics 2');
            CREATE VIRTUAL TABLE IF NOT EXISTS notes USING fts5(quote, comment, kind UNINDEXED, page UNINDEXED,
                                                                label UNINDEXED, tokenize = 'unicode61 remove_diacritics 2');
            CREATE TABLE IF NOT EXISTS notefiles(id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL,
                                                 mtime REAL, pdf TEXT, key TEXT);
            """)
        exec("ALTER TABLE folders ADD COLUMN name TEXT")  // older indexes; harmless if it already exists
        // Recently Edited: newest highlight/note date found in the PDF, and the time of each save made here
        exec("ALTER TABLE files ADD COLUMN edited REAL")
        exec("CREATE TABLE IF NOT EXISTS edits(path TEXT PRIMARY KEY, time REAL)")
        // Recently Added: when each file first arrived. Its own table, because `store` replaces a file's row on every re-read.
        exec("CREATE TABLE IF NOT EXISTS added(path TEXT PRIMARY KEY, time REAL)")
        // Recently Viewed (2.25): when each paper was last opened for a few seconds, and the page you were on (1-based).
        // Kept by Clear Index, like `added`.
        exec("CREATE TABLE IF NOT EXISTS viewed(path TEXT PRIMARY KEY, time REAL, page INTEGER)")
        // Index version 2 adds My Notes: read every PDF once more so its highlights and notes are indexed too.
        var version = 0
        if let st = prepare("PRAGMA user_version"), st.step() { version = st.int(0) }
        if ok && version < 2 {
            exec("UPDATE files SET mtime = 0")
            exec("PRAGMA user_version = 2")
        }
        // Index version 3: files already here are dated by when the file was created; new ones by when they arrive.
        if ok && version < 3 {
            var paths: [String] = []
            if let st = prepare("SELECT path FROM files") { while st.step() { paths.append(st.text(0)) } }
            exec("BEGIN")
            for p in paths {
                let d = (try? FileManager.default.attributesOfItem(atPath: p))?[.creationDate] as? Date
                run("INSERT OR IGNORE INTO added(path, time) VALUES (?,?)", [p, d?.timeIntervalSince1970 ?? 0])
            }
            exec("COMMIT")
            exec("PRAGMA user_version = 3")
        }
        return ok ? nil : "Couldn't open the index: \(lastError)"
    }

    /// SQL + arguments that limit `files` to one added folder (byte-wise prefix range on the path).
    private func scopeFilter(_ scope: String?) -> (sql: String, args: [Any?]) {
        guard let s = scope else { return ("", []) }
        return (" AND files.path >= ? AND files.path < ?", [s + "/", s + "0"])
    }

    /// Added folders plus up to two levels of folders inside them (skipped when there are more than 40,
    /// e.g. Zotero's storage folders).
    func folderList() -> [Folder] {
        var roots: [(path: String, name: String)] = []
        if let st = prepare("SELECT path, name FROM folders") {
            while st.step() {
                let name = sqlite3_column_type(st.s, 1) == SQLITE_NULL ? nil : st.text(1)
                roots.append((st.text(0), name ?? DB.defaultName(st.text(0))))
            }
        }
        roots.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var paths: [String] = []
        if let st = prepare("SELECT path FROM files") { while st.step() { paths.append(st.text(0)) } }
        func sorted(_ names: [String]) -> [String] { names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

        var out: [Folder] = []
        var seen = Set<String>()
        for root in roots {
            let prefix = root.path + "/"
            var count = 0
            var level1: [String: Int] = [:]
            var level2: [String: [String: Int]] = [:]
            for p in paths where p.hasPrefix(prefix) {
                count += 1
                let rel = p.dropFirst(prefix.count).split(separator: "/")
                guard rel.count >= 2 else { continue }
                let a = String(rel[0])
                level1[a, default: 0] += 1
                if rel.count >= 3 { level2[a, default: [:]][String(rel[1]), default: 0] += 1 }
            }
            if seen.insert(root.path).inserted {
                out.append(Folder(path: root.path, name: root.name, count: count))
            }
            guard level1.count <= 40 else { continue }
            for a in sorted(Array(level1.keys)) where seen.insert(prefix + a).inserted {
                out.append(Folder(path: prefix + a, name: a, count: level1[a] ?? 0, depth: 1, isRoot: false))
                guard let kids = level2[a], kids.count <= 40 else { continue }
                for b in sorted(Array(kids.keys)) where seen.insert(prefix + a + "/" + b).inserted {
                    out.append(Folder(path: prefix + a + "/" + b, name: b, count: kids[b] ?? 0, depth: 2, isRoot: false))
                }
            }
        }
        return out
    }

    /// Replace the "page 0" text (file name + bibliography details) of several files at once.
    func setNameRows(_ rows: [(Int, String)]) {
        exec("BEGIN")
        if let st = prepare("UPDATE fts SET body=? WHERE rowid=?") {
            for (id, text) in rows { st.bind([text, id * PAGE_SLOTS]); st.step(); st.reset() }
        }
        exec("COMMIT")
    }

    static func defaultName(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        let parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        if last.lowercased() == "storage" && parent.lowercased() == "zotero" { return "Zotero" }
        return last
    }

    func renameFolder(_ path: String, to name: String?) {
        run("UPDATE folders SET name=? WHERE path=?", [name, path])
    }

    func removeFolder(_ path: String) {
        let f = scopeFilter(path)
        var ids: [Int] = []
        if let st = prepare("SELECT id FROM files WHERE 1=1" + f.sql, f.args) {
            while st.step() { ids.append(st.int(0)) }
        }
        exec("BEGIN")
        for id in ids { removeFile(id: id) }
        run("DELETE FROM excluded WHERE path >= ? AND path < ?", [path + "/", path + "0"])
        run("DELETE FROM folders WHERE path=?", [path])
        exec("COMMIT")
    }

    // writing

    func store(path: String, mtime: Double, size: Int, pages: [String]?, notes: [IndexedNote] = [], edited: Double? = nil) {
        exec("BEGIN")
        if let old = prepare("SELECT id FROM files WHERE path=?", [path]), old.step() {
            removeFile(id: old.int(0))
        }
        let chars = pages?.reduce(0) { $0 + $1.utf16.count } ?? 0
        run("INSERT INTO files(path, mtime, size, npages, chars, edited) VALUES (?,?,?,?,?,?)",
            [path, mtime, size, pages?.count ?? -1, chars, edited])
        run("INSERT OR IGNORE INTO added(path, time) VALUES (?,?)", [path, Date().timeIntervalSince1970])
        let id = Int(sqlite3_last_insert_rowid(db))
        if let ins = prepare("INSERT INTO fts(rowid, body) VALUES (?,?)") {
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                .replacingOccurrences(of: "_", with: " ")
            ins.bind([id * PAGE_SLOTS, name]); ins.step(); ins.reset()
            for (i, text) in (pages ?? []).enumerated() where i + 1 < PAGE_SLOTS {
                guard text.contains(where: { !$0.isWhitespace }) else { continue }
                ins.bind([id * PAGE_SLOTS + i + 1, text]); ins.step(); ins.reset()
            }
        }
        if !notes.isEmpty, let ins = prepare("INSERT INTO notes(rowid, quote, comment, kind, page, label) VALUES (?,?,?,?,?,?)") {
            for (i, n) in notes.enumerated() where i + 1 < NOTE_SLOTS {
                ins.bind([id * NOTE_SLOTS + i + 1, n.quote, n.comment, n.kind, n.page, n.label]); ins.step(); ins.reset()
            }
        }
        exec("COMMIT")
    }

    func removeFile(id: Int) {
        run("DELETE FROM fts WHERE rowid BETWEEN ? AND ?", [id * PAGE_SLOTS, id * PAGE_SLOTS + PAGE_SLOTS - 1])
        run("DELETE FROM notes WHERE rowid BETWEEN ? AND ?", [id * NOTE_SLOTS, id * NOTE_SLOTS + NOTE_SLOTS - 1])
        run("DELETE FROM files WHERE id=?", [id])
    }

    // your own writing in the paper notes (rowid = -(notefile id × NOTE_SLOTS + paragraph number))

    func noteFiles() -> [String: (id: Int, mtime: Double)] {
        var out: [String: (id: Int, mtime: Double)] = [:]
        guard let st = prepare("SELECT id, path, mtime FROM notefiles") else { return out }
        while st.step() { out[st.text(1)] = (st.int(0), st.double(2)) }
        return out
    }

    func ownParagraphs(noteFileID id: Int) -> [String] {
        var out: [String] = []
        guard let st = prepare("SELECT comment FROM notes WHERE rowid BETWEEN ? AND ? ORDER BY rowid DESC",
                               [-(id * NOTE_SLOTS + NOTE_SLOTS - 1), -(id * NOTE_SLOTS)]) else { return out }
        while st.step() { out.append(st.text(0)) }
        return out
    }

    func storeNoteFile(path: String, mtime: Double, pdf: String, key: String, paragraphs: [String]) {
        exec("BEGIN")
        var id = 0
        if let st = prepare("SELECT id FROM notefiles WHERE path=?", [path]), st.step() { id = st.int(0) }
        if id > 0 {
            run("DELETE FROM notes WHERE rowid BETWEEN ? AND ?", [-(id * NOTE_SLOTS + NOTE_SLOTS - 1), -(id * NOTE_SLOTS)])
            run("UPDATE notefiles SET mtime=?, pdf=?, key=? WHERE id=?", [mtime, pdf, key, id])
        } else {
            run("INSERT INTO notefiles(path, mtime, pdf, key) VALUES (?,?,?,?)", [path, mtime, pdf, key])
            id = Int(sqlite3_last_insert_rowid(db))
        }
        if !paragraphs.isEmpty, let ins = prepare("INSERT INTO notes(rowid, quote, comment, kind, page, label) VALUES (?,?,?,?,?,?)") {
            for (i, p) in paragraphs.enumerated() where i + 1 < NOTE_SLOTS {
                ins.bind([-(id * NOTE_SLOTS + i + 1), "", p, "o", 0, ""]); ins.step(); ins.reset()
            }
        }
        exec("COMMIT")
    }

    func removeNoteFile(id: Int) {
        exec("BEGIN")
        run("DELETE FROM notes WHERE rowid BETWEEN ? AND ?", [-(id * NOTE_SLOTS + NOTE_SLOTS - 1), -(id * NOTE_SLOTS)])
        run("DELETE FROM notefiles WHERE id=?", [id])
        exec("COMMIT")
    }

    func exclude(_ path: String) {
        exec("BEGIN")
        if let st = prepare("SELECT id FROM files WHERE path=?", [path]), st.step() { removeFile(id: st.int(0)) }
        run("INSERT OR IGNORE INTO excluded(path) VALUES (?)", [path])
        exec("COMMIT")
    }
    func unexclude(_ path: String) { run("DELETE FROM excluded WHERE path=?", [path]) }
    func addFolder(_ path: String) { run("INSERT OR IGNORE INTO folders(path) VALUES (?)", [path]) }

    func clear() {
        exec("DELETE FROM fts; DELETE FROM notes; DELETE FROM notefiles; DELETE FROM edits; DELETE FROM files; DELETE FROM folders; DELETE FROM excluded; VACUUM;")
    }

    // reading

    func knownFiles() -> [String: (id: Int, mtime: Double, size: Int)] {
        var out: [String: (id: Int, mtime: Double, size: Int)] = [:]
        guard let st = prepare("SELECT id, path, mtime, size FROM files") else { return out }
        while st.step() { out[st.text(1)] = (st.int(0), st.double(2), st.int(3)) }
        return out
    }

    func folders() -> [String] {
        var out: [String] = []
        guard let st = prepare("SELECT path FROM folders") else { return out }
        while st.step() { out.append(st.text(0)) }
        return out
    }

    func excludedPaths() -> Set<String> {
        var out = Set<String>()
        guard let st = prepare("SELECT path FROM excluded") else { return out }
        while st.step() { out.insert(st.text(0)) }
        return out
    }

    func count(scope: String?) -> Int {
        let f = scopeFilter(scope)
        guard let st = prepare("SELECT count(*) FROM files WHERE 1=1" + f.sql, f.args), st.step() else { return 0 }
        return st.int(0)
    }

    func allFiles(scope: String?) -> [Hit] {
        var out: [Hit] = []
        let f = scopeFilter(scope)
        guard let st = prepare("SELECT id, path, npages, chars FROM files WHERE 1=1" + f.sql, f.args) else { return out }
        while st.step() {
            let n = st.int(2), chars = st.int(3)
            let badge = n < 0 ? "can't read" : (chars < 50 ? "no text" : (n == 1 ? "1 page" : "\(n) pages"))
            out.append(Hit(id: st.int(0), path: st.text(1), page: 0, badge: badge, snippet: nil))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// PDFs containing every term, each anywhere in the PDF. Results show the pages holding any of them.
    func search(all parts: [String], scope: String?) -> [Hit] {
        guard let first = parts.first else { return [] }
        if parts.count == 1 { return search(first, scope: scope) }
        let f = scopeFilter(scope)
        var both: Set<Int>?
        for p in parts {
            guard let st = prepare("""
                SELECT DISTINCT fts.rowid / \(PAGE_SLOTS)
                FROM fts JOIN files ON files.id = fts.rowid / \(PAGE_SLOTS)
                WHERE fts MATCH ?\(f.sql)
                """, ([p] as [Any?]) + f.args) else { return [] }
            var found = Set<Int>()
            while st.step() { found.insert(st.int(0)) }
            both = both.map { $0.intersection(found) } ?? found
            if both?.isEmpty == true { return [] }
        }
        return search(parts.joined(separator: " OR "), scope: scope, only: both)
    }

    func search(_ query: String, scope: String?, only: Set<Int>? = nil) -> [Hit] {
        let f = scopeFilter(scope)
        guard let st = prepare("""
            SELECT fts.rowid, files.path, snippet(fts, 0, char(2), char(3), '…', 14), bm25(fts)
            FROM fts JOIN files ON files.id = fts.rowid / \(PAGE_SLOTS)
            WHERE fts MATCH ?\(f.sql)
            ORDER BY bm25(fts)
            LIMIT 5000
            """, ([query] as [Any?]) + f.args) else { return [] }

        // a paper counts by its best page (bm25: lower is better), plus a little for each further matching page,
        // so a long book with the words scattered through it doesn't outrank a paper about them
        struct Acc { var path: String; var score: Double; var pages: Int; var page: Int; var snippet: String }
        var acc: [Int: Acc] = [:]
        while st.step() {
            let rowid = st.int(0)
            let fid = rowid / PAGE_SLOTS, page = rowid % PAGE_SLOTS
            if let o = only, !o.contains(fid) { continue }
            let score = st.double(3)
            if var a = acc[fid] {
                a.score = min(a.score, score)
                if page > 0 { a.pages += 1 }
                if a.page == 0 && page > 0 { a.page = page; a.snippet = st.text(2) }
                acc[fid] = a
            } else {
                acc[fid] = Acc(path: st.text(1), score: score, pages: page > 0 ? 1 : 0, page: page, snippet: st.text(2))
            }
        }
        // a very long list of matching pages can leave a PDF out: it still counts, just without a snippet
        if let o = only, !o.subtracting(acc.keys).isEmpty, let rows = prepare("SELECT id, path FROM files") {
            while rows.step() {
                let id = rows.int(0)
                if o.contains(id) && acc[id] == nil { acc[id] = Acc(path: rows.text(1), score: 0, pages: 0, page: 0, snippet: "") }
            }
        }
        func rankScore(_ a: Acc) -> Double { a.score - 0.8 * log(1 + Double(a.pages)) }
        return acc.sorted { rankScore($0.value) < rankScore($1.value) }.map { fid, a in
            let badge = a.pages == 0 ? "in name" : (a.pages == 1 ? "1 page" : "\(a.pages) pages")
            return Hit(id: fid, path: a.path, page: a.page, badge: badge, snippet: DB.highlight(a.snippet))
        }
    }

    /// The PDFs with a match for an FTS query anywhere in them (e.g. the typed words as one phrase).
    func fileIDs(matching query: String, scope: String?) -> Set<Int> {
        let f = scopeFilter(scope)
        var out = Set<Int>()
        guard let st = prepare("""
            SELECT DISTINCT fts.rowid / \(PAGE_SLOTS)
            FROM fts JOIN files ON files.id = fts.rowid / \(PAGE_SLOTS)
            WHERE fts MATCH ?\(f.sql)
            """, ([query] as [Any?]) + f.args) else { return out }
        while st.step() { out.insert(st.int(0)) }
        return out
    }

    /// A save of highlights/notes made in PDF Search.
    func markEdited(_ path: String, at time: Double) {
        run("INSERT OR REPLACE INTO edits(path, time) VALUES (?,?)", [path, time])
    }

    /// A paper you've had open for a few seconds (2.25). Only the latest 500 are kept.
    func markViewed(_ path: String, at time: Double, page: Int) {
        run("INSERT OR REPLACE INTO viewed(path, time, page) VALUES (?,?,?)", [path, time, page])
        run("DELETE FROM viewed WHERE path NOT IN (SELECT path FROM viewed ORDER BY time DESC LIMIT 500)")
    }

    /// The page you were on when you left a paper you'd looked at.
    func viewedPage(_ path: String, page: Int) {
        run("UPDATE viewed SET page = ? WHERE path = ?", [page, path])
    }

    /// PDFs you've looked at, newest first, with the page you were on (1-based; 0 if not known).
    func viewedFiles() -> [(id: Int, path: String, time: Double, page: Int)] {
        var out: [(id: Int, path: String, time: Double, page: Int)] = []
        guard let st = prepare("""
            SELECT files.id, files.path, viewed.time, coalesce(viewed.page, 0) FROM files JOIN viewed ON viewed.path = files.path
            ORDER BY viewed.time DESC, files.id DESC
            LIMIT 200
            """) else { return out }
        while st.step() { out.append((st.int(0), st.text(1), st.double(2), st.int(3))) }
        return out
    }

    /// PDFs you've changed highlights or notes in, newest first.
    func recentFiles() -> [(id: Int, path: String, time: Double)] {
        var out: [(id: Int, path: String, time: Double)] = []
        guard let st = prepare("""
            SELECT files.id, files.path, max(coalesce(files.edited, 0), coalesce(edits.time, 0)) AS t
            FROM files LEFT JOIN edits ON edits.path = files.path
            WHERE max(coalesce(files.edited, 0), coalesce(edits.time, 0)) > 0
            ORDER BY t DESC
            LIMIT 1000
            """) else { return out }
        while st.step() { out.append((st.int(0), st.text(1), st.double(2))) }
        return out
    }

    /// PDFs by when they arrived, newest first.
    func addedFiles() -> [(id: Int, path: String, time: Double)] {
        var out: [(id: Int, path: String, time: Double)] = []
        guard let st = prepare("""
            SELECT files.id, files.path, added.time FROM files JOIN added ON added.path = files.path
            WHERE added.time > 0
            ORDER BY added.time DESC, files.id DESC
            LIMIT 500
            """) else { return out }
        while st.step() { out.append((st.int(0), st.text(1), st.double(2))) }
        return out
    }

    /// Your highlights, notes, summaries and paper-note paragraphs that match, best first.
    func searchNotes(_ query: String) -> [NoteRow] {
        var out: [NoteRow] = []
        if let st = prepare("""
            SELECT notes.rowid, files.path, notes.kind, notes.page, notes.label, notes.quote, notes.comment,
                   snippet(notes, 0, char(2), char(3), '…', 40), snippet(notes, 1, char(2), char(3), '…', 40), bm25(notes)
            FROM notes JOIN files ON files.id = notes.rowid / \(NOTE_SLOTS)
            WHERE notes MATCH ? AND notes.rowid > 0
            ORDER BY bm25(notes)
            LIMIT 2000
            """, [query]) {
            while st.step() {
                out.append(NoteRow(rowid: st.int(0), filePath: st.text(1), notePath: "", pdf: "", key: "",
                                   kind: st.text(2), page: st.int(3), label: st.text(4),
                                   quote: st.text(5), comment: st.text(6), quoteHL: st.text(7), commentHL: st.text(8),
                                   score: st.double(9)))
            }
        }
        if let st = prepare("""
            SELECT notes.rowid, notefiles.path, notefiles.pdf, notefiles.key, notes.comment,
                   snippet(notes, 1, char(2), char(3), '…', 40), bm25(notes)
            FROM notes JOIN notefiles ON notefiles.id = (-notes.rowid) / \(NOTE_SLOTS)
            WHERE notes MATCH ? AND notes.rowid < 0
            ORDER BY bm25(notes)
            LIMIT 2000
            """, [query]) {
            while st.step() {
                out.append(NoteRow(rowid: st.int(0), filePath: "", notePath: st.text(1), pdf: st.text(2), key: st.text(3),
                                   kind: "o", page: 0, label: "", quote: "", comment: st.text(4),
                                   quoteHL: "", commentHL: st.text(5), score: st.double(6)))
            }
        }
        return out.sorted { $0.score < $1.score }
    }

    /// PDFs with highlights or notes, and how many.
    func notedFiles() -> [(id: Int, path: String, count: Int)] {
        var counts: [Int: Int] = [:]
        if let st = prepare("SELECT rowid FROM notes WHERE rowid > 0") {
            while st.step() { counts[st.int(0) / NOTE_SLOTS, default: 0] += 1 }
        }
        var out: [(id: Int, path: String, count: Int)] = []
        guard !counts.isEmpty, let st = prepare("SELECT id, path FROM files") else { return out }
        while st.step() {
            if let n = counts[st.int(0)] { out.append((st.int(0), st.text(1), n)) }
        }
        return out
    }

    /// Paper notes (.md) with writing of your own, and how many paragraphs.
    func ownNoteFiles() -> [(id: Int, path: String, pdf: String, key: String, count: Int)] {
        var counts: [Int: Int] = [:]
        if let st = prepare("SELECT rowid FROM notes WHERE rowid < 0") {
            while st.step() { counts[(-st.int(0)) / NOTE_SLOTS, default: 0] += 1 }
        }
        var out: [(id: Int, path: String, pdf: String, key: String, count: Int)] = []
        guard !counts.isEmpty, let st = prepare("SELECT id, path, pdf, key FROM notefiles") else { return out }
        while st.step() {
            if let n = counts[st.int(0)] { out.append((st.int(0), st.text(1), st.text(2), st.text(3), n)) }
        }
        return out
    }

    /// Snippet text with \u{2}…\u{3} around matches → bold, tinted text.
    static func highlight(_ raw: String) -> AttributedString {
        let s = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        var out = AttributedString()
        var bold = false
        var cur = ""
        func flush() {
            guard !cur.isEmpty else { return }
            var piece = AttributedString(cur)
            if bold {
                piece.font = Font.callout.bold()
                piece.foregroundColor = Color.primary
                piece.backgroundColor = Color.yellow.opacity(0.35)
            }
            out += piece
            cur = ""
        }
        for ch in s {
            if ch == "\u{2}" { flush(); bold = true }
            else if ch == "\u{3}" { flush(); bold = false }
            else { cur.append(ch) }
        }
        flush()
        return out
    }
}
