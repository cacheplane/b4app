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

/// One drawing of a scroll around docked requests: where each of them is in it, and what is in view.
nonisolated struct DockedDrawing: Equatable {
  /// An approval, or a question of Codex's.
  struct Request: Equatable {
    var id: String
    var top: CGFloat
    var bottom: CGFloat
    /// What its own list shows of it, where that scrolls by itself inside this one.
    var list: ClosedRange<CGFloat> = -.infinity ... .infinity
  }
  /// From the top down.
  var requests: [Request]
  /// Where an error that has just come starts, under them all.
  var newError: CGFloat?
  /// Of all that is in the scroll.
  var height: CGFloat
  /// Of what is in view, from `offset` down.
  var room: CGFloat
  var offset: CGFloat

  /// The furthest it can go.
  var end: CGFloat { max(0, height - room) }

  /// The request that the view's top edge cuts at `offset`: its start is over the edge, and some of it is in view.
  func cut(at offset: CGFloat) -> Request? {
    requests.first { $0.top < offset - 0.5 && $0.bottom > offset + 0.5 }
  }

  /// The request is in view, with its first line or past it: its start has been seen.
  func hasShownTheStart(of id: String) -> Bool {
    requests.contains {
      let top = max(offset, $0.list.lowerBound)
      let bottom = min(offset + room, $0.list.upperBound)
      let line = min(LLA.Metrics.control, (bottom - top) / 2)
      return $0.id == id && top < bottom && $0.bottom > top + 0.5 && $0.top + line <= bottom + 0.5
    }
  }

  /// Where the scroll goes when this is drawn after `old`, so that no request's buttons are in view without its
  /// words: to the top of the one the edge cuts. Nil leaves it alone: the edge cuts none, or the one it cut before,
  /// which stands where it stood or has only got more or less room, or nothing changed but the offset, which is the
  /// owner's own scrolling. A new error is gone to, over a request whose start had been seen. One that had not is
  /// stopped at, with the error under it.
  func next(after old: DockedDrawing) -> CGFloat? {
    if let newError {
      let error = min(newError, end)
      guard let cut = cut(at: error), !old.hasShownTheStart(of: cut.id) else { return error }
      return max(0, cut.top)
    }
    let sameContent = requests == old.requests && height == old.height
    guard !sameContent || room != old.room else { return nil }
    // Where it stood. If it can stay, whatever the offset did in this pass is the owner's. If it cannot, it ends up
    // at the end. Past either end it only bounces.
    let stood = min(max(old.offset, 0), old.end)
    let after = min(stood > end ? stood : max(offset, 0), end)
    let before = stood > end ? stood : after
    guard let cut = cut(at: after) else { return nil }
    if let same = old.cut(at: before), same.id == cut.id,
      sameContent || abs((same.top - before) - (cut.top - after)) <= 0.5
    {
      return nil
    }
    return max(0, cut.top)
  }
}

/// Where each docked request and a new error are, for every scroll around them.
private struct DockedFrames: PreferenceKey {
  struct Frame: Equatable {
    /// Nil is the error.
    var request: String?
    var bounds: Anchor<CGRect>
    /// The view of the nearest scroll around it, for the scrolls around that.
    var list: Anchor<CGRect>?
  }
  static let defaultValue: [Frame] = []
  static func reduce(value: inout [Frame], nextValue: () -> [Frame]) { value += nextValue() }
}

/// A scroll around docked requests. Whenever they are laid out anew it goes at once, by one rule
/// (`DockedDrawing.next`), to where what a request asks is seen over its buttons.
struct DockedScroll<Content: View>: View {
  @ViewBuilder let content: Content
  @State private var position = ScrollPosition(edge: .top)
  /// The last drawing before a new error's.
  @State private var beforeError: DockedDrawing?

  var body: some View {
    ScrollView {
      content.backgroundPreferenceValue(DockedFrames.self) { frames in
        // The requests, the room and the offset are read from one layout and come in one value, so nothing is
        // compared with where something was before.
        Color.clear.onGeometryChange(for: DockedDrawing.self) { place in
          let view = place.bounds(of: .scrollView) ?? .zero
          return DockedDrawing(
            requests: frames.compactMap {
              guard let id = $0.request else { return nil }
              let frame = place[$0.bounds]
              let list = $0.list.map { place[$0] }
              return DockedDrawing.Request(
                id: id, top: frame.minY, bottom: frame.maxY,
                list: list.map { $0.minY...$0.maxY } ?? -.infinity ... .infinity)
            }.sorted { $0.top < $1.top },
            newError: frames.first { $0.request == nil }.map { place[$0.bounds].minY },
            height: place.size.height, room: view.height, offset: view.minY)
        } action: { old, new in
          // By offset: going to a request by its id is lost when the list gets shorter than where it stood, and
          // moves only the innermost scroll.
          if new.newError != nil, old.newError == nil { beforeError = old }
          let last = new.newError == nil ? old : beforeError ?? old
          if let next = new.next(after: last) { position.scrollTo(y: next) }
        }
      }
    }
    .scrollPosition($position)
    .transformAnchorPreference(key: DockedFrames.self, value: .bounds) { frames, view in
      for index in frames.indices where frames[index].list == nil { frames[index].list = view }
    }
  }
}

extension View {
  /// One request in a `DockedScroll`.
  func dockedRequest(_ id: String) -> some View {
    anchorPreference(key: DockedFrames.self, value: .bounds) {
      [DockedFrames.Frame(request: id, bounds: $0)]
    }
  }

  /// The place of an error in a `DockedScroll`, which goes to it while it is new.
  func dockedError(isNew: Bool) -> some View {
    anchorPreference(key: DockedFrames.self, value: .bounds) {
      isNew ? [DockedFrames.Frame(bounds: $0)] : []
    }
  }
}

/// A list docked under the transcript: as tall as its content up to its cap. On iOS it also gives way to the message
/// field (`SharedRoom`).
struct DockedList<Content: View>: View {
  let part: RequestsRoom.Part
  @ViewBuilder let content: Content
  @Environment(\.requestsRoom) private var room

  var body: some View {
    let list = DockedScroll { content }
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
