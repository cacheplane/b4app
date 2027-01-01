#if os(macOS)
  import StreamingMarkdown
  import SwiftUI
  import WorkspaceProtocol

  /// What a request asks, in full, and what answers it, under the step that needs it (`CardRequest`).
  struct CardRequestRow: View {
    let model: WorkspaceModel
    let request: CardRequest
    /// The thread's own row of it.
    let source: RuntimeRequest?
    let card: WorkCard
    let toggle: (String) -> Void
    @Environment(\.answersHeld) private var held
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = LLA.Metrics.mark

    private var canAnswer: Bool { !held && source.map(model.canAnswer) == true }

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        if let reason = request.reason { quiet(reason) }
        if request.saysTitle {
          Text(request.title).font(LLAFont.rowStrong).foregroundStyle(LLA.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        ask
        ForEach(request.notes, id: \.self) { quiet($0) }
        if let source, let kept = model.keptAnswerNote(source) { quiet(kept) }
        if !request.buttons.isEmpty { buttons.padding(.top, LLA.Space.xs / 2) }
        if let reach = request.reach { quiet(reach) }
        if let source, !request.buttons.isEmpty, RequestChoices.isProtocolPrompt(source, connection: nil),
          model.saysAccessIsUnverified(source)
        {
          quiet("Saved request. Your Mac must verify access before you can respond.")
        }
        if let state = model.shownAnswerState(requestId: request.id) {
          Text(state.label).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("answer-state")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, markSize + CardMetrics.markGap)
      .padding(.top, LLA.Space.xs / 2)
      .padding(.bottom, CardMetrics.vertical)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("card-request")
    }

    private func quiet(_ text: String) -> some View {
      Text(text).font(LLAFont.small).foregroundStyle(LLA.Color.muted)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// In full: what is approved is never cut.
    private func code(_ text: String, id: String) -> some View {
      Text(text).font(LLAFont.codeSmall).foregroundStyle(LLA.Color.ink).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var ask: some View {
      switch request.ask {
      case .command(let command): code(command, id: "card-command")
      case .tool(let given): if let given { code(given, id: "card-input") }
      case .plan(let plan): CardPlan(text: plan, thread: source?.threadId ?? "")
      case .files(let files):
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(files.enumerated()), id: \.offset) { index, file in
            let id = "file-\(request.id)-\(index)"
            CardFileRow(file: file, open: card.isOpen(id)) { toggle(id) }
          }
        }
      case .question(let question):
        CardQuestionView(
          model: model, request: request, question: question, canAnswer: canAnswer)
      case .note(let note): quiet(note)
      }
    }

    private var buttons: some View {
      AnswerButtons {
        ForEach(request.buttons) { button in
          Button(button.label) {
            model.answeredInCard.insert(request.id)
            Task { await model.respond(requestId: request.id, decision: button.decision) }
          }
          .buttonStyle(AnswerButtonStyle(weight: button.weight))
          .accessibilityIdentifier(button.id)
        }
      }
      .disabled(!canAnswer)
    }
  }

  /// Buttons in a line, or under one another where they leave no room.
  struct AnswerButtons<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: LLA.Space.s, content: content)
        VStack(alignment: .leading, spacing: LLA.Space.s, content: content)
      }
    }
  }

  /// Ink, quiet, or words alone.
  struct AnswerButtonStyle: ButtonStyle {
    let weight: CardRequest.Button.Weight
    static let wordsPadding = LLA.Space.s + 2

    func makeBody(configuration: Configuration) -> some View {
      Label(weight: weight, configuration: configuration)
    }

    private struct Label: View {
      let weight: CardRequest.Button.Weight
      let configuration: Configuration
      @Environment(\.isEnabled) private var isEnabled
      @State private var hovering = false

      var body: some View {
        configuration.label
          .font(LLAFont.button)
          .lineLimit(1)
          .padding(.horizontal, weight == .words ? AnswerButtonStyle.wordsPadding : 14)
          .frame(minHeight: LLA.Metrics.control)
          .foregroundStyle(
            weight == .primary
              ? LLA.Color.bg : weight == .words && !hovering ? LLA.Color.muted : LLA.Color.ink
          )
          .background {
            switch weight {
            case .primary: Capsule().fill(LLA.Color.ink)
            case .quiet: Capsule().fill(hovering ? LLA.Color.rule : LLA.Color.surfaceRaised)
            case .words: Capsule().fill(.clear)
            }
          }
          .contentShape(Capsule())
          .opacity(configuration.isPressed ? 0.8 : 1)
          .opacity(isEnabled ? 1 : 0.45)
          .onHover { hovering = $0 && isEnabled }
      }
    }
  }

  /// A plan to go ahead with: the agent's own words, whole.
  private struct CardPlan: View {
    let text: String
    let thread: String
    @State private var memo = Memo()

    /// Parsed once, not each time the card is drawn.
    private final class Memo {
      private var text: String?
      private var document = MarkdownDocument()
      func document(of text: String, in thread: String) -> MarkdownDocument {
        if self.text != text {
          RenderWork.note(.parses, in: thread)
          (self.text, document) = (text, MarkdownParser.parse(text))
        }
        return document
      }
    }

    var body: some View {
      MarkdownText(document: memo.document(of: text, in: thread), streaming: false, thread: thread)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("card-plan")
    }
  }

  /// A file and how much of it would change; it opens to the difference.
  private struct CardFileRow: View {
    let file: FileChange
    let open: Bool
    let toggle: () -> Void
    @State private var hovering = false

    private var opens: Bool { file.diff?.isEmpty == false }

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.xs) {
        if opens {
          Button(action: toggle) { line }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("card-file")
        } else {
          line.accessibilityIdentifier("card-file")
        }
        if let what = file.isDeleted ? "Deletes the file" : file.movedTo.map({ "Moves to \($0)" }) {
          Text(what).font(LLAFont.small).foregroundStyle(LLA.Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("card-file-note")
        }
        if open, let diff = file.diff { StepOutputBlock(text: diff, copyLabel: "Copy diff") }
      }
    }

    private var line: some View {
      HStack(alignment: .firstTextBaseline, spacing: LLA.Space.s) {
        // A path is told by its end.
        Text(file.path).font(LLAFont.codeSmall).foregroundStyle(LLA.Color.ink)
          .lineLimit(1).truncationMode(.head).help(file.path)
        if opens {
          GlyphImage(open ? .disclosureOpen : .disclosureClosed, role: .indicator)
            .foregroundStyle(LLA.Color.muted).opacity(hovering || open ? 1 : 0)
        }
        Spacer(minLength: 0)
        Text(file.counts).font(LLAFont.small).monospacedDigit().foregroundStyle(LLA.Color.muted).fixedSize()
      }
      .frame(minHeight: CardMetrics.row - LLA.Space.xs)
      .contentShape(Rectangle())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(file.path), \(file.added) added, \(file.removed) removed")
    }
  }

  /// One question's choices: rows where they say more than a few words, else buttons in a line. One press answers,
  /// unless several may be picked.
  private struct CardQuestionView: View {
    let model: WorkspaceModel
    let request: CardRequest
    let question: CardQuestion
    let canAnswer: Bool
    /// Never leaves this view but as the answer.
    @State private var secret = ""

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        if question.count > 1 {
          Text("Question \(question.place) of \(question.count)")
            .font(LLAFont.small).monospacedDigit().foregroundStyle(LLA.Color.muted)
        }
        if question.hasRows {
          VStack(spacing: LLA.Space.xs + 2) { choices { AnyView(row($0, $1)) } }
        } else if !question.options.isEmpty {
          AnswerButtons {
            choices { index, option in
              AnyView(
                Button(option.label) { pick(option) }.buttonStyle(AnswerButtonStyle(weight: .quiet))
                  .accessibilityIdentifier("card-choice"))
            }
            if isOneLine { actions }
          }
        }
        if question.isSecret { LLAField("Answer", text: $secret, secure: true) }
        if model.draftRole.passesBy?.requestId == request.id {
          Text("What you've typed will be sent as a message.")
            .font(LLAFont.small).foregroundStyle(LLA.Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("card-draft-note")
        }
        if !isOneLine, sends || question.hasBack || request.canDismiss {
          AnswerButtons { actions }
            // Words alone start where the choices do.
            .padding(.leading, sends ? 0 : -AnswerButtonStyle.wordsPadding)
        }
      }
      .disabled(!canAnswer)
      .onChange(of: question.id) { secret = "" }
    }

    /// What is ticked or typed here is sent by a button.
    private var sends: Bool { question.isMulti || question.isSecret }
    /// The choices are a few short buttons, and what else can be done is beside them.
    private var isOneLine: Bool { !question.options.isEmpty && !question.hasRows && !sends }

    private func choices(_ draw: @escaping (Int, CardQuestion.Option) -> AnyView) -> some View {
      ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in draw(index, option) }
    }

    @ViewBuilder private var actions: some View {
      if sends {
        Button(question.sendTitle) { send() }
          .buttonStyle(AnswerButtonStyle(weight: .primary))
          .disabled(answer.isEmpty)
          .accessibilityIdentifier("card-send-answers")
      }
      if question.hasBack {
        Button("Back") { model.goBack(requestId: request.id) }
          .buttonStyle(AnswerButtonStyle(weight: .words))
          .accessibilityIdentifier("card-back")
      }
      if request.canDismiss {
        Button("Dismiss") {
          model.answeredInCard.insert(request.id)
          Task { await model.dismissQuestion(requestId: request.id) }
        }
        .buttonStyle(AnswerButtonStyle(weight: .words))
        .accessibilityIdentifier("card-dismiss")
      }
    }

    private func row(_ index: Int, _ option: CardQuestion.Option) -> some View {
      let isTicked = question.ticked.contains(index)
      return Button {
        if question.isMulti { model.toggle(index, of: question, requestId: request.id) } else { pick(option) }
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: LLA.Space.s) {
          if question.isMulti {
            GlyphImage(isTicked ? .optionTicked : .optionNotTicked, role: .inline).font(LLAFont.small)
              .foregroundStyle(isTicked ? LLA.Color.ink : LLA.Color.muted)
          }
          VStack(alignment: .leading, spacing: 1) {
            Text(option.label).font(LLAFont.rowMedium).foregroundStyle(LLA.Color.ink)
            if let detail = option.detail {
              Text(detail).font(LLAFont.small).foregroundStyle(LLA.Color.muted)
            }
          }
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
        }
      }
      .buttonStyle(CardChoiceStyle(isTicked: isTicked))
      .accessibilityAddTraits(isTicked ? .isSelected : [])
      .accessibilityIdentifier("card-choice")
    }

    private func pick(_ option: CardQuestion.Option) {
      model.answeredInCard.insert(request.id)
      Task { await model.give([option.label], to: question, requestId: request.id) }
    }

    private var answer: [String] {
      RequestChoices.answer(
        options: question.options.map(\.label), chosen: question.ticked,
        other: question.isSecret ? secret : model.typed(for: question, requestId: request.id))
    }

    private func send() {
      let answer = answer
      let takesTyped = !question.isSecret && !model.typed(for: question, requestId: request.id).isEmpty
      model.answeredInCard.insert(request.id)
      Task {
        if takesTyped {
          await model.giveTyped(question, requestId: request.id)
        } else {
          await model.give(answer, to: question, requestId: request.id)
        }
      }
    }
  }

  private struct CardChoiceStyle: ButtonStyle {
    let isTicked: Bool

    func makeBody(configuration: Configuration) -> some View {
      Label(isTicked: isTicked, configuration: configuration)
    }

    private struct Label: View {
      let isTicked: Bool
      let configuration: Configuration
      @Environment(\.isEnabled) private var isEnabled
      @State private var hovering = false

      var body: some View {
        let shape = RoundedRectangle(cornerRadius: LLA.Radius.input, style: .continuous)
        configuration.label
          .padding(.horizontal, LLA.Space.m)
          .padding(.vertical, LLA.Space.s - 1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(shape.fill(hovering || configuration.isPressed ? LLA.Color.surface : LLA.Color.bg))
          .overlay(shape.strokeBorder(isTicked ? LLA.Color.ink : LLA.Color.rule))
          .contentShape(shape)
          .opacity(isEnabled ? 1 : 0.45)
          .onHover { hovering = $0 && isEnabled }
      }
    }
  }
#endif
