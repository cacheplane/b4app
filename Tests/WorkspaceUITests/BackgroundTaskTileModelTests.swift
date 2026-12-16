import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct BackgroundTaskTileModelTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func stamp(_ secondsBefore: Int) -> String {
    Timestamp.string(from: now.addingTimeInterval(-Double(secondsBefore)))
  }

  private func model(
    status: String = "running", title: String = "npm run dev",
    details: JSONValue = ["v": 1, "command": "npm run dev"], startedAgo: Int = 0, endedAgo: Int? = nil
  ) -> BackgroundTaskTileModel {
    BackgroundTaskTileModel(
      task: BackgroundTaskFixture.task(
        "a", status: status, title: title, details: details, startedAt: stamp(startedAgo),
        endedAt: endedAgo.map(stamp)))
  }

  @Test(arguments: [
    (0, "0:00"), (59, "0:59"), (724, "12:04"), (3_599, "59:59"), (3_600, "1:00:00"), (90_061, "25:01:01"),
  ])
  func theTimeIsMinutesThenHours(_ seconds: Int, _ text: String) {
    #expect(model(startedAgo: seconds).time(now: now) == text)
  }

  @Test func aStartAheadOfThisClockReadsZero() {
    #expect(model(startedAgo: -30).time(now: now) == "0:00")
  }

  @Test func anEndedRowHasNoTime() {
    #expect(model(status: "completed", startedAgo: 100, endedAgo: 10).time(now: now) == nil)
  }

  @Test func marksAndStopFollowTheState() {
    func pair(_ status: String) -> (BackgroundTaskTileModel.Mark, BackgroundTaskTileModel.StopControl) {
      let tile = model(status: status, endedAgo: status == "running" || status == "stopping" ? nil : 5)
      return (tile.mark, tile.stop)
    }
    #expect(pair("running") == (.running, .button))
    #expect(pair("stopping") == (.stopping, .spinner))
    #expect(pair("failed") == (.danger, .hidden))
    #expect(pair("lost") == (.danger, .hidden))
    #expect(pair("completed") == (.finished, .hidden))
    #expect(pair("stopped") == (.finished, .hidden))
  }

  @Test func anUnknownStatusIsRunningUntilItEnds() {
    let open = model(status: "paused")
    #expect(open.mark == .running)
    #expect(open.stop == .button)
    #expect(open.outcome == nil)
    #expect(model(status: "paused", endedAgo: 5).outcome == "Stopped")
  }

  @Test func outcomesAndTheirColour() {
    for (status, word, danger) in [
      ("completed", "Completed", false), ("stopped", "Stopped", false), ("failed", "Failed", true),
      ("lost", "Lost", true),
    ] {
      let tile = model(status: status, endedAgo: 5)
      #expect(tile.outcome == word)
      #expect(tile.outcomeIsDanger == danger)
    }
    #expect(model().outcome == nil)
    #expect(model().outcomeIsDanger == false)
  }

  @Test func theEndedLineCarriesTheExitCodeWhenKnown() {
    let withCode = model(
      status: "failed", details: ["v": 1, "command": "x", "exitCode": 1], startedAgo: 600, endedAgo: 180)
    #expect(withCode.endedLine(now: now) == "exit 1 · 3 min. ago")
    #expect(model(status: "failed", endedAgo: 180).endedLine(now: now) == "3 min. ago")
    #expect(model(status: "failed", endedAgo: 10).endedLine(now: now) == "just now")
    #expect(model().endedLine(now: now) == nil)
  }

  /// The parts the ended line is made of, so a tile too narrow for one line puts each on its own.
  @Test func theEndedLinesPartsAreTheExitCodeThenTheTime() {
    let withCode = model(
      status: "failed", details: ["v": 1, "command": "x", "exitCode": 1], startedAgo: 600, endedAgo: 180)
    #expect(withCode.endedParts(now: now) == ["exit 1", "3 min. ago"])
    #expect(model(status: "failed", endedAgo: 180).endedParts(now: now) == ["3 min. ago"])
    #expect(model().endedParts(now: now).isEmpty)
  }

  @Test func theCommandFallsBackToTheTitleThenAName() {
    #expect(model(title: "Dev server", details: ["v": 1]).command == "Dev server")
    #expect(model(title: "", details: ["v": 1]).command == "Background task")
    #expect(model(title: "  \n ", details: ["v": 1]).command == "Background task")
    #expect(model().command == "npm run dev")
  }

  @Test func aLongCommandIsKeptWhole() {
    let long = String(repeating: "a", count: 4_000)
    #expect(model(details: ["v": 1, "command": .string(long)]).command.count == 4_000)
  }

  @Test func theSpokenCommandStopsAtTwoHundredCharacters() {
    let long = String(repeating: "a", count: 4_000)
    let label = model(details: ["v": 1, "command": .string(long)]).spokenLabel(now: now)
    #expect(label.hasPrefix(String(repeating: "a", count: 200) + "\u{2026}, running for"))
    let exact = String(repeating: "b", count: 200)
    #expect(model(details: ["v": 1, "command": .string(exact)]).spokenLabel(now: now).hasPrefix(exact + ","))
  }

  @Test func anUnknownDetailsVersionDrawsTheTitleOnly() {
    let tile = model(
      title: "the title",
      details: ["v": 2, "command": "x", "url": "http://localhost:1", "monitor": true, "exitCode": 3])
    #expect(tile.command == "the title")
    #expect(tile.url == nil)
    #expect(tile.caption == nil)
    #expect(
      model(status: "failed", details: ["v": 2, "exitCode": 3], endedAgo: 5).endedLine(now: now) == "just now"
    )
  }

  @Test func onlyAWebURLOpens() {
    func tile(_ url: String) -> BackgroundTaskTileModel { model(details: ["v": 1, "url": .string(url)]) }
    #expect(tile("http://localhost:5173").url != nil)
    #expect(tile("http://localhost:5173").urlText == "localhost:5173")
    #expect(tile("http://localhost:5173/").urlText == "localhost:5173")
    #expect(tile("http://localhost:5173/admin").urlText == "localhost:5173/admin")
    #expect(tile("https://example.com").urlText == "example.com")
    for bad in ["file:///etc/passwd", "javascript:alert(1)", "mailto:a@b.c", "", "not a url"] {
      #expect(tile(bad).url == nil)
      #expect(tile(bad).urlText == nil)
    }
  }

  @Test func aMonitorHasItsCaption() {
    #expect(model(details: ["v": 1, "monitor": true]).caption == "Monitor")
    #expect(model().caption == nil)
  }

  @Test func theSpokenLabel() {
    let running = model(
      details: ["v": 1, "command": "npm run dev", "url": "http://localhost:5173"], startedAgo: 724)
    #expect(running.spokenLabel(now: now) == "npm run dev, running for 12 minutes, localhost 5173")
    #expect(model(startedAgo: 40).spokenLabel(now: now) == "npm run dev, running for 40 seconds")
    #expect(model(status: "stopping", startedAgo: 40).spokenLabel(now: now) == "npm run dev, stopping")
    let failed = model(
      status: "failed", details: ["v": 1, "command": "npm run dev", "exitCode": 1], startedAgo: 600,
      endedAgo: 180)
    #expect(failed.spokenLabel(now: now) == "npm run dev, failed, exit code 1, ended 3 min. ago")
  }

  @Test func relativeSaysJustNowUnderAMinute() {
    #expect(BackgroundTaskTileModel.relative(stamp(59), now: now) == "just now")
    #expect(BackgroundTaskTileModel.relative(nil, now: now) == "")
  }
}
