import SwiftUI
import WorkspaceProtocol

/// What the projects' capsules and the page around them share: the page reads it only as something is pressed, so
/// nothing here draws the page again.
@MainActor @Observable final class CapsuleDesk {
  var shelf = CapsuleShelf()
  /// Each one's box when it was last open, on the page: one that is leaving is still there as the next comes.
  @ObservationIgnored var boxes: [String: CGRect] = [:]
  /// The press that opened it is still being told to the page, which on an iPad hears it last.
  @ObservationIgnored private var isOpening = false

  func press(_ id: String) {
    shelf.press(id)
    guard shelf.open != nil else { return }
    isOpening = true
    Task { isOpening = false }
  }

  /// From a box itself, which may still be on its way out: closing it never opens it.
  func close(_ id: String) {
    if shelf.open == id { shelf.close() }
  }

  /// Whether a press on the page is the open box's own. One anywhere else closes it.
  func holds(_ point: CGPoint) -> Bool {
    isOpening || shelf.open.flatMap { boxes[$0] }?.contains(point) == true
  }
}

/// The threads' work, by project, and the threads whose latest turn completed.
struct ProjectWork: Equatable {
  var capsules: [ProjectCapsule] = []
  var finished: Set<String> = []
}

extension WorkspaceModel {
  /// Empty while it is not known.
  var projectWork: ProjectWork {
    guard knowsWork else { return ProjectWork() }
    let finished = threads.filter { thread in
      guard !thread.archived, thread.userDeletedAt == nil, let activity = thread.activity else {
        return false
      }
      return activity.latestTurnStatus == .terminal && activity.latestTurnOutcome == .completed
        && activity.openWork == 0 && activity.pendingRequests == 0
    }
    return ProjectWork(
      capsules: ProjectCapsules.of(threads, environments: environments, dismissed: dismissedCardIds) {
        activeTurnLabel(for: $0) != nil
      }, finished: Set(finished.map(\.id)))
  }
}

/// A capsule for each project with agents at work or waiting, resting on the new-thread page's horizon (D-418). One
/// pressed opens to its agents where it stands and the others make way. Nothing is approved here.
struct ProjectCapsulesView: View {
  let model: WorkspaceModel
  let desk: CapsuleDesk
  /// The page is at rest.
  let isShown: Bool
  let page: CGSize
  let contentBottom: CGFloat?
  @State private var widths: [String: CGFloat] = [:]
  @State private var frames: [String: CGRect] = [:]
  /// They take no press until they have come in: the one that brings them back may be where one of them stands.
  @State private var hasCome = false
  /// The light has run back to the horizon, or never left it. Before that there is nothing for them to rest on.
  @State private var hasLanded = true
  /// They come onto the line with it, one after another, and not only fade in.
  @State private var comesWithLight = false
  /// What VoiceOver is on, which goes with a press into the box and back out of it: what was pressed is gone.
  @AccessibilityFocusState private var heard: Heard?
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  #if os(macOS)
    @Environment(\.appearsActive) private var isInFront
  #else
    @Environment(\.scenePhase) private var scenePhase
    private var isInFront: Bool { scenePhase == .active }
  #endif

  private enum Heard: Hashable { case box(String), capsule(String) }

  private static let space = "project-capsules"
  private var shelf: CapsuleShelf { desk.shelf }
  private var isAtRest: Bool { isShown && hasLanded && shelf.open == nil }
  /// Whether a light runs back at all (`NewThreadHorizon`).
  private var lightTravels: Bool { !reduceMotion && !reduceTransparency && contrast != .increased }

