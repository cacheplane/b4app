#if os(macOS)
  import SwiftUI
  import WorkspaceProtocol

  /// What is wrong, under the step it stopped in or its own line: the rest of its words, and what fixes it.
  struct CardProblemRow: View {
    let model: WorkspaceModel
    let thread: ConversationThread
    let problem: CardProblem
    let card: WorkCard
    /// What came of the last press that did not settle it.
    @State private var result: Result?
    @State private var working = false
    @State private var detailsOpen = false
    @Environment(\.answersHeld) private var held
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = LLA.Metrics.mark

    private struct Result {
      var text: String
      var isRefusal: Bool
    }

    /// The row over this one says the title already.
    private var saysTitle: Bool {
      guard let at = card.rows.firstIndex(of: .problem(problem)) else { return true }
      let over = card.rows[..<at].reversed().lazy.compactMap { row -> WorkCard.Step? in
        if case .step(let step) = row { step } else { nil }
      }.first
      return over.map { problem.saysTitle(under: $0.text) } ?? true
    }

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        if saysTitle {
          Text(problem.title).font(LLAFont.rowStrong).foregroundStyle(LLA.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let path = problem.path {
          Text(path).font(LLAFont.codeSmall).foregroundStyle(LLA.Color.muted).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("problem-path")
        }
        if let text = problem.text {
          Text(text).font(LLAFont.small).foregroundStyle(LLA.Color.muted).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("problem-text")
        }
        if !problem.buttons.isEmpty { buttons.padding(.top, LLA.Space.xs / 2) }
        if let result {
          Text(result.text).font(LLAFont.small)
            .foregroundStyle(result.isRefusal ? LLA.Color.danger : LLA.Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("problem-result")
        }
        if detailsOpen, let details = problem.details { words(details) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, markSize + CardMetrics.markGap)
      .padding(.top, LLA.Space.xs / 2)
      .padding(.bottom, CardMetrics.vertical)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("card-problem")
      // Another error is another thing to say.
      .onChange(of: problem) { (result, detailsOpen) = (nil, false) }
    }

    private var buttons: some View {
      AnswerButtons {
        ForEach(problem.buttons) { button in
          Button(button.label) { press(button.action) }
            .buttonStyle(AnswerButtonStyle(weight: button.weight))
            .disabled(!canPress(button.action))
            .accessibilityIdentifier(button.id)
        }
        if problem.details != nil {
          Button(detailsOpen ? "Hide details" : "Details") { detailsOpen.toggle() }
            .buttonStyle(AnswerButtonStyle(weight: .words))
            .accessibilityIdentifier("recovery-details")
        }
      }
    }

    private func words(_ details: CardProblem.Details) -> some View {
      VStack(alignment: .leading, spacing: LLA.Space.xs) {
        Text(details.code).font(LLAFont.codeSmall)
        if let text = details.text {
          Text(text).font(LLAFont.small).fixedSize(horizontal: false, vertical: true)
        }
      }
      .foregroundStyle(LLA.Color.muted)
      .textSelection(.enabled)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("problem-details")
    }

    private func canPress(_ action: CardProblem.Action) -> Bool {
      guard !held else { return false }
      switch action {
      case .dismiss, .openConnections: return true
      case .newThread, .remedy(.newThread): return model.newThreadEntryReason == nil
      case .restartAndSend:
        return !model.busy
          && !model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      default: return !model.busy && !working
      }
    }

    private func press(_ action: CardProblem.Action) {
      result = nil
      working = true
      Task {
        await model.perform(action, in: thread)
        working = false
        // Another error than this one is its own problem's to say.
        guard problem.kind != .other else { return }
        // Nothing was asked of anyone, so an error there is an older one.
        if action == .openConnections { return }
        // It was only archived. Then this problem is over, and the error, which says what to do, is the next.
        if problem.kind == .session,
          model.detail?.thread.continuity == .available
            || model.lastFailure?.details?["reason"] == "native_session_archived"
        {
          return
        }
        if let error = model.lastError {
          result = Result(text: model.lastFailure?.message ?? error, isRefusal: true)
          // It is said here now, and is not left behind once this is settled. A problem that is itself an error
          // stays that error.
          if problem.isOfTurn || problem.kind == .session { model.lastError = nil }
        } else if action == .checkAgain {
          result = Result(
            text: problem.kind == .lostContact
              ? "Still unknown. Try again in a moment." : "Checked. Nothing has changed.", isRefusal: false)
        }
      }
    }
  }
#endif
