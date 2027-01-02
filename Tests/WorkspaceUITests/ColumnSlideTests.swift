#if os(macOS) && DEBUG
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// c1: what the Mac's right panel does to the thread beside it as it slides open: by the widths the text was laid
  /// out at and by where a reader's row stands, never by the clock.
  @Suite(.serialized) @MainActor struct ColumnSlideTests {
    typealias Step = TranscriptWidths.Step

    init() { SystemMotion.on() }

    /// The window's shell over a workload's thread, the list shown and the panel closed, at rest.
    private final class Slide {
      struct Row {
        /// The reply's whole text.
        let label: String
        /// From the transcript's top edge down to the row's.
        let top: CGFloat
      }

      let live: WorkloadModel
      let widths = TranscriptWidths()
      let screen: HostedScreen

      init(turns: Int, window: CGFloat) async throws {
        live = try await WorkloadModel(
          TranscriptWorkload(seed: 13, turns: turns, toolsPerTurn: 3, textLength: 600, mix: .prose))
        // Read by the shell as it is made.
        SidebarState(isOpen: true).save(to: live.model.preferences)
        InspectorState(isOpen: false).save(to: live.model.preferences)
        screen = HostedScreen(
          MacShell(model: live.model)
            .environment(SidebarPeek())
            .environment(\.transcriptWidths, widths)
            .environment(\._accessibilityReduceMotion, false),
          size: CGSize(width: window, height: 700), simulatesVisibleWindow: true)
        do {
          try await screen.until("the thread") {
            screen.has("transcript") && screen.has("composer") && live.isAtRest
          }
          // A bar that is always shown takes its width from the column.
          let scroll = try #require(self.scroll)
          scroll.scrollerStyle = .overlay
          scroll.tile()
          // Longer than the card's first hold (1.35 s), whose end draws it once more.
          try await rest(quiet: .seconds(2))
        } catch {
          close()
          throw error
        }
      }

      func close() {
        screen.close()
        Task { [model = live.model] in await model.disconnect() }
      }

      private var counts: [RenderWork.Kind: Int] { RenderWork.counts(of: live.workload.detail.thread.id) }

      /// The rows of one drawing of the thread.
      var rows: Int {
        let counts = counts
        let projections = counts[.projections, default: 0]
        return projections == 0 ? 0 : counts[.rowsDrawn, default: 0] / projections
      }

      /// Returns once ten layout passes in a row have added no step, and the counts have stood for `quiet`.
      private func rest(quiet: Duration) async throws {
        var last = (counts: counts, steps: widths.steps.count)
        var since = ContinuousClock.now
        var passes = 0
        try await screen.until("the thread to rest") {
          let now = (counts: counts, steps: widths.steps.count)
          if now.counts != last.counts || now.steps != last.steps || !live.isAtRest {
            (last, since, passes) = (now, .now, 0)
            return false
          }
          passes += 1
          return passes >= 10 && ContinuousClock.now - since >= quiet
        }
      }

      // MARK: the panel

      /// Presses the panel's toggle and draws the slide to its end. The tree is read before the press alone: a walk
      /// over 150 rows would cost the slide its frames.
      func toggle() async throws {
        let button = try #require(screen.element("inspector-toggle"), "no toggle")
        try #require(button.object.accessibilityPerformPress?() == true, "the toggle took no press")
        let start = ContinuousClock.now
        var (changed, last, passes) = (start, widths.steps.count, 0)
        // The passes are for a machine that takes longer over one of them than the whole slide.
        while passes < 10 || ContinuousClock.now - start < .milliseconds(600)
          || ContinuousClock.now - changed < .milliseconds(300)
        {
          guard ContinuousClock.now - start < .seconds(60) else {
            throw WorkspaceError(.internalError, "timed out waiting for the slide to end")
          }
          screen.window.host.layoutSubtreeIfNeeded()
          screen.window.window.displayIfNeeded()
          await screen.passHalfAFrame()
          let now = widths.steps.count
          if now == last { passes += 1 } else { (changed, last, passes) = (.now, now, 0) }
        }
      }

      /// The last width at rest and every one since, for the first opening of three that was seen on its way; the
      /// last one when none was. Leaves the panel open.
      func stepsOfOpening() async throws -> [Step] {
        var steps: [Step] = []
        for attempt in 1...3 {
          if attempt > 1 { try await toggle() }
          let atRest = max(0, widths.steps.count - 1)
          try await toggle()
          steps = Array(widths.steps[atRest...])
          if Set(steps.map(\.column)).count > 2 { break }
        }
        return steps
      }

      // MARK: the reader

      /// The transcript's scroll view: the one with the tallest document that is not the field's.
      private var scroll: NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] {
          (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all)
        }
        func height(_ scroll: NSScrollView) -> CGFloat { scroll.documentView?.frame.height ?? 0 }
        return all(screen.window.host).filter { !($0 is ComposerScrollView) }.max { height($0) < height($1) }
      }

      /// The reader goes back to half way up the thread.
      func scrollToTheMiddle() async throws {
        let scroll = try #require(self.scroll)
        let height = try #require(scroll.documentView).frame.height
        scroll.contentView.scroll(to: NSPoint(x: 0, y: height / 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await screen.until("the way back") { screen.has("jump-to-latest") }
        try await rest(quiet: .zero)
      }

      /// What lies below the view's bottom edge, which the card and the field cover from below, as
      /// `TranscriptEnd` has it. Moves nothing.
      var distanceToEnd: CGFloat {
        guard let scroll, let document = scroll.documentView else { return .infinity }
        let clip = scroll.contentView
        return document.frame.height - (clip.bounds.maxY - clip.contentInsets.bottom)
      }

      private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

      /// The replies on screen or off it, and how tall the transcript is.
      private func replies() throws -> (rows: [Row], height: CGFloat) {
        screen.window.host.layoutSubtreeIfNeeded()
        let texts = Set(
          live.workload.detail.items.filter { $0.role == .assistant }
            .compactMap { $0.payload["text"]?.stringValue }.map(trimmed).filter { !$0.isEmpty })
        let elements = screen.elements
        let view = try #require(elements.first { $0.identifier == "transcript" }?.frame)
        // The view and not its content, which would move with the rows.
        try #require(view.height <= screen.window.host.bounds.height, "\(view)")
        let rows = elements.compactMap { element -> Row? in
          guard let label = element.label.map(trimmed), texts.contains(label), let frame = element.frame
          else { return nil }
          // The screen's points grow upward.
          return Row(label: label, top: view.maxY - frame.maxY)
        }
        return (rows, view.height)
      }

      /// The topmost reply whose first line is in view. One cut by the top edge is passed over: its own lines may
      /// wrap again.
      func firstVisibleRow() throws -> Row {
        let (rows, height) = try replies()
        return try #require(
          rows.filter { $0.top >= 0 && $0.top < height }.min { $0.top < $1.top }, "no reply in view")
      }

      /// Where `row` stands now.
      func top(of row: Row) throws -> CGFloat {
        try #require(
          try replies().rows.filter { $0.label == row.label }.map(\.top).min(), "the row is not drawn")
      }
    }

    private func expectRows(_ slide: Slide, turns: Int) {
      #expect(slide.rows > 0)
      if turns == 60 { #expect(slide.rows >= 150, "\(slide.rows)") }
    }

    // MARK: the widths

    /// c1: the panel opens beside the sidebar, and the text goes from its full width to a narrower one.
    @Test(arguments: [10, 60]) func theTextIsWrappedOnceForASlide(turns: Int) async throws {
      let slide = try await Slide(turns: turns, window: 1200)
      defer { slide.close() }
      let steps = try await slide.stepsOfOpening()
      expectRows(slide, turns: turns)
      #expect(steps.first == Step(text: 672, column: 960))
      #expect(steps.last == Step(text: 612, column: 660))
      let widths = Set(steps.map(\.text))
      // Fewer means the machine drew nothing on the way, which says nothing about the text.
      guard Set(steps.map(\.column)).count > 2 else {
        print("c1 \(turns): not judged, \(slide.rows) rows")
        return
      }
      print("c1 \(turns): \(widths.count) widths, \(slide.rows) rows")
      #expect(widths.count <= 2, "\(steps.map(\.text))")
    }

    /// The control: with room to spare the column narrows and the text keeps its width.
    @Test(arguments: [10, 60]) func withRoomTheTextKeepsItsWidth(turns: Int) async throws {
      let slide = try await Slide(turns: turns, window: 1600)
      defer { slide.close() }
      let steps = try await slide.stepsOfOpening()
      expectRows(slide, turns: turns)
      let widths = Set(steps.map(\.text))
      let columns = Set(steps.map(\.column))
      print("c1 control \(turns): \(widths.count) widths in \(columns.count) columns, \(slide.rows) rows")
      #expect(steps.first?.column == 1360 && steps.last?.column == 1060, "\(steps.map(\.column))")
      #expect(widths == [672])
    }

    // MARK: the reader

    /// c1: a reader who went back keeps the row they read as the column narrows, and as it widens again.
    @Test func aHeldReadersRowStaysAsTheColumnNarrows() async throws {
      let slide = try await Slide(turns: 60, window: 1200)
      defer { slide.close() }
      try await slide.scrollToTheMiddle()
      #expect(slide.screen.has("jump-to-latest"))
      let row = try slide.firstVisibleRow()
      try await slide.toggle()
      #expect(slide.widths.steps.last == Step(text: 612, column: 660))
      let narrow = try slide.top(of: row)
      try await slide.toggle()
      #expect(slide.widths.steps.last == Step(text: 672, column: 960))
      let back = try slide.top(of: row)
      print("c1 held row: \(narrow - row.top) pt narrower, \(back - row.top) pt back")
      #expect(abs(narrow - row.top) <= 0.5)
      #expect(abs(back - row.top) <= 0.5)
    }

    /// One at the end is still there.
    @Test func aReaderAtTheEndStaysThere() async throws {
      let slide = try await Slide(turns: 60, window: 1200)
      defer { slide.close() }
      // Where `TranscriptEnd` turns `away`.
      let limit = LLA.Metrics.margin + 8
      let before = slide.distanceToEnd
      // That the distance is read rightly at all.
      #expect(before >= -1 && before <= limit, "\(before)")
      try await slide.toggle()
      #expect(slide.widths.steps.last == Step(text: 612, column: 660))
      let after = slide.distanceToEnd
      print("c1 end: \(before) pt below before, \(after) after")
      #expect(!slide.screen.has("jump-to-latest"))
      #expect(after <= limit)
    }
  }
#endif
