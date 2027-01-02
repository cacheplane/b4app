import AppKit
import SwiftUI
import Testing

@testable import WorkspaceUI

@Suite struct GlyphTests {
  @Test func everyGlyphIsARealSymbol() {
    for glyph in Glyph.allCases {
      #expect(
        NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil) != nil,
        "\(glyph): \(glyph.symbol)")
    }
  }

  /// One drawing for a meaning, on the Mac and the iPhone.
  @Test func theVocabularyIsTheSpecs() {
    let vocabulary: [Glyph: String] = [
      .viewOptions: "line.3.horizontal.decrease",
      .viewOptionsFiltered: "line.3.horizontal.decrease.circle.fill",
      .leftPanel: "sidebar.leading", .rightPanel: "sidebar.trailing",
      .newThread: "square.and.pencil", .newThreadSidebar: "plus",
      .editEnvironment: "slider.horizontal.3", .rename: "pencil",
      .pin: "pin", .unpin: "pin.slash",
      .openThread: "arrow.right", .openElsewhere: "arrow.up.forward.square",
      .markUnread: "circle.fill", .close: "xmark", .clearField: "xmark.circle.fill",
      .add: "plus", .play: "play.fill", .stop: "stop.fill", .abandonTurn: "xmark.circle",
      .optionChosen: "largecircle.fill.circle", .optionNotChosen: "circle",
      .backgroundTasks: "play.circle", .backgroundTasksAccessory: "play.fill",
      .warning: "exclamationmark.triangle", .keyTab: "arrow.right.to.line.compact",
    ]
    for (glyph, symbol) in vocabulary { #expect(glyph.symbol == symbol, "\(glyph)") }
    let pages: [SettingsPage: String] = [
      .account: "person.crop.circle", .connections: "link", .servers: "server.rack",
      .remoteAccess: "iphone", .diagnostics: "waveform.path.ecg",
    ]
    for page in SettingsPage.allCases { #expect(page.systemImage.symbol == pages[page], "\(page)") }

    // The second drawings are gone. A hollow circle is a radio's alone.
    let retired = [
      "line.3.horizontal.decrease.circle", "stop", "xmark.square", "arrow.up.right.square", "plus.circle",
    ]
    let drawn = Glyph.allCases.map(\.symbol)
    for symbol in retired { #expect(!drawn.contains(symbol), "\(symbol)") }
    #expect(Glyph.allCases.filter { $0.symbol == "circle" } == [.optionNotChosen])
    #expect(Glyph.allCases.filter { $0.symbol == "pencil" } == [.rename])

    #expect(CommandCatalog.definition(.threadStop).symbol == .stop)
    #expect(CommandCatalog.definition(.threadMarkUnread).symbol == .markUnread)
    #expect(CommandCatalog.definition(.environmentNewThread).symbol == .folder)
  }

  /// Words in the apps' sources that share a symbol's name and are no icon, by the file they are in.
  private static let notIcons: [String: [String: String]] = [
    "AppDelegate.swift": ["key": "a notification's payload key"],
    "B4AppMac.swift": ["wake": "a reason to reconcile"],
    "B4ProjectsView.swift": ["stop": "part of an accessibility identifier"],
    "CardContent.swift": ["command": "a payload key"],
    "CardProblem.swift": ["folder": "a payload key"],
    "CardRequest.swift": ["command": "a payload key", "message": "a payload key"],
    "CommandCatalog.swift": [
      "folder": "an alias", "k": "a shortcut's key", "pin": "a slash name", "terminal": "an alias",
    ],
    "ComposerView.swift": ["stop": "an accessibility identifier"],
    "ConnectionCardView.swift": ["plus": "a plan's name"],
    "DenseTranscript.swift": ["command": "a payload key"],
    "GlassComposer.swift": ["capsule": "a glass effect's id", "plus": "a glass effect's id"],
    "HostedProjectGuide.swift": ["building": "the Hub's preview job state"],
    "InUseSection.swift": ["character": "a count's noun"],
    "PasskeyCeremony.swift": ["signature": "a payload key"],
    "RuntimeRequestView.swift": ["command": "a payload key"],
    "StepRowView.swift": ["command": "a payload key"],
    "ThreadsView.swift": ["pin": "an accessibility identifier"],
    "UsageFormat.swift": ["k": "thousands"],
    "WorkCard.swift": ["command": "a payload key"],
    "WorkspaceModel.swift": ["message": "a payload key"],
  ]

  /// A symbol named by a string anywhere but `Glyph.swift` is an icon outside the rule. Every string the
  /// system knows as a symbol counts, whatever it is passed to, so a name behind a ternary, a `switch` or a
  /// parameter of our own is found too.
  /// The list of symbols is this Mac's: one that a macOS update adds under a word used here fails this test
  /// with no change of ours, and the word then joins `notIcons`.
  @Test func noSymbolIsNamedOutsideGlyph() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    // An allowed word is still an icon's name where it is given as one, behind a ternary too.
    let namesASymbol = try Regex(#"system(Name|Image):|(symbol|glyph)\s*[:=]\s*""#)
    var offenders: [String] = []
    var allowed: Set<String> = []
    for directory in ["Sources/WorkspaceUI", "Apps"] {
      let files = try #require(
        FileManager.default.enumerator(
          at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil))
      for case let file as URL in files
      where file.pathExtension == "swift" && file.lastPathComponent != "Glyph.swift" {
        let name = file.lastPathComponent
        let lines = try String(contentsOf: file, encoding: .utf8)
          .split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() where !line.drop(while: \.isWhitespace).hasPrefix("//") {
          // A name written out there is one of ours, whether or not it is put together from parts.
          if line.contains(/system(Name|Image):\s*"/) { offenders.append("\(name):\(index + 1)") }
          for match in line.matches(of: /"([a-z0-9.]+)"/) {
            let word = String(match.1)
            if Self.notIcons[name]?[word] != nil, !line.contains(namesASymbol) {
              allowed.insert("\(name) \(word)")
            } else if NSImage(systemSymbolName: word, accessibilityDescription: nil) != nil {
              offenders.append("\(name):\(index + 1) \(word)")
            }
          }
        }
      }
    }
    #expect(offenders.isEmpty, "\(offenders.joined(separator: ", "))")
    // A word that has gone leaves the list with it, so the list never hides an icon added later.
    let listed = Set(Self.notIcons.flatMap { file, words in words.keys.map { "\(file) \($0)" } })
    #expect(allowed == listed, "\(listed.subtracting(allowed).sorted())")
  }

  /// The Swift files of `Sources` and `Apps` that name one of `words` outside a comment line.
  private func files(naming words: [String]) throws -> Set<String> {
    var files: Set<String> = []
    for directory in ["Sources", "Apps"] {
      for (path, text) in try SourceScan.code(in: directory)
      where words.contains(where: { text.contains($0) }) { files.insert(path) }
    }
    return files
  }

  /// The transcript's marks go through a wrapper that no text can be passed to.
  @Test func theSignposterIsInOneFile() throws {
    #expect(
      try files(naming: ["OSSignposter", "os_signpost"]) == ["Sources/WorkspaceUI/TranscriptSignposts.swift"])
  }

  /// The pure rules and the parser are timed from outside.
  @Test func onlyTheModelTheRevealAndTwoViewsMakeMarks() throws {
    // The wrapper may name itself.
    let callers = try files(naming: ["TranscriptSignposts."])
      .subtracting(["Sources/WorkspaceUI/TranscriptSignposts.swift"])
    #expect(
      callers == [
        "Sources/WorkspaceUI/WorkspaceModel.swift", "Sources/WorkspaceUI/Streaming/MessageStream.swift",
        "Sources/WorkspaceUI/TranscriptView.swift", "Sources/WorkspaceUI/ThreadCard/ThreadCardView.swift",
      ])
  }

  @Test func theRolesAreTheSpecs() {
    #expect(GlyphRole.control.spec(phone: false) == .init(size: 14, weight: .regular, textStyle: .body))
    #expect(GlyphRole.control.spec(phone: true) == .init(size: 18, weight: .regular, textStyle: .body))
    #expect(
      GlyphRole.indicator.spec(phone: false) == .init(size: 10, weight: .semibold, textStyle: .caption2))
    #expect(GlyphRole.indicator.spec(phone: true) == .init(size: 13, weight: .semibold, textStyle: .footnote))
    #expect(
      GlyphRole.controlOnFill(15).spec(phone: false) == .init(size: 15, weight: .semibold, textStyle: .body))
    #expect(GlyphRole.keyCap.spec(phone: false) == .init(size: 10.5, weight: .medium, textStyle: .caption2))
    #expect(GlyphRole.accessory.spec(phone: false).size == ThreadAccessoryMetrics.mac.glyph)
    #expect(GlyphRole.accessory.spec(phone: true).size == ThreadAccessoryMetrics.phone.glyph)
    #expect(GlyphRole.inline.spec(phone: false) == .init(size: nil, weight: nil, textStyle: .body))
    #expect(GlyphRole.fitted(9.6).spec(phone: true) == .init(size: 9.6, weight: .regular, textStyle: .body))
    #expect(GlyphRole.leadColumn == 18)
  }

  /// A size its container gives has the text's growth in it already; growing it again would double it.
  @Test func onlyTheRolesOwnSizesGrow() {
    #expect(GlyphRole.control.growsWithText && GlyphRole.indicator.growsWithText)
    #expect(GlyphRole.accessory.growsWithText && GlyphRole.inline.growsWithText)
    #expect(!GlyphRole.controlOnFill(15).growsWithText && !GlyphRole.fitted(9.6).growsWithText)
    #expect(!GlyphRole.keyCap.growsWithText)
  }

  /// The column is the inline role's alone: every other glyph is as wide as its drawing.
  @Test func anInlineGlyphIsCentredInTheLeadColumn() {
    let inline = NSHostingView(rootView: GlyphImage(.rename, role: .inline).font(.system(size: 13)))
    #expect(inline.fittingSize.width == GlyphRole.leadColumn)
    let indicator = NSHostingView(rootView: GlyphImage(.disclosureClosed, role: .indicator))
    #expect(indicator.fittingSize.width > 0 && indicator.fittingSize.width < GlyphRole.leadColumn)
  }

  /// Every list's lead is as wide, whatever leads its rows, so the titles under each other start together.
  @Test func theLeadColumnIsEighteenEverywhere() {
    #expect(NSHostingView(rootView: PickerSymbol(glyph: .rename)).fittingSize.width == GlyphRole.leadColumn)
    let row = PaletteItem(id: "row", kind: .runtime("row"), title: "Row", primary: "Open")
    var (symbol, slash, thread) = (row, row, row)
    symbol.symbol = .rename
    slash.isSlash = true
    thread.state = .finished
    for item in [symbol, slash, thread] {
      #expect(NSHostingView(rootView: PaletteLead(item: item)).fittingSize.width == GlyphRole.leadColumn)
    }
  }

  /// Where a symbol is drawn with no role: how many a file has, and why.
  private static let withoutRole: [String: (count: Int, why: String)] = [
    "AppDelegate.swift": (1, "nothing: the Debug check that this iOS has every symbol"),
    "BackgroundTaskTile.swift": (1, "Copy URL, after the address: the lead column would shrink the address"),
    "ChoiceLabel.swift": (1, "the small menus' arrow, at the size its row was fitted to (D-356)"),
    "GlassComposer.swift": (1, "Send, which `ComposerCircleStyle` sizes"),
    "GlyphRole.swift": (1, "the role's own drawing"),
    "ImportInspector.swift": (1, "a bordered button, as tall as its symbol: 14 pt would grow it"),
    "ImportSheet.swift": (1, "a bordered button, as tall as its symbol: 14 pt would grow it"),
    "NewThreadDock.swift": (1, "Send, which `ComposerCircleStyle` sizes"),
    "SidebarActions.swift": (1, "New thread's plus, which starts over the tiles' marks (D-365)"),
    "TouchMenu.swift": (1, "the system: a tab's menu, which UIKit makes (D-429)"),
    "TaskBadge.swift": (1, "the iPhone's bar item, which the system sizes"),
  ]

  /// Where a symbol's name goes to a `Label`, `Button` or `Menu`: how many a file has, and what draws it.
  private static let drawnForUs: [String: (count: Int, why: String)] = [
    "B4AppMac.swift": (1, "the system: project sync in the Mac menu bar"),
    "ComposerView.swift": (3, "Send, Stop and Choose, which `ComposerCircleStyle` sizes"),
    "EnvironmentHeading.swift": (1, "the system: the iPhone's context menu"),
    "NewThreadView.swift": (2, "Send and Choose, which `ComposerCircleStyle` sizes"),
    "PaletteView.swift": (1, "the system: the iPhone's bar item"),
    "ProfileMenu.swift": (1, "the system: the iPhone's menu"),
    "SidebarList.swift": (2, "the system: a heading's context menu"),
    "SidebarView.swift": (3, "the system: the iPhone's two bar items and Edit Environment in the menu"),
    "ThreadRowActions.swift": (8, "the system: a row's context menu and swipes"),
    "ThreadsView.swift": (6, "the system: the iPhone's bar item and the thread's menu"),
  ]

  /// An `Image` of a symbol is `GlyphImage`'s to draw: anywhere else it is an icon sized by hand. So is a
  /// label that takes the name, unless the system or the composer's button style draws it. Colour is not
  /// checked: that rule is the call site's to follow.
  @Test func noSymbolIsDrawnOutsideARole() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    var images: [String: Int] = [:]
    var labels: [String: Int] = [:]
    for directory in ["Sources/WorkspaceUI", "Apps"] {
      let files = try #require(
        FileManager.default.enumerator(
          at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil))
      for case let file as URL in files where file.pathExtension == "swift" {
        let code = try String(contentsOf: file, encoding: .utf8)
          .split(separator: "\n").filter { !$0.drop(while: \.isWhitespace).hasPrefix("//") }
          .joined(separator: "\n")
        let name = file.lastPathComponent
        let drawn = code.matches(of: /\b(?:UI)?Image\(\s*systemName:/).count
        if drawn > 0 { images[name] = drawn }
        // Our own views take a `Glyph` under the same word; only the system's take its name.
        let named = code.matches(of: /\bsystemImage:\s*[^,\n]*\.symbol\b/).count
        if named > 0 { labels[name] = named }
      }
    }
    #expect(images == Self.withoutRole.mapValues(\.count))
    #expect(labels == Self.drawnForUs.mapValues(\.count))
  }
}
