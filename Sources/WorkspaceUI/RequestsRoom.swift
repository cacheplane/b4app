import SwiftUI

/// How tall a list docked under the transcript may be before it scrolls: the pending requests, and Codex's
/// async questions. In a short window they give way so that the transcript keeps `transcriptLeast`, but
/// never go under `least` themselves: past that the transcript takes what is left.
nonisolated enum RequestsHeight {
  static let most = LLA.Metrics.requestsMaxHeight
  static let least: CGFloat = 120
  static let transcriptLeast: CGFloat = 120

  /// Each list's cap, with `room` for the transcript and the `lists` lists together.
  static func cap(room: CGFloat, lists: Int = 1) -> CGFloat {
    min(most, max(least, (room - transcriptLeast) / CGFloat(max(1, lists))))
  }
}

/// The height the transcript and the lists docked under it have between them in one thread's column, read
/// from what each was given: a list's cap moves height from one to another and not their sum, so what the
/// header, the banner and the composer take is never asked for. Only the Mac's column makes one.
@MainActor @Observable final class RequestsRoom {
  enum Part { case transcript, requests, questions }

  /// Nil until the column has been laid out.
  private(set) var cap: CGFloat?
  @ObservationIgnored private var heights: [Part: CGFloat] = [:]

  /// `height` is nil once the part is gone.
  func measured(_ part: Part, _ height: CGFloat?) {
    heights[part] = height
    let lists = heights.count { $0.key != .transcript }
    var cap: CGFloat?
    if lists > 0, heights[.transcript] != nil {
      cap = RequestsHeight.cap(room: heights.values.reduce(0, +), lists: lists)
    }
    if cap != self.cap { self.cap = cap }
  }
}

extension EnvironmentValues {
  /// The Mac's thread column's; nil on iOS, where a docked list's cap is `RequestsHeight.most`.
  @Entry var requestsRoom: RequestsRoom?
}

extension EnvironmentValues {
  /// The answers of the cards docked over a thread's composer wait: something there has just changed (`AnswerHold`).
  @Entry var answersHeld = false
}

extension View {
  /// A scroll view docked under the transcript: as tall as its content up to its cap. On iOS it also gives way
  /// to the message field (`SharedRoom`). It goes to its top when `first`, its first request, is another one: what
  /// a request asks is seen before its buttons.
  func dockedList(_ part: RequestsRoom.Part, first: String?) -> some View {
    modifier(DockedList(part: part, first: first))
  }
}

private struct DockedList: ViewModifier {
  let part: RequestsRoom.Part
  let first: String?
  @Environment(\.requestsRoom) private var room
  #if os(macOS)
    @State private var position = ScrollPosition(edge: .top)
  #endif

  func body(content: Content) -> some View {
    #if os(iOS)
      ScrollViewReader { scroll in
        SharedRoom(most: RequestsHeight.most) { content }
          // To the card and not the space over it: the least height has room for the command then.
          .onChange(of: first) { if let first { scroll.scrollTo(first, anchor: .top) } }
      }
    #else
      content
        .scrollPosition($position)
        .onChange(of: first) { position.scrollTo(edge: .top) }
        .frame(maxHeight: room?.cap ?? RequestsHeight.most)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { room?.measured(part, $0) }
        .onDisappear { room?.measured(part, nil) }
    #endif
  }
}
