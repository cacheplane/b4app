import SwiftUI
import WorkspaceProtocol

/// Codex's async questions in the open thread (the Codex async questions design): one raised card over
/// the composer holding every open question, each answered with Send or ended with Dismiss. Hide tucks
/// the card into the composer's bar (the Mac's chip, the iPhone strip's alert); the questions stay open.
struct AsyncQuestionCard: View {
  @Bindable var model: WorkspaceModel
  let threadId: String

  static func header(movedOn: Bool) -> String { movedOn ? "Codex asked, then went on" : "Codex is asking" }
  static let movedOnNote = "Codex carried on without an answer. Your answer still reaches it."

  var body: some View {
    let requests = model.asyncQuestions(threadId: threadId)
    let movedOn = requests.contains { model.movedOn($0) }
    LLACard(fill: .bg) {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        HStack(spacing: LLA.Space.s) {
          LLAStateDot(state: .waiting)
          Text(Self.header(movedOn: movedOn)).font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.ink)
          Spacer(minLength: LLA.Space.s)
          Button {
            model.hideQuestionCard(threadId: threadId)
          } label: {
            Label {
              Text("Hide")
            } icon: {
              GlyphImage(.hideQuestion, role: .indicator)
            }
            .font(LLAFont.small)
          }
          .buttonStyle(.llaLink)
          .accessibilityIdentifier("async-question-hide")
        }
        if movedOn {
          Text(Self.movedOnNote).llaCaption().fixedSize(horizontal: false, vertical: true)
        }
        DockedList(part: .questions) {
          VStack(alignment: .leading, spacing: LLA.Space.l) {
            ForEach(requests) { request in
              AsyncQuestionForm(model: model, request: request).dockedRequest(request.id)
            }
          }
        }
      }
    }
    .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    .padding(.horizontal, LLA.Metrics.margin)
    .padding(.top, LLA.Space.s)
    .frame(maxWidth: LLA.Metrics.column)
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("async-question-card")
  }
}

/// One async request's questions: single-choice options (the first chosen to start) and a field whose
/// text replaces the choice, then Send answer and Dismiss.
struct AsyncQuestionForm: View {
  @Bindable var model: WorkspaceModel
  let request: RuntimeRequest
  @Environment(\.answersHeld) private var held

  private var questions: [AsyncQuestion] { AsyncQuestions.questions(request.payload) }

  /// Kept on the model by request id, so Hide (which unmounts this form) and leaving the thread keep it.
  private var draft: QuestionDraft {
    get { model.questionDraft(request) }
    nonmutating set { model.setQuestionDraft(newValue, requestId: request.id) }
  }

  var body: some View {
    let current = draft
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      ForEach(questions, id: \.id) { question in
        VStack(alignment: .leading, spacing: LLA.Space.xs) {
          Text(question.title).font(LLAFont.smallStrong).foregroundStyle(LLA.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
          ForEach(question.options, id: \.self) { option in
            optionRow(option, chosen: current.choice[question.id] == option) {
              var next = current
              next.choice[question.id] = option
              draft = next
            }
          }
          LLAField(
            question.options.isEmpty ? "Your answer" : "Or type your own answer…",
            text: Binding(
              get: { current.typed[question.id] ?? "" },
              set: { text in
                var next = draft
                next.typed[question.id] = text
                draft = next
              }))
        }
      }
      HStack(spacing: LLA.Space.s) {
        Button("Send answer") { Task { await model.sendQuestionAnswer(request) } }
          .buttonStyle(.llaPrimary)
          .disabled(held || !model.canAnswer(request) || current.answers(for: questions).isEmpty)
          .accessibilityIdentifier("async-question-send")
        Button("Dismiss") { Task { await model.dismissQuestion(requestId: request.id) } }
          .buttonStyle(.llaSecondary)
          .disabled(held || !model.canAnswer(request))
          .accessibilityIdentifier("async-question-dismiss")
      }
      .padding(.top, LLA.Space.xs)
      if let state = model.shownAnswerState(requestId: request.id) {
        Text(state.label).font(LLAFont.caption)
          .foregroundStyle(state == .waiting ? LLA.Color.muted : LLA.Color.danger)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("answer-state")
      }
    }
  }

  private func optionRow(_ option: String, chosen: Bool, pick: @escaping () -> Void) -> some View {
    Button(action: pick) {
      HStack(spacing: LLA.Space.s) {
        GlyphImage(chosen ? .optionChosen : .optionNotChosen, role: .inline).font(LLAFont.small)
          .foregroundStyle(chosen ? LLA.Color.ink : LLA.Color.muted)
          .accessibilityHidden(true)
        Text(option).font(LLAFont.small).foregroundStyle(LLA.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, LLA.Space.m)
      .padding(.vertical, LLA.Space.s)
      .contentShape(Rectangle())
      .overlay(
        RoundedRectangle(cornerRadius: LLA.Radius.input, style: .continuous)
          .stroke(chosen ? LLA.Color.ink : LLA.Color.rule, lineWidth: chosen ? 1.5 : 1))
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}
