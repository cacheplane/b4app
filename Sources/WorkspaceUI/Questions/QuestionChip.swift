import SwiftUI

/// The hidden question card, tucked into the composer's bar: a black capsule that shows the card again.
struct QuestionChip: View {
  @Bindable var model: WorkspaceModel
  let threadId: String

  var body: some View {
    let text = WorkspaceModel.questionChipText(count: model.questionCount(threadId: threadId))
    Button {
      model.showQuestionCard(threadId: threadId)
    } label: {
      HStack(spacing: LLA.Space.xs) {
        Text(text).font(LLAFont.smallStrong).lineLimit(1)
        GlyphImage(.showQuestion, role: .indicator).accessibilityHidden(true)
      }
      .foregroundStyle(LLA.Color.bg)
      .padding(.horizontal, LLA.Space.m)
      .padding(.vertical, LLA.Space.xs)
      .background(Capsule().fill(LLA.Color.ink))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(text), show")
    .accessibilityIdentifier("async-question-chip")
  }
}
