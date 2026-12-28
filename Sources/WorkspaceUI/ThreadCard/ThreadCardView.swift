import SwiftUI
import WorkspaceProtocol

/// How tall the card may be before it scrolls.
nonisolated enum CardHeight {
  /// Before the column has been measured.
  static let unmeasured: CGFloat = 240

  /// While it only shows work: half of what the transcript, the docked lists and the card have between them.
  static func working(room: CGFloat) -> CGFloat {
    max(2 * CardMetrics.vertical + 2 * CardMetrics.row, (room / 2).rounded(.down))
  }

  /// While it waits for the owner: all of it but what the transcript keeps.
  static func asking(room: CGFloat) -> CGFloat {
    max(working(room: room), room - RequestsHeight.transcriptLeast)
  }
}

#if os(macOS)
  /// The Mac's card, over the field: what the thread's latest turn is doing (`WorkCard`).
  struct ThreadCardView: View {
    let model: WorkspaceModel
    let detail: ThreadDetail
    @Environment(\.requestsRoom) private var room
    /// The steps, agents and commands that are open, for the turn named.
    @State private var folds = CardFolds()
    @State private var hold = AnswerHoldBox(interval: AnswerHold.interval)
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

    var body: some View {
      let id = detail.thread.id
      let _ = expired
      Group {
        let asking = model.asking(in: detail.thread)
        if let card = WorkCard.of(
          detail, isSending: model.sendingThreadId == id, open: folds.open(in: detail, asking: asking),
          asking: asking)
        {
          CardBox(
            card: card, folds: folds, model: model, thread: detail.thread, requests: detail.requests,
            most: card.asksOwner ? room?.askingCap : room?.cardCap
          )
          .environment(\.answersHeld, held(card))
          .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { room?.measured(.card, $0) }
          .onDisappear { room?.measured(.card, nil) }
          .padding(.horizontal, LLA.Metrics.margin)
          .padding(.top, LLA.Space.s)
          .frame(maxWidth: LLA.Metrics.column)
          .frame(maxWidth: .infinity)
        }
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
        folds.reveal(request.itemId, in: detail, asking: model.asking(in: detail.thread))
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

    func reveal(_ itemId: String, in detail: ThreadDetail, asking: WorkCard.Asking) {
      guard let turn = Self.turn(in: detail, asking),
        let holders = WorkCard.holders(of: itemId, in: detail, asking: asking)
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

    var body: some View {
      let most = most ?? CardHeight.unmeasured
      ScrollViewReader { proxy in
        SharedRoom(most: most, least: most) {
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(card.rows) { row in
                CardRow(
                  row: row, card: card, folds: folds, model: model, thread: thread, requests: requests)
              }
            }
            .scrollTargetLayout()
            .padding(.vertical, CardMetrics.vertical)
            .padding(.horizontal, CardMetrics.padding)
          }
          .scrollBounceBehavior(.basedOnSize)
          // A request is as tall as what it asks, so nothing pulls it to an edge.
          .scrollTargetBehavior(CardScroll(rests: !card.asksOwner))
        }
        .onChange(
          of: card.needsOwner ? card.asked?.id ?? card.problem?.kind.rawValue : nil, initial: true
        ) { _, asked in
          // It comes into view from its step down, whatever is open.
          if asked != nil, let top = card.top { proxy.scrollTo(top, anchor: .top) }
        }
        .onChange(of: card.top, initial: true) { _, top in
          // What the owner has opened is theirs to read.
          if let top, folds.target == nil, !card.isOpened, card.aside == nil {
            proxy.scrollTo(top, anchor: .top)
          }
        }
        .onChange(of: card.needsOwner ? nil : card.aside?.id, initial: true) { _, aside in
          // A question has the last row, which a long plan would leave under the card's edge.
          if let aside {
            proxy.scrollTo(WorkCard.askId(aside), anchor: .top)
          } else if let top = card.top, !card.needsOwner, folds.target == nil, !card.isOpened {
            // Answered, it gives way to the step the work is at, once its row has gone.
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
            proxy.scrollTo(target, anchor: .center)
            folds.reached()
          }
        }
      }
      .background(LLA.Color.bg)
      .clipShape(shape)
      .overlay { shape.strokeBorder(card.needsOwner ? LLA.Color.ink : LLA.Color.rule) }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(card.spoken)
      .accessibilityIdentifier("thread-card")
    }

    /// The field's corners.
    private var shape: RoundedRectangle {
      RoundedRectangle(cornerRadius: ComposerView.line / 2, style: .circular)
    }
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
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = LLA.Metrics.mark

    var body: some View {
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
      .frame(minHeight: 20)
      .padding(.leading, markSize + CardMetrics.markGap)
      .padding(.bottom, CardMetrics.underCommand)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("card-doing")
    }
  }
#endif
