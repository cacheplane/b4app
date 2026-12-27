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
  /// Every scroll around a docked request, each to be told where the request starts in it.
  @Entry var dockedTops: [DockedTops] = []
}

/// Which docked request is read next, by one rule wherever they scroll.
nonisolated enum DockedPlaces {
  /// Where a scroll goes when `old` requests have become `new` ones, `offset` being where it stood and `end` the
  /// furthest it can now go: to the place another request has come to, or, where requests only went from the end and
  /// it cannot stay, to the one now last. A request is at its top, or whole at `end`. Nil leaves the scroll alone:
  /// nobody is taken away from a request because another went out of view.
  static func next(
    from old: [[String]], to new: [[String]], tops: [String: CGFloat], offset: CGFloat, end: CGFloat
  ) -> CGFloat? {
    var next: String?
    if let place = taken(from: old, to: new) {
      next = Array(old.joined())[place]
    } else if new.joined().count < old.joined().count, offset > end {
      next = Array(new.joined()).last
    }
    return next.flatMap { tops[$0] }.map { min($0, end) }
  }

  /// The first place that another request has come to, because the one there went or a new one came over it. The
  /// scroll goes to that place's top: what is in view from there down has its words over its buttons. Nil when
  /// requests only went from the end of `lists`, or were added at the end of one of them.
  static func taken(from old: [[String]], to new: [[String]]) -> Int? {
    let place = zip(old.joined(), new.joined()).enumerated().first { $0.element.0 != $0.element.1 }?.offset
    guard let place, let before = old.first, let after = new.first else { return place }
    return place >= before.count && place < after.count ? nil : place
  }
}

/// Where each docked request starts in one scroll. Read only when requests change, so nothing is drawn from it.
final class DockedTops {
  var tops: [String: CGFloat] = [:]
}

/// A scroll around docked requests, `lists` of them one over the other. When they change it goes at once to the one
/// that is read next (`DockedPlaces`): what a request asks is seen before its buttons.
struct DockedScroll<Content: View>: View {
  let lists: [[String]]
  @ViewBuilder let content: Content
  @Environment(\.dockedTops) private var outer
  @State private var tops = DockedTops()
  @State private var position = ScrollPosition(edge: .top)

  private struct Drawn: Equatable {
    var lists: [[String]]
    var offset: CGFloat
    var end: CGFloat
  }

  var body: some View {
    ScrollView {
      content
        .coordinateSpace(.named(ObjectIdentifier(tops)))
        .environment(\.dockedTops, outer + [tops])
    }
    .scrollPosition($position)
    // The requests with the size they give the scroll: how far it can go is known as soon as they change, and where
    // it stood is not yet lost. To where a request starts, and not to the space over it: the least height has room
    // for the command then. Going to the request itself (`scrollTo` with its id) is lost when the list gets shorter
    // than where it was scrolled to, and moves only the innermost scroll.
    .onScrollGeometryChange(for: Drawn.self) { [lists] in
      Drawn(
        lists: lists, offset: $0.contentOffset.y, end: max(0, $0.contentSize.height - $0.containerSize.height)
      )
    } action: { old, new in
      if old.lists != new.lists,
        let next = DockedPlaces.next(
          from: old.lists, to: new.lists, tops: tops.tops, offset: old.offset, end: new.end)
      {
        position.scrollTo(y: next)
      }
    }
  }
}

extension View {
  /// One request in a `DockedScroll`.
  func dockedRequest(_ id: String) -> some View { modifier(DockedRequest(id: id)) }
}

private struct DockedRequest: ViewModifier {
  let id: String
  @Environment(\.dockedTops) private var around

  func body(content: Content) -> some View {
    let spaces = around.map(ObjectIdentifier.init)
    content.onGeometryChange(for: [CGFloat].self) { place in
      spaces.map { place.frame(in: .named($0)).minY }
    } action: {
      for (scroll, top) in zip(around, $0) { scroll.tops[id] = top }
    }
  }
}

/// A list docked under the transcript: as tall as its content up to its cap. On iOS it also gives way to the message
/// field (`SharedRoom`).
struct DockedList<Content: View>: View {
  let part: RequestsRoom.Part
  let ids: [String]
  @ViewBuilder let content: Content
  @Environment(\.requestsRoom) private var room

  var body: some View {
    let list = DockedScroll(lists: [ids]) { content }
    #if os(iOS)
      SharedRoom(most: RequestsHeight.most) { list }
    #else
      list
        .frame(maxHeight: room?.cap ?? RequestsHeight.most)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { room?.measured(part, $0) }
        .onDisappear { room?.measured(part, nil) }
    #endif
  }
}