  var body: some View {
    let top = HorizonPlace.capsules(height: page.height, contentBottom: contentBottom)
    ZStack {
      if let top, let contentBottom {
        let count = fitting
        if isAtRest, !widths.isEmpty {
          row(count).position(x: page.width / 2, y: top)
            // With the light, each comes by itself (`ComesOntoLine`).
            .transition(.asymmetric(insertion: comesWithLight ? .identity : .opacity, removal: .opacity))
        }
        if isShown, let open = opened(count) {
          let frame = CapsuleBox.frame(
            content: open.height, top: top, page: page, contentBottom: contentBottom)
          CapsuleBoxView(
            model: model, open: open, isTurning: isInFront, close: { desk.close(open.id) }
          )
          .transition(growth(from: frames[open.id] ?? frame, to: frame))
          .onChange(of: frame, initial: true) { desk.boxes[open.id] = $1 }
          .accessibilityFocused($heard, equals: .box(open.id))
          .id(open.id)
        }
      }
    }
    .frame(width: page.width, height: page.height)
    .coordinateSpace(.named(Self.space))
    .background { measures }
    .background { timers }
    .onChange(of: isShown) {
      hasLanded = isShown && !lightTravels
      comesWithLight = false
    }
    .task(id: isShown) {
      guard isShown, !hasLanded, (try? await Task.sleep(for: .seconds(NewThreadHorizon.lands))) != nil
      else { return }
      comesWithLight = true
      hasLanded = true
    }
    .task(id: isAtRest) {
      hasCome = false
      guard isAtRest, (try? await Task.sleep(for: .milliseconds(comesWithLight ? 450 : 250))) != nil else {
        return
      }
      hasCome = true
      comesWithLight = false
    }
    .animation(.easeOut(duration: 0.2), value: isShown)
    .animation(
      reduceMotion ? .easeOut(duration: 0.2) : .timingCurve(0.3, 1, 0.4, 1, duration: 0.35), value: shelf.open
    )
    // The words here do not grow past what a capsule holds; the thread list says the same at any size.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .onChange(of: model.projectWork, initial: true) { _, work in
      desk.shelf.update(work.capsules, finished: work.finished)
    }
    .onChange(of: shelf.open) { was, open in
      guard voiceOver, isShown, let id = open ?? was else { return }
      Task {
        // Once it is there to be heard.
        try? await Task.sleep(for: .milliseconds(400))
        heard = open == nil ? .capsule(id) : .box(id)
      }
    }
    // Its projects are done, or have room for capsules of their own.
    .onChange(of: shelf.open == CapsuleShelf.more && !rest(fitting).contains(where: \.isAtWork)) {
      _, isOver in
      if isOver { desk.shelf.close() }
    }
    .onChange(of: isShown && top != nil) { _, isThere in
      if !isThere { desk.shelf.close() }
    }
  }

  // MARK: The row

  /// How many capsules stand before the "+3" one.
  private var fitting: Int {
    ProjectCapsules.fitting(
      shelf.capsules.map { widths[$0.id] ?? 120 }, more: widths[CapsuleShelf.more] ?? 44, gap: CapsuleRow.gap,
      room: page.width - LLA.Space.xl * 2)
  }

  private func rest(_ count: Int) -> [ProjectCapsule] { Array(shelf.capsules.dropFirst(count)) }

  private func face(_ capsule: ProjectCapsule, note: String?) -> CapsuleFace {
    CapsuleFace(
      label: note ?? capsule.label, needs: capsule.needs,
      // What finished got to its end.
      ring: note == nil ? capsule.progress : 1, isTurning: isInFront && note == nil)
  }

  /// Drawn nowhere: how wide each is, before it is known which fit.
  private var measures: some View {
    let notes = shelf.notes
    return ZStack {
      ForEach(shelf.capsules) { capsule in
        CapsuleFace(label: notes[capsule.id] ?? capsule.label, needs: nil, ring: nil, isTurning: false)
          .fixedSize()
          .onGeometryChange(for: CGFloat.self, of: \.size.width) { widths[capsule.id] = $0 }
      }
      CapsuleFace(label: "+\(shelf.capsules.count)", needs: .approve, ring: nil, isTurning: false)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { widths[CapsuleShelf.more] = $0 }
    }
    .hidden()
  }

  private func row(_ count: Int) -> some View {
    let notes = shelf.notes
    let rest = rest(count)
    return HStack(spacing: CapsuleRow.gap) {
      ForEach(Array(shelf.capsules.prefix(count).enumerated()), id: \.element.id) { place, capsule in
        button(capsule.id, spoken: capsule.spoken, face: face(capsule, note: notes[capsule.id]))
          .modifier(ComesOntoLine(place: comesWithLight ? place : nil))
      }
      if !rest.isEmpty {
        let more = RestOfThem(rest)
        button(
          CapsuleShelf.more, spoken: more.spoken,
          face: CapsuleFace(
            label: "+\(rest.count)", needs: more.needs, ring: nil, isTurning: false, isWordsOnly: true)
        )
        .modifier(ComesOntoLine(place: comesWithLight ? count : nil))
      }
    }
    .fixedSize()
    .contentShape(Rectangle())
    .onHover { desk.shelf.hover($0) }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: notes)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: shelf.capsules.map(\.id))
    // Nothing says so when what is under the pointer goes.
    .onDisappear { desk.shelf.hover(false) }
  }

  /// Each says its finish for a moment, wherever it stands, also behind "+3".
  private var timers: some View {
    ForEach(shelf.notes.sorted { $0.key < $1.key }, id: \.key) { id, note in
      Color.clear.accessibilityHidden(true).task(id: "\(shelf.turn(of: id)) \(note)") {
        guard (try? await Task.sleep(for: CapsuleShelf.noteLasts)) != nil else { return }
        desk.shelf.endNote(id)
      }
    }
  }

  private func button(_ id: String, spoken: String, face: CapsuleFace) -> some View {
    Button {
      // Asked now: a row still fading out would answer as it was drawn.
      if hasCome { desk.press(id) }
    } label: {
      face
        .modifier(CapsuleGlass(radius: CapsuleRow.height / 2))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(Self.space))
    } action: {
      frames[id] = $0
    }
    .transition(.opacity)
    .accessibilityLabel(spoken)
    .accessibilityValue("Collapsed")
    .accessibilityFocused($heard, equals: .capsule(id))
    .accessibilityIdentifier("project-capsule-\(id)")
  }

  // MARK: Open

  private func opened(_ count: Int) -> OpenCapsule? {
    guard let id = shelf.open else { return nil }
    if id == CapsuleShelf.more {
      let rest = rest(count)
      return rest.isEmpty ? nil : OpenCapsule(id: id, projects: rest)
    }
    return shelf.capsules.first { $0.id == id }.map { OpenCapsule(id: id, projects: [$0]) }
  }

  private func growth(from: CGRect, to: CGRect) -> AnyTransition {
    AnyTransition(CapsuleGrowth(from: reduceMotion ? to : from, to: to))
  }
}

