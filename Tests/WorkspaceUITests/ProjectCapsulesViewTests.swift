#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The projects' capsules on the new-thread page: where they stand, what they say, and what opens.
  @Suite(.serialized) @MainActor struct ProjectCapsulesViewTests {
    private static let size = CGSize(width: 900, height: 800)

    private static func working(
      _ id: String, _ environment: String? = ListFixture.b4app, plan: PlanProgress? = nil
    ) -> ConversationThread {
      var thread = ListFixture.thread(
        id, id, environment: environment, turn: "t-\(id)", status: .running, at: 1)
      thread.activity?.planProgress = plan
      return thread
    }

    private static func asking(_ id: String, _ environment: String?) -> ConversationThread {
      ListFixture.thread(
        id, id, environment: environment, turn: "t-\(id)", status: .waitingForUser, pending: 1, at: 1)
    }

    private static func finished(
      _ id: String, _ environment: String? = ListFixture.b4app
    )
      -> ConversationThread
    {
      ListFixture.thread(
        id, id, environment: environment, turn: "t-\(id)", status: .terminal, outcome: .completed, at: 2)
    }

    private static let three = [
      working("one"), working("two"), asking("three", ListFixture.marketing),
      working("four", ListFixture.docs),
    ]

    /// A page narrower than its window, since a test's window keeps its size.
    @Observable final class PageWidth {
      var width: CGFloat?
      init(_ width: CGFloat? = nil) { self.width = width }
    }

    private struct Sized<Content: View>: View {
      let width: PageWidth
      @ViewBuilder let content: Content
      var body: some View { content.frame(width: width.width) }
    }

    private func page(
      _ threads: [ConversationThread] = three, environments: [WorkEnvironment] = [], size: CGSize = size,
      reduceTransparency: Bool = false, reduceMotion: Bool = false, active: Bool = true,
      width: PageWidth = PageWidth()
    ) async throws -> (WorkspaceModel, HostedScreen) {
      let model = try await ListFixture.model()
      model.environments += environments
      model.threads = threads
      let screen = HostedScreen(
        Sized(width: width) { NewThreadView(model: model) }.environment(\.appearsActive, active)
          .environment(\._accessibilityReduceTransparency, reduceTransparency)
          .environment(\._accessibilityReduceMotion, reduceMotion), size: size)
      try await screen.until("the field") { screen.has("send") }
      return (model, screen)
    }

    private static func id(_ project: String) -> String { "project-capsule-\(project)" }

    /// The frame from the page's top left corner.
    private func frame(_ screen: HostedScreen, _ id: String, height: CGFloat = size.height) throws -> CGRect {
      let frame = try #require(screen.frame(id))
      return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }

    private func click(_ screen: HostedScreen, _ id: String) throws {
      let frame = try frame(screen, id)
      screen.click(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Presses the capsule until its box is there: at first it is still coming.
    private func open(_ screen: HostedScreen, _ project: String, showing row: String) async throws {
      for _ in 0..<40 where !screen.has("capsule-agent-\(row)") {
        try await screen.until("the capsule") { screen.has(Self.id(project)) }
        try click(screen, Self.id(project))
        try await Task.sleep(for: .milliseconds(100))
        screen.window.host.layoutSubtreeIfNeeded()
      }
      try await screen.until("the box") { screen.has("capsule-agent-\(row)") }
      // The press is over: another in the same instant would still be its own.
      try await Task.sleep(for: .milliseconds(50))
    }

    // MARK: At rest

    @Test func theyRestOnTheCurve() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      let ids = [ListFixture.marketing, ListFixture.b4app, ListFixture.docs].map(Self.id)
      try await screen.until("the capsules") { ids.allSatisfy(screen.has) }
      let frames = try ids.map { try frame(screen, $0) }
      for one in frames {
        #expect(abs(one.midY - 600) <= 1 && abs(one.height - 30) <= 1, "\(one)")
      }
      #expect(abs(frames[1].minX - frames[0].maxX - 8) <= 1 && abs(frames[2].minX - frames[1].maxX - 8) <= 1)
      #expect(abs((frames[0].minX + frames[2].maxX) / 2 - 450) <= 1)
      await model.disconnect()
    }

    @Test func eachIsAButtonThatSaysItsProject() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await screen.until("the capsules") { screen.has(Self.id(ListFixture.b4app)) }
      #expect(screen.element(Self.id(ListFixture.b4app))?.role == .button)
      #expect(screen.label(Self.id(ListFixture.b4app)) == "b4app, 2 agents")
      #expect(screen.label(Self.id(ListFixture.marketing)) == "Marketing site, 1 agent, one needs you")
      #expect(screen.value(Self.id(ListFixture.b4app)) == "Collapsed")
      await model.disconnect()
    }

    @Test func theyAreThereWithNoLight() async throws {
      let (model, screen) = try await page(reduceTransparency: true)
      defer { screen.close() }
      try await screen.until("the capsules") { screen.has(Self.id(ListFixture.b4app)) }
      #expect(abs(try frame(screen, Self.id(ListFixture.b4app)).midY - 600) <= 1)
      await model.disconnect()
    }

    @Test func noneWhereThereIsNoRoom() async throws {
      let size = CGSize(width: 900, height: 230)
      let (model, screen) = try await page(size: size)
      defer { screen.close() }
      try await Task.sleep(for: .milliseconds(300))
      screen.window.host.layoutSubtreeIfNeeded()
      #expect(!screen.has(Self.id(ListFixture.b4app)))
      await model.disconnect()
    }

    @Test func noneWithNoWork() async throws {
      let (model, screen) = try await page([Self.finished("done")])
      defer { screen.close() }
      try await Task.sleep(for: .milliseconds(300))
      screen.window.host.layoutSubtreeIfNeeded()
      #expect(!screen.elements.contains { $0.identifier?.hasPrefix("project-capsule") == true })
      await model.disconnect()
    }

    @Test func theyLeaveAsThePageStarts() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      let id = Self.id(ListFixture.b4app)
      try await screen.until("the capsules") { screen.has(id) }
      let at = try frame(screen, id)
      model.newThreadDraft.text = "Find the flaky test"
      try await screen.until("none") { !screen.has(id) }
      screen.click(at: CGPoint(x: at.midX, y: at.midY))
      try await screen.until("them again") { screen.has(id) }
      #expect(!screen.has("capsule-agent-one"), "One not there takes no press")
      await model.disconnect()
    }

    /// How long after the page goes back to rest its capsules are there.
    private func wait(reduceMotion: Bool, reduceTransparency: Bool = false) async throws -> Duration {
      SystemMotion.on()
      let (model, screen) = try await page(reduceTransparency: reduceTransparency, reduceMotion: reduceMotion)
      defer { screen.close() }
      let id = Self.id(ListFixture.b4app)
      try await screen.until("the capsules") { screen.has(id) }
      model.newThreadDraft.text = "Find the flaky test"
      try await screen.until("none") { !screen.has(id) && screen.has("picker-place") }
      let start = ContinuousClock.now
      screen.click(at: CGPoint(x: Self.size.width / 2, y: 60))
      try await screen.until("at rest") { !screen.has("picker-place") }
      try await screen.until("them again") { screen.has(id) }
      let took = ContinuousClock.now - start
      await model.disconnect()
      return took
    }

    /// The light runs back first: before that there is nothing under them.
    @Test func theyComeAsTheCurveLands() async throws {
      #expect(try await wait(reduceMotion: false) >= .seconds(NewThreadHorizon.lands))
    }

    /// Nothing travels then.
    @Test(arguments: [false, true]) func theyWaitForNoLightThatDoesNotMove(plain: Bool) async throws {
      #expect(
        try await wait(reduceMotion: !plain, reduceTransparency: plain) < .seconds(NewThreadHorizon.lands))
    }

    /// The curve has not moved.
    @Test func closingOneBringsThemBackAtOnce() async throws {
      SystemMotion.on()
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      let start = ContinuousClock.now
      screen.click(at: CGPoint(x: Self.size.width / 2, y: 60))
      try await screen.until("them again") { screen.has(Self.id(ListFixture.docs)) }
      #expect(ContinuousClock.now - start < .seconds(NewThreadHorizon.lands))
      await model.disconnect()
    }

    /// The middle at its narrowest, seven projects and one name of sixty letters.
    @Test func atTheSmallestTheyStayOnThePage() async throws {
      let size = CGSize(width: WindowColumns.middleFloor, height: 600)
      let projects = (0..<7).map { index in
        WorkEnvironment(
          id: "p\(index)", name: index == 0 ? String(repeating: "abcdef", count: 10) : "project-\(index)",
          manual: true)
      }
      let (model, screen) = try await page(
        projects.map { Self.working("w-\($0.id)", $0.id) }, environments: projects, size: size)
      defer { screen.close() }
      try await screen.until("the rest") { screen.has(Self.id("more")) }
      let there = screen.elements.filter { $0.identifier?.hasPrefix("project-capsule") == true }
      #expect(there.count >= 3)
      for one in there {
        let frame = try #require(one.frame)
        #expect(frame.minX >= 23 && frame.maxX <= size.width - 23, "\(frame)")
      }
      #expect(screen.label(Self.id("more")) == "\(8 - there.count) more projects")
      await model.disconnect()
    }

    @Test func aFinishIsSaidForAMoment() async throws {
      let (model, screen) = try await page([Self.working("Fix the login bug")])
      defer { screen.close() }
      let id = Self.id(ListFixture.b4app)
      try await screen.until("the capsule") { screen.has(id) }
      let width = try frame(screen, id).width
      model.threads = [Self.finished("Fix the login bug")]
      try await screen.until("its note") { ((try? frame(screen, id).width) ?? 0) > width + 60 }
      try await screen.until("no capsule") { !screen.has(id) }
      await model.disconnect()
    }

    /// Its capsule is as wide as its words at once, and nothing slides.
    @Test func aFinishMovesNothingUnderReduceMotion() async throws {
      SystemMotion.on()
      let (model, screen) = try await page([Self.working("Fix the login bug")], reduceMotion: true)
      defer { screen.close() }
      let id = Self.id(ListFixture.b4app)
      try await screen.until("the capsule") { screen.has(id) }
      let width = try frame(screen, id).width
      model.threads = [Self.finished("Fix the login bug")]
      var widths: [CGFloat] = []
      let start = ContinuousClock.now
      while ContinuousClock.now - start < .milliseconds(700) {
        screen.window.host.layoutSubtreeIfNeeded()
        if let now = try? frame(screen, id).width { widths.append(now) }
        try await Task.sleep(for: .milliseconds(10))
      }
      let wide = try #require(widths.last)
      #expect(wide > width + 60)
      #expect(widths.allSatisfy { abs($0 - width) < 1 || abs($0 - wide) < 1 })
      await model.disconnect()
    }

    /// A second press on a box's heading, or a held Esc, comes as it fades out.
    @Test func closingTwiceOpensNothing() {
      let desk = CapsuleDesk()
      desk.shelf.update(
        [ProjectCapsule(id: "a", title: "a", agents: [.init(id: "1", title: "a", state: .working)])],
        finished: [])
      desk.press("a")
      #expect(desk.shelf.open == "a")
      desk.close("a")
      desk.close("a")
      #expect(desk.shelf.open == nil)
    }

    /// The keys go to nothing in particular after a press by key: the capsule pressed is gone.
    @Test func escClosesAnOpenOne() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      let window = screen.window.window
      window.makeFirstResponder(nil)
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        let event = try #require(
          NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(event)
      }
      try await screen.until("closed") { !screen.has("capsule-agent-one") }
      await model.disconnect()
    }

    /// The box that is leaving says nothing of the one that has come.
    @Test func theBoxThatIsOpenHoldsItsOwnPresses() {
      let desk = CapsuleDesk()
      desk.shelf.update(
        ["a", "b"].map {
          ProjectCapsule(id: $0, title: $0, agents: [.init(id: "1\($0)", title: $0, state: .working)])
        }, finished: [])
      desk.shelf.press("a")
      desk.boxes["a"] = CGRect(x: 0, y: 0, width: 100, height: 100)
      #expect(desk.holds(CGPoint(x: 50, y: 50)))
      desk.shelf.press("b")
      desk.boxes["b"] = CGRect(x: 200, y: 0, width: 100, height: 100)
      #expect(desk.holds(CGPoint(x: 250, y: 50)) && !desk.holds(CGPoint(x: 50, y: 50)))
      desk.shelf.close()
      #expect(!desk.holds(CGPoint(x: 250, y: 50)))
    }

    // MARK: The rings

    private func turning(_ screen: HostedScreen) -> Int { LayerMotionTests.moving(screen).count }

    /// The main thread has no part in it: SwiftUI's own repeating animation draws the whole window for each frame.
    @Test func theRingsStopWhenTheWindowIsNotInFront() async throws {
      SystemMotion.on()
      let (model, screen) = try await page()
      defer { screen.close() }
      try await screen.until("two rings; the third project asks") { turning(screen) == 2 }
      model.newThreadDraft.text = "Find the flaky test"
      try await screen.until("none on a started page") { turning(screen) == 0 }
      await model.disconnect()
      let (behind, other) = try await page(active: false)
      defer { other.close() }
      try await other.until("the capsules") { other.has(Self.id(ListFixture.b4app)) }
      try await Task.sleep(for: .milliseconds(200))
      other.window.host.layoutSubtreeIfNeeded()
      #expect(turning(other) == 0)
      await behind.disconnect()
    }

    @Test func theRingsStandStillUnderReduceMotion() async throws {
      let screen = HostedScreen(
        ProgressRing(progress: nil, isTurning: true).environment(\._accessibilityReduceMotion, true),
        size: CGSize(width: 40, height: 40))
      defer { screen.close() }
      try await Task.sleep(for: .milliseconds(200))
      screen.window.host.layoutSubtreeIfNeeded()
      #expect(turning(screen) == 0)
    }

    // MARK: Open

    @Test func pressingItListsItsAgents() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      #expect(screen.has("capsule-agent-two") && !screen.has("capsule-agent-three"))
      #expect(screen.label("capsule-agent-one") == "one, Working")
      #expect(screen.value(Self.id(ListFixture.b4app)) == "Expanded")
      try await screen.until("the others gone") { !screen.has(Self.id(ListFixture.docs)) }
      try click(screen, Self.id(ListFixture.b4app))
      try await screen.until("closed") {
        !screen.has("capsule-agent-one") && screen.has(Self.id(ListFixture.docs))
      }
      await model.disconnect()
    }

    @Test func aRowOpensItsThreadAndKeepsTheDraft() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.marketing, showing: "three")
      #expect(screen.label("capsule-agent-three") == "three, Needs your reply")
      try await Task.sleep(for: .milliseconds(500))
      try click(screen, "capsule-agent-three")
      try await screen.until("the thread") { model.selectedThreadId == "three" }
      #expect(model.newThreadDraft.text.isEmpty)
      await model.disconnect()
    }

    @Test func aPressOutsideClosesItAndDoesNotStart() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      screen.click(at: CGPoint(x: 40, y: 40))
      try await screen.until("closed") { !screen.has("capsule-agent-one") }
      #expect(screen.has(Self.id(ListFixture.docs)) && !screen.has("picker-place"))
      await model.disconnect()
    }

    /// The others come back under that very press.
    @Test func aPressWhereAnotherStoodOnlyCloses() async throws {
      let (model, screen) = try await page(
        (0..<3).map { Self.working("w\($0)", "p\($0)") },
        environments: (0..<3).map {
          WorkEnvironment(id: "p\($0)", name: "a-rather-long-name-\($0)", manual: true)
        })
      defer { screen.close() }
      try await screen.until("the capsules") { screen.has(Self.id("p0")) }
      let first = try frame(screen, Self.id("p0"))
      // Its left end is outside the box, which is 350 wide in the middle.
      #expect(first.minX < 270)
      try await open(screen, "p1", showing: "w1")
      screen.click(at: CGPoint(x: first.minX + 4, y: first.midY))
      try await screen.until("closed") { !screen.has("capsule-agent-w1") && screen.has(Self.id("p0")) }
      try await Task.sleep(for: .milliseconds(150))
      screen.window.host.layoutSubtreeIfNeeded()
      #expect(!screen.has("capsule-agent-w0"))
      await model.disconnect()
    }

    @Test func aPressInTheBoxDoesNot() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      try await Task.sleep(for: .milliseconds(500))
      let row = try frame(screen, "capsule-agent-two")
      screen.click(at: CGPoint(x: row.midX, y: row.maxY + 3))
      try await Task.sleep(for: .milliseconds(500))
      screen.window.host.layoutSubtreeIfNeeded()
      #expect(screen.has("capsule-agent-one"))
      await model.disconnect()
    }

    @Test func aPressInTheFieldClosesAndStarts() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      let window = try #require(screen.window.window as? BackgroundWindow)
      window.simulatedButton = false
      try click(screen, "composer")
      window.simulatedButton = nil
      try await screen.until("started") { screen.has("picker-place") && !screen.has("capsule-agent-one") }
      await model.disconnect()
    }

    @Test func escClosesItFirst() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      model.newThreadFocusRequest += 1
      try await screen.until("the cursor") { screen.firstResponder is ComposerNSTextView }
      let editor = try #require(screen.firstResponder as? ComposerNSTextView)
      editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      try await screen.until("closed") {
        !screen.has("capsule-agent-one") && screen.has(Self.id(ListFixture.docs))
      }
      await model.disconnect()
    }

    @Test func theRestAreUnderTheirProjects() async throws {
      let size = CGSize(width: WindowColumns.middleFloor, height: 800)
      let projects = (0..<7).map { WorkEnvironment(id: "p\($0)", name: "project-\($0)", manual: true) }
      let (model, screen) = try await page(
        projects.map { Self.working("w-\($0.id)", $0.id) }, environments: projects, size: size)
      defer { screen.close() }
      try await open(screen, "more", showing: "w-p6")
      #expect(screen.elements.contains { $0.label == "project-6" })
      #expect(!screen.has("capsule-agent-w-p0"))
      await model.disconnect()
    }

    /// The window widens under the open "+n" until every project has its capsule.
    @Test func theRestCloseWhenAllFit() async throws {
      let projects = (0..<5).map { WorkEnvironment(id: "p\($0)", name: "project-\($0)", manual: true) }
      let width = PageWidth(WindowColumns.middleFloor)
      let (model, screen) = try await page(
        projects.map { Self.working("w-\($0.id)", $0.id) }, environments: projects,
        size: CGSize(width: 1100, height: 800), width: width)
      defer { screen.close() }
      try await open(screen, "more", showing: "w-p4")
      width.width = nil
      try await screen.until("every capsule", timeout: .seconds(10)) {
        projects.allSatisfy { screen.has(Self.id($0.id)) }
      }
      await model.disconnect()
    }

    // MARK: What it reads

    @Test func onlyTheRowsOnScreenAreRead() async throws {
      let all = (10..<30).map { Self.working("w\($0)") }
      let (model, screen) = try await page(all)
      defer { screen.close() }
      #expect(all.allSatisfy { !model.isPeeked($0.id) })
      try await open(screen, ListFixture.b4app, showing: "w10")
      try await screen.until("a read") { model.isPeeked("w10") }
      try await Task.sleep(for: .milliseconds(600))
      let read = all.filter { model.isPeeked($0.id) }.count
      #expect(read > 5 && read < 12, "\(read)")
      await model.disconnect()
    }

    @Test func closingEndsEveryRead() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      try await screen.until("the reads") { model.isPeeked("one") && model.isPeeked("two") }
      screen.click(at: CGPoint(x: 40, y: 40))
      try await screen.until("none") { !model.isPeeked("one") && !model.isPeeked("two") }
      await model.disconnect()
    }

    /// The read of a thread that has come to ask is its card's: the row's own ends.
    @Test func anAgentThatStopsWorkingIsNoLongerRead() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      try await screen.until("the reads") { model.isPeeked("one") && model.isPeeked("two") }
      model.threads = [Self.asking("one", ListFixture.b4app), Self.working("two")]
      try await screen.until("one read") { !model.isPeeked("one") && model.isPeeked("two") }
      await model.disconnect()
    }

    @Test func signingOutLeavesNoneCounted() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try await open(screen, ListFixture.b4app, showing: "one")
      try await screen.until("the reads") { model.isPeeked("one") }
      model.accountGeneration += 1
      model.forgetBriefs()
      // Another account's own read of a thread by that id.
      model.beginPeek("one")
      model.threads = []
      try await screen.until("the box gone") { !screen.has("capsule-agent-one") }
      try await Task.sleep(for: .milliseconds(600))
      #expect(model.isPeeked("one") && !model.isPeeked("two"))
      await model.disconnect()
    }
  }
#endif
