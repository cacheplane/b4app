import SwiftUI

#if DEBUG
  import Synchronization

  /// The widths a transcript was laid out at, in order, for a test that puts one in the environment.
  nonisolated final class TranscriptWidths: Sendable {
    /// The text's width, and that of the column it stands in, to half a point.
    nonisolated struct Step: Equatable, Sendable {
      var text: CGFloat
      var column: CGFloat
    }

    private let noted = Mutex<[Step]>([])

    /// A layout at the last one's widths adds nothing.
    func note(_ step: Step) {
      func rounded(_ width: CGFloat) -> CGFloat { (width * 2).rounded() / 2 }
      let step = Step(text: rounded(step.text), column: rounded(step.column))
      noted.withLock { if $0.last != step { $0.append(step) } }
    }

    var steps: [Step] { noted.withLock { $0 } }
  }

  extension EnvironmentValues {
    /// Nil in the app, which then records nothing.
    @Entry var transcriptWidths: TranscriptWidths? = nil
  }

  private struct TranscriptWidthRecorder: ViewModifier {
    @Environment(\.transcriptWidths) private var widths

    func body(content: Content) -> some View {
      if let widths {
        // Noted in the transform: the action runs at most once a frame.
        content.onGeometryChange(for: TranscriptWidths.Step.self) { [widths] proxy in
          let step = TranscriptWidths.Step(
            text: proxy.size.width, column: proxy.bounds(of: .scrollView)?.width ?? 0)
          widths.note(step)
          return step
        } action: { _ in
        }
      } else {
        content
      }
    }
  }
#endif

extension View {
  /// On the transcript's rows, inside their padding: notes each width they are laid out at while a test records.
  func recordsTranscriptWidth() -> some View {
    #if DEBUG
      return modifier(TranscriptWidthRecorder())
    #else
      return self
    #endif
  }
}