/// A capsule settling on the line as the light lands, each a moment after the one before it. With no place it is there.
private struct ComesOntoLine: ViewModifier {
  let place: Int?
  @State private var isThere: Bool

  init(place: Int?) {
    self.place = place
    _isThere = State(initialValue: place == nil)
  }

  func body(content: Content) -> some View {
    content
      .opacity(isThere ? 1 : 0)
      .scaleEffect(isThere ? 1 : 0.92)
      .offset(y: isThere ? 0 : 7)
      .onAppear {
        withAnimation(.timingCurve(0.2, 0.9, 0.3, 1, duration: 0.45).delay(Double(min(place ?? 0, 5)) * 0.06))
        {
          isThere = true
        }
      }
  }
}

/// The projects behind "+3".
private struct RestOfThem {
  let title: String
  let spoken: String
  let needs: ThreadState?

  init(_ projects: [ProjectCapsule]) {
    title = "\(projects.count) more \(projects.count == 1 ? "project" : "projects")"
    let waiting = projects.reduce(0) { $0 + $1.agents.count(where: \.needsOwner) }
    spoken = title + ProjectCapsules.needing(waiting)
    needs = projects.compactMap(\.needs).min()
  }
}

/// A ring, or the thread list's mark for a project that needs the owner, and words.
private struct CapsuleFace: View {
  let label: String
  let needs: ThreadState?
  let ring: Double?
  let isTurning: Bool
  /// "+3" has no ring.
  var isWordsOnly = false

