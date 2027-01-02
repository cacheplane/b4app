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

    /// The most the panel's slide may do to the thread. First measured 2027-01-02 on one GitHub-hosted Mac, Debug,
    /// run 53259646464. The spec's c1 allows less, so both are found costs and not targets: whoever improves one
    /// lowers it.
    enum Budget {
      /// Text widths in one slide; the spec allows 2. Measured: 6 at 10 turns, one of them at most made by what
      /// was read as a scroll bar, and 3 at 60. How many there are depends on how many frames the Mac draws. The
      /// curve has the text under its full width for the last 77 ms of 220 at most, and a pass takes 8 ms or
      /// more: about 11 widths, and some room for a pass that draws twice.
      static let widths = 16
      /// How far a held reader's row moves as the column narrows, in points; the spec allows 0.5. Measured: 24.0,
      /// and 0.0 once the column was wide again. Both are read at rest, so how many frames were drawn should not
      /// change them. It is the sum of the lines gained by every reply above the row, and in this workload (seed
      /// 13, replies of 600 characters) that is one line. Another seed or length has another number.
      static let heldRow: CGFloat = 24
    }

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
          try hideBar()
          // Longer than the card's first hold (1.35 s), whose end draws it once more.
          try await rest(quiet: .seconds(2))
        } catch {
          await close()
          throw error
        }
      }

      func close() async {
        screen.close()
        await live.model.disconnect()
      }

      /// A bar that is always shown takes its width from the text.
      private func hideBar() throws {
        let scroll = try #require(self.scroll)
        guard scroll.scrollerStyle != .overlay else { return }
        scroll.scrollerStyle = .overlay
        scroll.tile()
      }

      /// The text's width now and the column's.
      var width: String { widths.steps.last.map { "\($0.text) pt of \($0.column)" } ?? "no width" }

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
        // AppKit can change the style it prefers while the process runs, and the bar is back.
        try hideBar()
        let button = try #require(screen.element("inspector-toggle"), "no toggle")
        try #require(button.object.accessibilityPerformPress?() == true, "the toggle took no press")
        let start = ContinuousClock.now
        var (changed, last, passes) = (start, widths.steps.count, 0)
        // The passes are for a machine that takes longer over one of them than the whole slide.
        while passes < 10 || ContinuousClock.now - start < .milliseconds(600)
          || ContinuousClock.now - changed < .milliseconds(300)
        {
          guard ContinuousClock.now - start < .seconds(60) else {
            printCounts("c1 toggle: not judged, no end in 60 s, \(widths.steps.count) steps, \(width)")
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

      /// How far down `row` has moved; nil when it is not drawn.
      func moved(_ row: Row) throws -> CGFloat? {
        try replies().rows.filter { $0.label == row.label }.map(\.top).min().map { $0 - row.top }
      }
    }

    /// Runs `body` on a window of its own, which is gone before the next test's is made.
    private func slide(
      turns: Int, window: CGFloat, _ body: @MainActor (Slide) async throws -> Void
    ) async throws {
      let slide = try await Slide(turns: turns, window: window)
      do {
        try await body(slide)
      } catch {
        await slide.close()
        throw error
      }
      await slide.close()
    }

    /// What one opening laid out, for the log. An opening with no column between its ends was not seen to move,
    /// and is not judged.
    private func line(_ steps: [Step], _ slide: Slide) -> String {
      func said(_ step: Step?) -> String { step.map { "\($0.text) pt of \($0.column)" } ?? "no width" }
      let (widths, columns) = (Set(steps.map(\.text)).count, Set(steps.map(\.column)).count)
      return (columns > 2 ? "" : "not judged, ")
        + "\(widths) widths in \(columns) columns, \(slide.rows) rows, \(said(steps.first)) to \(said(steps.last))"
    }

    /// What a scroll bar takes from the text beside the open panel at 1200 pt, whose full width is 612 pt: 0 without
    /// one, and nil when the panel is not open. Hiding the bar once does not settle it: in the run above one slide of
    /// four ended 17 pt short, a bar's width.
    private func bar(at step: Step?) -> CGFloat? {
      guard let step, step.column == 660 else { return nil }
      return 612 - step.text
    }

    private func expectOpen(_ step: Step?) {
      let taken = bar(at: step) ?? -1
      #expect(taken >= 0 && taken <= 20, "\(taken) pt")
    }

    private func expectRows(_ slide: Slide, turns: Int) {
      #expect(slide.rows > 0)
      if turns == 60 { #expect(slide.rows >= 150, "\(slide.rows)") }
    }

    // MARK: the widths

    /// c1: the panel opens beside the sidebar, and the text goes from its full width to a narrower one, by way of a
    /// width for each frame drawn in between.
    @Test(arguments: [10, 60]) func aSlideWrapsTheTextWithinItsBudget(turns: Int) async throws {
      try await slide(turns: turns, window: 1200) { slide in
        let steps = try await slide.stepsOfOpening()
        printCounts("c1 \(turns): \(line(steps, slide)), the text \(steps.map(\.text))")
        expectRows(slide, turns: turns)
        #expect(steps.first == Step(text: 672, column: 960))
        expectOpen(steps.last)
        #expect(Set(steps.map(\.text)).count <= Budget.widths, "\(steps.map(\.text))")
      }
    }

    /// The control: with room to spare the column narrows and the text keeps its width.
    @Test(arguments: [10, 60]) func withRoomTheTextKeepsItsWidth(turns: Int) async throws {
      try await slide(turns: turns, window: 1600) { slide in
        let steps = try await slide.stepsOfOpening()
        printCounts("c1 control \(turns): \(line(steps, slide))")
        expectRows(slide, turns: turns)
        #expect(steps.first?.column == 1360 && steps.last?.column == 1060, "\(steps.map(\.column))")
        #expect(Set(steps.map(\.text)) == [672])
      }
    }

    // MARK: the reader

    /// c1: how far the row of a reader who went back moves as the column narrows, and that it is back once the column
    /// is wide again. Each way is printed as it is read, so a fault in the second leaves the first in the log.
    @Test func aHeldReadersRowMovesWithinItsBudget() async throws {
      func said(_ moved: CGFloat?) -> String { moved.map { "moved \($0) pt" } ?? "no longer drawn" }
      try await slide(turns: 60, window: 1200) { slide in
        try await slide.scrollToTheMiddle()
        let held = slide.screen.has("jump-to-latest")
        let row = try slide.firstVisibleRow()
        try await slide.toggle()
        let narrow = try slide.moved(row)
        let step = slide.widths.steps.last
        // A bar narrows the text further, and it may wrap into another line: not the slide that was measured.
        let judged = bar(at: step) == 0
        printCounts(
          "c1 held row narrower: \(judged ? "" : "not judged, ")\(said(narrow)), the text \(slide.width)")
        #expect(held)
        expectOpen(step)
        #expect(narrow != nil)
        if judged { #expect(abs(narrow ?? .infinity) <= Budget.heldRow + 0.5) }

        try await slide.toggle()
        let back = try slide.moved(row)
        printCounts("c1 held row back: \(said(back)), the text \(slide.width)")
        #expect(slide.widths.steps.last == Step(text: 672, column: 960))
        #expect(abs(back ?? .infinity) <= 0.5)
      }
    }

    /// One at the end is still there.
    @Test func aReaderAtTheEndStaysThere() async throws {
      try await slide(turns: 60, window: 1200) { slide in
        // Where `TranscriptEnd` turns `away`.
        let limit = LLA.Metrics.margin + 8
        let before = slide.distanceToEnd
        // That the distance is read rightly at all.
        let atEnd = before >= -1 && before <= limit
        printCounts("c1 end before: \(atEnd ? "" : "not judged, ")\(before) pt below")
        #expect(atEnd, "\(before)")
        try await slide.toggle()
        let after = slide.distanceToEnd
        let left = slide.screen.has("jump-to-latest")
        printCounts("c1 end after: \(after) pt below, jump to latest \(left), the text \(slide.width)")
        expectOpen(slide.widths.steps.last)
        #expect(!left)
        #expect(after <= limit)
      }
    }
  }
#endif
