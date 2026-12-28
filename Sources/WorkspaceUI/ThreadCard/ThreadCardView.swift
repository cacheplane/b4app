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
}

#if os(macOS)
  /// The Mac's card, over the field: what the thread's latest turn is doing (`WorkCard`).
  struct ThreadCardView: View {
    let model: WorkspaceModel
    let detail: ThreadDetail
    @Environment(\.requestsRoom) private var room
    /// The steps, agents and commands that are open, for the turn named.
    @State private var folds = CardFolds()

    var body: some View {
      let id = detail.thread.id
      Group {
        if let card = WorkCard.of(
          detail, isSending: model.sendingThreadId == id, open: folds.open(in: detail))
        {
          CardBox(card: card, folds: folds, streams: model.streams, most: room?.cardCap)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { room?.measured(.card, $0) }
            .onDisappear { room?.measured(.card, nil) }
            .padding(.horizontal, LLA.Metrics.margin)
            .padding(.top, LLA.Space.s)
            .frame(maxWidth: LLA.Metrics.column)
            .frame(maxWidth: .infinity)
        }
      }
      // A background task's "Show in Transcript", for work the card holds.
      .onChange(of: model.transcriptReveal) { _, request in
        guard let request, request.threadId == id else { return }
        folds.reveal(request.itemId, in: detail)
      }
    }
  }

  /// What is open in the card. It belongs to one turn: another turn's card begins closed.
  @MainActor @Observable final class CardFolds {
    private var ids: Set<String> = []
    private var turnId: String?
    /// The row to bring into view, once.
    private(set) var target: String?

    func open(in detail: ThreadDetail) -> Set<String> {
      turnId == WorkCard.turn(in: detail.turns)?.id ? ids : []
    }

    func toggle(_ id: String, turnId: String?) {
      if self.turnId != turnId { (self.turnId, ids) = (turnId, []) }
      if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
      target = nil
    }

    func reveal(_ itemId: String, in detail: ThreadDetail) {
      guard let turn = WorkCard.turn(in: detail.turns),
        let holders = WorkCard.holders(of: itemId, in: detail)
      else { return }
      ids = (turnId == turn.id ? ids : []).union(holders)
      turnId = turn.id
      target = itemId
    }
  }

  private struct CardBox: View {
    let card: WorkCard
    let folds: CardFolds
    let streams: MessageStreamStore
    let most: CGFloat?

    var body: some View {
      let most = most ?? CardHeight.unmeasured
      ScrollViewReader { proxy in
        SharedRoom(most: most, least: most) {
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(card.rows) { row in CardRow(row: row, card: card, folds: folds, streams: streams) }
            }
            .scrollTargetLayout()
            .padding(.vertical, CardMetrics.vertical)
            .padding(.horizontal, CardMetrics.padding)
          }
          .scrollBounceBehavior(.basedOnSize)
          .scrollTargetBehavior(.viewAligned)
        }
        .onChange(of: card.top, initial: true) { _, top in
          // What the owner has opened is theirs to read.
          if let top, folds.target == nil, !card.isOpened { proxy.scrollTo(top, anchor: .top) }
        }
        .onChange(of: folds.target) { _, target in
          guard let target else { return }
          Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(target, anchor: .center)
          }
        }
      }
      .background(LLA.Color.bg)
      .clipShape(shape)
      .overlay { shape.strokeBorder(LLA.Color.rule) }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(card.spoken)
      .accessibilityIdentifier("thread-card")
    }

    /// The field's corners.
    private var shape: RoundedRectangle {
      RoundedRectangle(cornerRadius: ComposerView.line / 2, style: .circular)
    }
  }

  private struct CardRow: View {
    let row: WorkCard.Row
    let card: WorkCard
    let folds: CardFolds
    let streams: MessageStreamStore

    private func toggle(_ id: String) { folds.toggle(id, turnId: card.turnId) }

    var body: some View {
      switch row {
      case .step(let step):
        CardStepRow(
          text: step.text, mark: CardMarkView(mark: step.mark), weight: step.weight, canOpen: step.canOpen,
          open: card.isOpen(step.id), toggle: { toggle(step.id) }
        )
        .accessibilityLabel(step.spoken)
        .accessibilityIdentifier("card-step")
      case .earlier(let earlier):
        EarlierRow(earlier: earlier, open: card.isOpen(earlier.id)) { toggle(earlier.id) }.stepIndent(1)
      case .work(.step(let row)):
        StepRowView(row: row, streams: streams, open: card.isOpen(row.id)) { toggle(row.id) }
      case .work(.output(let row)):
        AgentOutputRow(row: row)
      case .work:
        // `Rows` makes no other entry.
        EmptyView()
      case .doing(let doing):
        CardDoingRow(doing: doing)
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
