import SwiftUI

@testable import WorkspaceUI

/// TEMPORARY (the stall meter's control, in Debug): says what the meter has measured when
/// `StallControlLayoutTests` reads its value. `openFromSidebar` counts the taps and holds them.
struct StallControl: ViewModifier {
  static let isAsked = ProcessInfo.processInfo.environment["LAYOUT_STALL_CONTROL"] == "1"
  let model: WorkspaceModel

  func body(content: Content) -> some View {
    content.overlay(alignment: .topTrailing) {
      if Self.isAsked { StallControlMark(model: model).frame(width: 1, height: 1) }
    }
  }
}

private struct StallControlMark: UIViewRepresentable {
  let model: WorkspaceModel

  func makeUIView(context: Context) -> CardMotionMark.Mark {
    CardMotionMark.Mark("fixture.stall-control") { [model] in
      let report = model.inUse.report().encoded() ?? Data("null".utf8)
      return #"{"presses":\#(StallControlCount.taps),"held":\#(StallControlCount.held),"report":"#
        + String(decoding: report, as: UTF8.self) + "}"
    }
  }

  func updateUIView(_ view: CardMotionMark.Mark, context: Context) {}
}
