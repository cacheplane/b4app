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
  enum Part {
    case transcript, requests, questions
    /// With the thread's card: all of the thread under its header, and the field. Neither changes as the card
    /// moves, so the card's cap does not either.
    case column, field
  }

  /// Nil until the column has been laid out.
  private(set) var cap: CGFloat?
  /// The card's while it only shows work, and while it asks (`CardHeight`); nil until the column has been laid out.
  private(set) var cardCap: CGFloat?
  private(set) var askingCap: CGFloat?
  @ObservationIgnored private var heights: [Part: CGFloat] = [:]

  /// `height` is nil once the part is gone.
  func measured(_ part: Part, _ height: CGFloat?) {
    heights[part] = height
    if let column = heights[.column], let field = heights[.field] {
      let room = column - field - LLA.Space.s
      let (cardCap, askingCap) = (CardHeight.working(room: room), CardHeight.asking(room: room))
      if cardCap != self.cardCap { self.cardCap = cardCap }
      if askingCap != self.askingCap { self.askingCap = askingCap }
    }
    guard part != .column, part != .field else { return }
    let lists = heights.count { $0.key == .requests || $0.key == .questions }
    let parts = heights.filter { $0.key != .column && $0.key != .field }.values
    let room = heights[.transcript] == nil ? nil : parts.reduce(0, +)
    var cap: CGFloat?
    if lists > 0, let room {
      cap = RequestsHeight.cap(room: room, lists: lists)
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

  /// There is more than is in view.
  var scrolls: Bool { height > room + 0.5 }

  /// The furthest it can go.
  var end: CGFloat { max(0, height - room) }

  /// The request that the view's top edge cuts at `offset`: its start is over the edge, and some of it is in view.
  func cut(at offset: CGFloat) -> Request? {
    requests.first { $0.top < offset - 0.5 && $0.bottom > offset + 0.5 }
  }

  /// The requests that are whole in view, or that fill it from their start or from further down, each as its own list
  /// shows it. What another leaves room for the heading of is not one.
  var shown: Set<String> {
    Set(
      requests.filter {
        let top = max(offset, $0.list.lowerBound)
        let bottom = min(offset + room, $0.list.upperBound)
        let isWhole = $0.top >= top - 0.5 && $0.bottom <= bottom + 0.5
        // The first has the list's margin over it.
        let fills = $0.top <= top + LLA.Space.l + 0.5 && $0.bottom >= bottom - 0.5
        return top < bottom && (isWhole || fills)
      }.map(\.id))
  }

  /// A move that is not the owner's.
  enum Move: Equatable {
    case goes(to: CGFloat)
    /// It stood further down than there is anything now, and ends up at the end by itself.
    case rests
  }

  /// What the scroll does when this is drawn after `old`, so that no request's buttons are in view without its words:
  /// it goes to the top of the one the edge cuts. It stays where the edge cuts none, or one that it cut before, that
  /// had been read (`DockedMemory`), and that stands where it stood or is as it was with only something else changed.
  /// A change of the offset alone is the owner's own scrolling. A new error is gone to, unless that would cut a
  /// request that had not been read: that one is stopped at, with the error under it.
  func move(after old: DockedDrawing, read: Set<String>) -> Move? {
    // Where it stood. If it can stay, whatever the offset did in this pass is the owner's. If it cannot, it ends up
    // at the end. Past either end it only bounces.
    let stood = min(max(old.offset, 0), old.end)
    let rests = stood > end + 0.5
    let after = rests ? end : min(max(offset, 0), end)
    let before = rests ? stood : after
    var goal: CGFloat?
    if let newError {
      let error = min(newError, end)
      goal = cut(at: error).flatMap { read.contains($0.id) ? nil : $0.top } ?? error
    } else if requests == old.requests, height == old.height, room == old.room {
      return nil
    } else if let cut = cut(at: after) {
      let was = old.cut(at: before)
      let stands =
        was.map {
          $0.id == cut.id
            && (requests == old.requests || abs(($0.top - before) - (cut.top - after)) <= 0.5)
        } ?? false
      if !stands || !read.contains(cut.id) { goal = cut.top }
    }
    if let goal = goal.map({ max(0, $0) }), abs(goal - after) > 0.5 { return .goes(to: goal) }
    return rests ? .rests : nil
  }
}

/// What a scroll around docked requests remembers from one drawing to the next.
nonisolated struct DockedMemory: Equatable {
  /// The requests that have ever been in view (`DockedDrawing.shown`).
  private var seen: Set<String> = []
  /// Those the owner had just read when this was drawn last: in view, or past their start with their words seen.
  private var read: Set<String> = []
  /// Where the scroll stood when it was sent somewhere else. What is laid out before it gets there is never on screen.
  private var leaving: CGFloat?

  /// What the scroll does now that `new` is drawn after `old`.
  mutating func move(from old: DockedDrawing, to new: DockedDrawing) -> DockedDrawing.Move? {
    if old.offset != leaving { leaving = nil }
    // Nor has what came with a new error been read.
    if old.newError == nil, leaving == nil {
      read = old.shown
      seen.formUnion(read)
      if let cut = old.cut(at: min(max(old.offset, 0), old.end)), seen.contains(cut.id) {
        read.insert(cut.id)
      }
    }
    let move = new.move(after: old, read: read)
    if case .goes = move { leaving = new.offset }
    return move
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
/// (`DockedDrawing.move`), to where what a request asks is seen over its buttons. A move of its own holds the answers
/// in it for a second, since another request's may have come under the finger; the owner's scrolling holds nothing.
struct DockedScroll<Content: View>: View {
  /// For a scroll whose content is arranged another way once there is more than is in view (`OverField`): whether
  /// there is. That moves the requests though nothing scrolls, so it holds the answers as a move does.
  var scrolls: Binding<Bool>?
  @ViewBuilder let content: Content
  @State private var position = ScrollPosition(edge: .top)
  @State private var memory = DockedMemory()
  /// Its last move of its own, for a second.
  @State private var movedAt: Date?
  @Environment(\.answersHeld) private var held

  var body: some View {
    ScrollView {
      content.environment(\.answersHeld, held || movedAt != nil).backgroundPreferenceValue(DockedFrames.self)
      { frames in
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
          var memory = memory
          let move = memory.move(from: old, to: new)
          // The owner's scrolling changes it a few times at most, and draws nothing again.
          if memory != self.memory { self.memory = memory }
          let isRearranged = scrolls.map { $0.wrappedValue != new.scrolls } ?? false
          if isRearranged { scrolls?.wrappedValue = new.scrolls }
          guard move != nil || isRearranged else { return }
          movedAt = .now
          // By offset: going to a request by its id is lost when the list gets shorter than where it stood, and
          // moves only the innermost scroll.
          if case .goes(let to) = move { position.scrollTo(y: to) }
        }
      }
    }
    .scrollPosition($position)
    .task(id: movedAt) {
      guard movedAt != nil else { return }
      try? await Task.sleep(for: .seconds(AnswerHold.interval))
      if !Task.isCancelled { movedAt = nil }
    }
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