  var body: some View {
    HStack(spacing: 7) {
      if needs != nil || !isWordsOnly {
        AgentMark(state: needs ?? .working, progress: ring, isTurning: isTurning)
      }
      Text(label).font(LLAFont.sans(12.5, relativeTo: .callout)).foregroundStyle(LLA.Color.ink).lineLimit(1)
        .contentTransition(.opacity)
    }
    .padding(.horizontal, 13)
    .frame(height: CapsuleRow.height)
  }
}

private struct AgentMark: View {
  let state: ThreadState
  let progress: Double?
  let isTurning: Bool

  /// Blue for what asks and red for what failed, as the cards' edges.
  static func color(_ state: ThreadState) -> Color {
    switch state {
    case .failed: LLA.Color.danger
    case .approve, .reply: LLA.Color.accent
    case .finished, .working, .quiet: LLA.Color.muted
    }
  }

  var body: some View {
    if state == .working {
      ProgressRing(progress: progress, isTurning: isTurning)
    } else {
      ThreadMark(state: state, animated: false, box: ProgressRing.size, ink: Self.color(state))
        .accessibilityHidden(true)
    }
  }
}

/// The capsules' glass; solid where the light behind it is not drawn either.
private struct CapsuleGlass: ViewModifier {
  let radius: CGFloat
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let isSolid = contrast == .increased || reduceTransparency
    content
      .background {
        if isSolid {
          shape.fill(LLA.Color.capsule)
        } else {
          shape.fill(.ultraThinMaterial)
          shape.fill(LLA.Color.capsule.opacity(0.7))
        }
      }
      .clipShape(shape)
      .overlay { shape.strokeBorder(PopoverChrome.line(scheme).color, lineWidth: isSolid ? 1 : 0.5) }
  }
}

// MARK: - The box

/// An open capsule: one project, or those that did not fit.
private struct OpenCapsule {
  let id: String
  let projects: [ProjectCapsule]

  static let row: CGFloat = 30
  static let heading: CGFloat = 24
  static let bottom: CGFloat = 8

  var isMore: Bool { id == CapsuleShelf.more }

  var height: CGFloat {
    CapsuleRow.height + Self.bottom
      + projects.reduce(0) { $0 + CGFloat($1.agents.count) * Self.row + (isMore ? Self.heading : 0) }
  }
}

/// The box comes out of its capsule and goes back into it, its rows showing as it is nearly there.
private struct CapsuleGrowth: Transition {
  let from: CGRect
  let to: CGRect

  func body(content: Content, phase: TransitionPhase) -> some View {
    content.modifier(Grown(progress: phase.isIdentity ? 1 : 0, from: from, to: to))
  }

  private struct Grown: ViewModifier, Animatable {
    var progress: Double
    let from: CGRect
    let to: CGRect

    var animatableData: Double {
      get { progress }
      set { progress = newValue }
    }

    func body(content: Content) -> some View {
      func at(_ value: (CGRect) -> CGFloat) -> CGFloat { value(from) + (value(to) - value(from)) * progress }
      let size = CGSize(width: max(at(\.width), 0), height: max(at(\.height), 0))
      return
        content
        .frame(width: to.width, height: to.height, alignment: .top)
        .opacity(progress)
        .frame(width: size.width, height: size.height, alignment: .top)
        .modifier(CapsuleGlass(radius: 15 + 4 * min(max(progress, 0), 1)))
        .opacity(min(max(progress * 4, 0), 1))
        .position(x: at(\.midX), y: at(\.midY))
    }
  }
}

