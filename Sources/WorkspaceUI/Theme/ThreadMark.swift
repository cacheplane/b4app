import SwiftUI
import WorkspaceProtocol

extension ThreadState {
  /// What the mark says to VoiceOver: the shape carries the state, so it needs a name.
  public var spokenLabel: String {
    switch self {
    case .approve: return "Needs your approval"
    case .reply: return "Needs your reply"
    case .failed: return "Failed"
    case .finished: return "Finished"
    case .working: return "Working"
    case .quiet: return "Quiet"
    }
  }
}

/// A thread's state as one mark in a 12 pt box that grows with the text. The shape carries the state
/// and colour only reinforces it. Approve, reply and failed are an ink disc with a figure cut out of it (a
/// hole, never a painted colour): two bars, a question mark, an exclamation mark. Approve pulses a ring out
/// of its disc until the thread is opened (`acknowledged`). Finished is an outline with a check; working a
/// faint ring, the same size as the discs, with a lime arc that orbits; quiet nothing (the box keeps its
/// place). The Mac draws its discs at 9 pt and the phone at 10.5 (`MarkMetrics`). Under Reduce Motion, or
/// with `animated` off (the widget), nothing moves: the working mark is a still ring and arc.
public struct ThreadMark: View {
  let state: ThreadState
  let acknowledged: Bool
  let animated: Bool
  let tiny: Bool
  let ink: Color

  /// `tiny` draws in the 8 pt box of the phone's tab strip (`LLA.Metrics.markTiny`); the shapes keep their
  /// proportions. `box` is the side of the box in points, for a surface that draws the family larger
  /// (a connection's 16 pt icon); `nil` is 12, or 8 when `tiny`. `ink` is what the mark draws in ink,
  /// for a mark on an ink fill (the Mac sidebar's pressed tile); the working arc keeps its lime.
  public init(
    state: ThreadState, acknowledged: Bool = false, animated: Bool = true, tiny: Bool = false,
    box: CGFloat? = nil, ink: Color = LLA.Color.ink
  ) {
    self.state = state
    self.acknowledged = acknowledged
    self.animated = animated
    self.tiny = tiny
    self.ink = ink
    _size = ScaledMetric(
      wrappedValue: box ?? (tiny ? LLA.Metrics.markTiny : LLA.Metrics.mark), relativeTo: .body)
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The marks of the Mac's hidden sidebar are still.
  @Environment(\.sidebarShown) private var sidebarShown
  /// The phase of the one motion this mark has: the pulse ring spread out, or the arc turned once.
  @State private var moved = false
  /// The box's side: 12 pt at the default size (8 when tiny, `box` when given), growing with the text.
  /// Every measurement below is in a 12 by 12 box scaled to it.
  @ScaledMetric private var size: CGFloat

  /// When the mark moves: the pulse and the orbit are its only motion.
  public enum Motion {
    /// An approve mark pulses until its thread is opened since its latest activity.
    public static func pulses(state: ThreadState, acknowledged: Bool, reduceMotion: Bool) -> Bool {
      state == .approve && !acknowledged && !reduceMotion
    }

    /// A working mark's arc turns.
    public static func orbits(state: ThreadState, reduceMotion: Bool) -> Bool {
      state == .working && !reduceMotion
    }
  }

  private enum Movement: Equatable { case none, pulse, orbit }

  private var movement: Movement {
    let still = reduceMotion || !animated || !sidebarShown
    if Motion.pulses(state: state, acknowledged: acknowledged, reduceMotion: still) { return .pulse }
    if Motion.orbits(state: state, reduceMotion: still) { return .orbit }
    return .none
  }

  /// The family's numbers: the tiny box draws the phone's, since it scales the 10.5 pt geometry down.
  private var metrics: MarkMetrics { tiny ? .phone : .current }

  /// A figure's outline in the 12-unit box, to fill with the default rule.
  private func figure(_ figure: MarkFigure, line: CGFloat) -> some View {
    figure.path(in: CGRect(x: 0, y: 0, width: 12, height: 12), line: line)
      .frame(width: 12, height: 12)
  }

  /// A line weight on screen, as drawn in the group before the disc scale.
  private func line(_ weight: CGFloat) -> CGFloat { weight / metrics.discScale }

  /// The disc's circle with the figure's outline subtracted, in the 12-unit box. The figure's pieces are
  /// stroked outlines that wind alike (`MarkPath`), so they cover what they overlap once.
  private func disc(figure: MarkFigure, line: CGFloat) -> some View {
    let box = CGRect(x: 0, y: 0, width: 12, height: 12)
    let circle = Path(ellipseIn: box.insetBy(dx: 0.75, dy: 0.75))
    return circle.subtracting(figure.path(in: box, line: line))
      .frame(width: 12, height: 12)
  }

  public var body: some View {
    let metrics = metrics
    let scale = metrics.discScale
    // Line weights are on screen; the group is drawn in 12-unit box coordinates and scaled by the disc
    // scale about its centre, then by the box's own scale.
    let diameter: CGFloat = 10.5
    let width = line(metrics.workingLine)
    ZStack {
      switch state {
      case .approve, .reply, .failed:
        ZStack {
          if movement == .pulse {
            Circle().strokeBorder(ink, lineWidth: line(metrics.ringLine))
              .frame(width: diameter, height: diameter)
              .scaleEffect(moved ? 1.6 : 1.0)
              .opacity(moved ? 0 : 1)
          }
          // One filled path with the figure already cut out: no blend mode, so a widget's accented
          // or vibrant rendering cannot lose the hole.
          disc(figure: discFigure, line: line(metrics.figureLine))
            .foregroundStyle(ink)
        }
      case .finished:
        ZStack {
          Circle().strokeBorder(ink, lineWidth: line(metrics.ringLine))
            .frame(width: diameter, height: diameter)
          figure(.check, line: line(metrics.figureLine)).foregroundStyle(ink)
        }
      case .working:
        ZStack {
          Circle().strokeBorder(ink.opacity(0.22), lineWidth: width)
            .frame(width: diameter, height: diameter)
          Circle()
            .trim(from: 0, to: 0.25)
            .stroke(
              LLA.Color.working, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
            )
            .frame(width: diameter - width, height: diameter - width)
            // The trim starts at three o'clock; a still arc starts at twelve.
            .rotationEffect(.degrees(movement == .orbit && moved ? 270 : -90))
        }
      case .quiet:
        Color.clear
      }
    }
    .frame(width: 12, height: 12)
    .scaleEffect(scale * size / 12)
    .frame(width: size, height: size)
    // Keyed by the motion, not by the state: a row keeps its identity when its state changes in place,
    // and Reduce Motion can change while it is on screen. Each change resets the phase first, so a mark
    // that stops and starts again begins from rest.
    .task(id: movement) {
      var reset = Transaction()
      reset.disablesAnimations = true
      withTransaction(reset) { moved = false }
      guard movement != .none else { return }
      try? await Task.sleep(for: .milliseconds(30))
      guard !Task.isCancelled else { return }
      let animation: Animation =
        movement == .pulse
        ? .easeOut(duration: 1.25).repeatForever(autoreverses: false)
        : .linear(duration: 1.4).repeatForever(autoreverses: false)
      withAnimation(animation) { moved = true }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(state.spokenLabel)
    .accessibilityHidden(state == .quiet)
  }

  /// The figure cut out of this state's disc.
  private var discFigure: MarkFigure {
    switch state {
    case .approve: return .pause
    case .reply: return .question
    case .failed, .finished, .working, .quiet: return .bang
    }
  }
}
