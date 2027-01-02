import SwiftUI
import WorkspaceProtocol

#if os(macOS)
  /// The Mac's card, over the field: what the thread's latest turn is doing (`WorkCard`).
  struct ThreadCardView: View {
    let model: WorkspaceModel
    let detail: ThreadDetail
    @Environment(\.cardRoom) private var room
    /// The transcript asks it too.
    @Environment(\.threadOrders) private var orders
    /// The steps, agents and commands that are open, for the turn named.
    @State private var folds = CardFolds()
    /// A second, from when what moved them stands still.
    @State private var hold = AnswerHoldBox(interval: AnswerHold.interval + CardMotion.move)
    /// The change whose hold has run out: set only to draw the card again with its buttons live.
    @State private var holdEnded: Date?

    /// Its answers wait for a moment whenever something moves them (`AnswerHold`).
    private func held(_ card: WorkCard) -> Bool {
      _ = holdEnded
      hold.note(
        .threadCard(
          card.motion,
          answers: [card.asked, card.aside].map {
            $0.flatMap { model.shownAnswerState(requestId: $0.id)?.label }
          },
          error: model.lastError))
      return hold.holds
    }

    /// The moment an Agent Protocol prompt in view runs out.
    private var expiry: Date? {
      detail.requests.lazy.filter { $0.state == .pending }.compactMap {
        $0.payload["expiresAt"]?.stringValue.flatMap(Timestamp.date)
      }.filter { $0 > .now }.min()
    }
    @State private var expired: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var closing = ClosingRows<WorkCard>()
    @State private var closed: Date?
    /// The request VoiceOver is taken to.
    @AccessibilityFocusState private var heard: String?

    /// The thread's card now, worked out once for each drawing.
    private func card(asking: WorkCard.Asking) -> WorkCard? {
      let interval = TranscriptSignposts.begin("card")
      let card = WorkCard.of(
        detail, isSending: model.sendingThreadId == detail.thread.id,
        open: folds.open(in: detail, asking: asking), asking: asking, orders: orders)
      interval.end(card?.rows.count ?? 0)
      return card
    }

    var body: some View {
      let id = detail.thread.id
      let _ = (expired, closed)
      let asking = model.asking(in: detail.thread)
      let card = card(asking: asking)
      // Before the rows, which are drawn later: the end of the hold is read below.
      let held = card.map(held) ?? true
      VStack(spacing: 0) {
        ForEach(closing.kept(card.map { [$0] } ?? [], animates: !reduceMotion)) { kept in
          let card = kept.row
          CardBox(
            card: card, folds: folds, model: model, thread: detail.thread, requests: detail.requests,
            most: card.asksOwner ? room?.asking : room?.working, heard: $heard
          )
          .environment(\.answersHeld, held)
          .padding(.horizontal, LLA.Metrics.margin)
          .padding(.top, LLA.Space.s)
          .frame(maxWidth: LLA.Metrics.column)
          .frame(maxWidth: .infinity)
          .closes(kept.closes, to: .bottom, reduceMotion: reduceMotion)
          .transition(CardMotion.opening(from: .bottom, reduceMotion: reduceMotion))
        }
      }
      .animation(CardMotion.moving(reduceMotion), value: card == nil)
      .redraws(asTheyGo: closing, ended: $closed)
      // After an answer the reader goes on to the next request, or to the field. One that arrives moves nobody.
      .onChange(of: card?.asked?.id ?? card?.aside?.id) { old, next in
        guard let old, model.answeredInCard.remove(old) != nil else { return }
        if let next { heard = next } else { model.composerFocusRequest += 1 }
      }
      .onChange(of: card?.problem?.spoken) { _, words in
        if let words { model.announce(words) }
      }
      .redraws(atEndOf: hold, ended: $holdEnded)
      .task(id: expiry) {
        guard let expiry else { return }
        try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow) + 0.05))
        if !Task.isCancelled { expired = expiry }
      }
      // A background task's "Show in Transcript", for work the card holds.
      .onChange(of: model.transcriptReveal) { _, request in
        guard let request, request.threadId == id else { return }
        folds.reveal(request.itemId, in: detail, asking: model.asking(in: detail.thread), orders: orders)
      }
    }
  }

  /// What is open in the card. It belongs to one turn: another turn's card begins closed.
  @MainActor @Observable final class CardFolds {
    private var ids: Set<String> = []
    private var turnId: String?
    /// The row to bring into view, once.
    private(set) var target: String?

    func open(in detail: ThreadDetail, asking: WorkCard.Asking) -> Set<String> {
      turnId == Self.turn(in: detail, asking)?.id ? ids : []
    }

    private static func turn(in detail: ThreadDetail, _ asking: WorkCard.Asking) -> Turn? {
      WorkCard.turn(in: detail.turns, holding: CardProblem.heldTurn(in: detail, facts: asking.facts))
    }

    func toggle(_ id: String, turnId: String?) {
      if self.turnId != turnId { (self.turnId, ids) = (turnId, []) }
      if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
      target = nil
    }

    func reveal(
      _ itemId: String, in detail: ThreadDetail, asking: WorkCard.Asking, orders: ThreadOrderMemo? = nil
    ) {
      guard let turn = Self.turn(in: detail, asking),
        let holders = WorkCard.holders(of: itemId, in: detail, asking: asking, orders: orders)
      else { return }
      ids = (turnId == turn.id ? ids : []).union(holders)
      turnId = turn.id
      target = itemId
    }

    /// The row has been brought into view: the card follows the work again.
    func reached() { target = nil }
  }

  private struct CardBox: View {
    let card: WorkCard
    let folds: CardFolds
    let model: WorkspaceModel
    let thread: ConversationThread
    let requests: [RuntimeRequest]
    let most: CGFloat?
    let heard: AccessibilityFocusState<String?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var closing = ClosingRows<WorkCard.Row>()
    @State private var closed: Date?
    @State private var aim = Aim()
    /// The edge's last colour, which it keeps while its light goes out.
    @State private var tone = CalloutEdge.Tone.asks

    /// The row to keep where it was brought to while the card's rows open: until they have, it may not be able to
    /// stand there.
    private final class Aim {
      private var row: (id: String, anchor: UnitPoint)?
      private var until = Date.distantPast
      func take(_ id: String, anchor: UnitPoint = .top) {
        (row, until) = ((id, anchor), .now.addingTimeInterval(CardMotion.stands))
      }
      var now: (id: String, anchor: UnitPoint)? { Date.now < until ? row : nil }
    }

    var body: some View {
      let _ = closed
      let most = most ?? CardHeight.unmeasured
      let opening = CardMotion.opening(from: .bottom, reduceMotion: reduceMotion)
      ScrollViewReader { proxy in
        SharedRoom(most: most, least: most) {
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(closing.kept(card.rows, animates: !reduceMotion)) { kept in
                CardRow(
                  row: kept.row, card: card, folds: folds, model: model, thread: thread, requests: requests
                )
                .accessibilityFocused(heard, equals: kept.row.requestId)
                // A command goes where it stands, under its step.
                .closes(kept.closes, to: kept.row.isDoing ? .top : .bottom, reduceMotion: reduceMotion)
                .transition(opening)
              }
            }
            .animation(CardMotion.moving(reduceMotion), value: card.rows.map(\.id))
            .redraws(asTheyGo: closing, ended: $closed)
            .scrollTargetLayout()
            .padding(.vertical, CardMetrics.vertical)
            .padding(.horizontal, CardMetrics.padding)
          }
          .scrollBounceBehavior(.basedOnSize)
          // A request is as tall as what it asks, so nothing pulls it to an edge.
          .scrollTargetBehavior(CardScroll(rests: !card.asksOwner))
          .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { _, _ in
            if let row = aim.now { proxy.scrollTo(row.id, anchor: row.anchor) }
          }
        }
        .onChange(
          of: card.needsOwner ? card.asked?.id ?? card.problem?.kind.rawValue : nil, initial: true
        ) { _, asked in
          // It comes into view from its step down, whatever is open.
          if asked != nil, let top = card.top {
            aim.take(top)
            proxy.scrollTo(top, anchor: .top)
          }
        }
        .onChange(of: card.top, initial: true) { _, top in
          // What the owner has opened is theirs to read.
          if let top, folds.target == nil, !card.isOpened, card.aside == nil {
            aim.take(top)
            proxy.scrollTo(top, anchor: .top)
          }
        }
        .onChange(of: card.needsOwner ? nil : card.aside?.id, initial: true) { _, aside in
          // A question has the last row, which a long plan would leave under the card's edge.
          if let aside {
            aim.take(WorkCard.askId(aside))
            proxy.scrollTo(WorkCard.askId(aside), anchor: .top)
          } else if let top = card.top, !card.needsOwner, folds.target == nil, !card.isOpened {
            // Answered, it gives way to the step the work is at, once its row has gone.
            aim.take(top)
            Task { @MainActor in
              await Task.yield()
              proxy.scrollTo(top, anchor: .top)
            }
          }
        }
        .onChange(of: folds.target) { _, target in
          guard let target else { return }
          Task { @MainActor in
            await Task.yield()
            // What it opened is still as good as flat.
            aim.take(target, anchor: .center)
            proxy.scrollTo(target, anchor: .center)
            folds.reached()
          }
        }
      }
      .background(LLA.Color.bg)
      .clipShape(shape)
      .calloutEdge(
        arrival: nil, asksForAttention: card.needsOwner,
        style: CalloutEdgeStyle(
          tone: card.tone ?? tone, radius: Self.radius, reach: .threadCard, corners: .circular,
          rest: (LLA.Color.rule, 1))
      )
      .onChange(of: card.tone, initial: true) { _, new in if let new { tone = new } }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(card.spoken)
      .accessibilityIdentifier("turn-card")
    }

    /// The field's corners.
    private var shape: RoundedRectangle {
      RoundedRectangle(cornerRadius: Self.radius, style: .circular)
    }
    private static let radius = ComposerView.line / 2
  }

  /// Rests on whole rows while the card only shows work.
  private struct CardScroll: ScrollTargetBehavior {
    let rests: Bool

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
      if rests { ViewAlignedScrollTargetBehavior().updateTarget(&target, context: context) }
    }
  }

  private struct CardRow: View {
    let row: WorkCard.Row
    let card: WorkCard
    let folds: CardFolds
    let model: WorkspaceModel
    let thread: ConversationThread
    let requests: [RuntimeRequest]

    private func toggle(_ id: String) { folds.toggle(id, turnId: card.turnId) }

    var body: some View {
      switch row {
      case .step(let step):
        CardStepRow(
          text: step.text, mark: CardMarkView(mark: step.mark), weight: step.weight, note: step.note,
          isWhole: step.isWhole, canOpen: step.canOpen, open: card.isOpen(step.id),
          toggle: { toggle(step.id) }
        )
        .accessibilityLabel(step.spoken)
        .accessibilityIdentifier("card-step")
      case .earlier(let earlier):
        EarlierRow(earlier: earlier, open: card.isOpen(earlier.id)) { toggle(earlier.id) }.stepIndent(1)
      case .work(.step(let row)):
        StepRowView(row: row, streams: model.streams, open: card.isOpen(row.id)) { toggle(row.id) }
      case .work(.output(let row)):
        AgentOutputRow(row: row)
      case .work:
        // `Rows` makes no other entry.
        EmptyView()
      case .doing(let doing):
        CardDoingRow(doing: doing)
      case .request(let request):
        CardRequestRow(
          model: model, request: request, source: requests.first { $0.id == request.id }, card: card,
          toggle: toggle)
      case .problem(let problem):
        CardProblemRow(model: model, thread: thread, problem: problem, card: card)
          .id("\(thread.id)-\(problem.kind.rawValue)")
      }
    }
  }

  /// The command in progress, on one line, with its clock at the right.
  private struct CardDoingRow: View {
    let doing: WorkCard.Doing
    @State private var shown: WorkCard.Doing?
    @State private var since = Date.distantPast
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = LLA.Metrics.mark

    var body: some View {
      line(shown ?? doing).task(id: doing) {
        if let shown, doing.waits(for: shown) {
          let left = since.addingTimeInterval(CardMotion.commandStays).timeIntervalSinceNow
          if left > 0 { try? await Task.sleep(for: .seconds(left)) }
          if Task.isCancelled { return }
        }
        if shown?.text != doing.text { since = .now }
        shown = doing
      }
    }

    private func line(_ doing: WorkCard.Doing) -> some View {
      ZStack { words(doing).id(doing.text).transition(CardMotion.words) }
        .animation(CardMotion.fading, value: doing.text)
        .frame(minHeight: 20)
        .padding(.leading, markSize + CardMetrics.markGap)
        .padding(.bottom, CardMetrics.underCommand)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("card-doing")
        .accessibilityHidden(doing.text.isEmpty)
    }

    private func words(_ doing: WorkCard.Doing) -> some View {
      HStack(alignment: .firstTextBaseline, spacing: LLA.Space.m) {
        Text(doing.text)
          .font(doing.isMono ? LLAFont.codeSmall : LLAFont.small)
          .lineLimit(1)
          .truncationMode(.tail)
          .help(doing.text)
        Spacer(minLength: 0)
        if let start = doing.startedAt {
          ActivityClock(start: start).fixedSize()
        } else if let seconds = doing.seconds {
          Text(ActivityTime.duration(seconds)).monospacedDigit().fixedSize()
            .accessibilityLabel(ActivityTime.words(seconds))
        }
      }
      .font(LLAFont.small)
      .foregroundStyle(LLA.Color.muted)
    }
  }
#endif