private struct CapsuleBoxView: View {
  let model: WorkspaceModel
  let open: OpenCapsule
  let isTurning: Bool
  let close: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      Button(action: close) {
        header.frame(maxWidth: .infinity).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      // Esc, wherever the keys go: a press by key leaves them with the capsule, which has gone.
      .keyboardShortcut(.cancelAction)
      .accessibilityLabel(open.isMore ? RestOfThem(open.projects).spoken : open.projects[0].spoken)
      .accessibilityValue("Expanded")
      .accessibilityIdentifier("project-capsule-\(open.id)")
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(open.projects) { project in
            if open.isMore {
              Text(project.title)
                .font(LLAFont.sans(11, weight: .medium, relativeTo: .caption))
                .foregroundStyle(LLA.Color.muted).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, LLA.Space.s)
                .frame(height: OpenCapsule.heading, alignment: .bottomLeading)
                .accessibilityAddTraits(.isHeader)
            }
            ForEach(project.agents) { agent in
              CapsuleAgentRow(model: model, agent: agent, isTurning: isTurning)
            }
          }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, OpenCapsule.bottom)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  @ViewBuilder private var header: some View {
    if open.isMore {
      CapsuleFace(
        label: RestOfThem(open.projects).title, needs: nil, ring: nil, isTurning: false, isWordsOnly: true)
    } else {
      CapsuleFace(
        label: open.projects[0].label, needs: open.projects[0].needs, ring: open.projects[0].progress,
        isTurning: isTurning)
    }
  }
}

/// One agent: how it is, its title, and what it is doing or wants. Pressing it opens its thread.
private struct CapsuleAgentRow: View {
  let model: WorkspaceModel
  let agent: ProjectCapsule.Agent
  let isTurning: Bool
  @State private var isOver = false
  @Environment(\.showDetail) private var showDetail

  var body: some View {
    let doing = ProjectCapsules.doing(
      agent, kind: model.askedKind(agent.id),
      step: model.brief(for: agent.id)?.details.flatMap { ProjectCapsules.step($0.steps) })
    Button {
      guard let thread = model.threads.first(where: { $0.id == agent.id }) else { return }
      model.openFromSidebar(thread, showDetail: showDetail.callAsFunction)
    } label: {
      HStack(spacing: LLA.Space.s) {
        AgentMark(
          state: agent.state, progress: agent.progress.map { Double($0.done) / Double($0.total) },
          isTurning: isTurning)
        Text(agent.title).font(LLAFont.sans(12.5, weight: .medium, relativeTo: .callout))
          .foregroundStyle(LLA.Color.ink).lineLimit(1)
        Spacer(minLength: LLA.Space.s)
        Text(doing).font(LLAFont.sans(12, relativeTo: .callout))
          .foregroundStyle(AgentMark.color(agent.state))
          .lineLimit(1).fixedSize()
          .contentTransition(.opacity)
          .animation(.easeOut(duration: 0.2), value: doing)
      }
      .padding(.horizontal, LLA.Space.s)
      .frame(height: OpenCapsule.row)
      .background(RoundedRectangle(cornerRadius: 9).fill(LLA.Color.ink.opacity(isOver ? 0.08 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isOver = $0 }
    .accessibilityLabel(doing.isEmpty ? agent.title : "\(agent.title), \(doing)")
    .accessibilityIdentifier("capsule-agent-\(agent.id)")
    .modifier(ReadsAgent(model: model, id: agent.id, isWorking: agent.state == .working))
  }
}

/// While it is on screen a working agent's step is read, as the thread list's popover reads it. A read of an account
/// that has left ends nothing.
private struct ReadsAgent: ViewModifier {
  let model: WorkspaceModel
  let id: String
  let isWorking: Bool
  @State private var isVisible = false
  @State private var generation: Int?

  func body(content: Content) -> some View {
    content
      // A lazy stack makes rows well past those it shows.
      .onScrollVisibilityChange(threshold: 0.1) { isVisible = $0 }
      .onChange(of: isWorking && isVisible) { if isWorking && isVisible { begin() } else { end() } }
      .onDisappear { end() }
  }

  private func begin() {
    guard generation == nil else { return }
    generation = model.accountGeneration
    model.beginPeek(id)
  }

  private func end() {
    if generation == model.accountGeneration { model.endPeek(id) }
    generation = nil
  }
}
