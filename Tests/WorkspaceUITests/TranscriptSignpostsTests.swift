#if DEBUG
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  @Suite @MainActor struct TranscriptSignpostsTests {
    typealias Mark = TranscriptSignposts.Probe.Mark

    @Test func anIntervalEndsOnceWithItsValues() {
      let probe = TranscriptSignposts.Probe()
      TranscriptSignposts.$probe.withValue(probe) {
        let interval = TranscriptSignposts.begin("apply", .toolStarted)
        interval.end(3, 40)
        interval.end()
        TranscriptSignposts.event("turn-ended")
      }
      #expect(
        probe.marks == [
          Mark(phase: .began, name: "apply", kind: .toolStarted),
          Mark(phase: .ended, name: "apply", values: [3, 40]),
          Mark(phase: .event, name: "turn-ended"),
        ])
    }

    /// Marks made outside a probe reach the system alone.
    @Test func aProbeHearsOnlyItsOwnTest() {
      let probe = TranscriptSignposts.Probe()
      TranscriptSignposts.begin("card").end(1)
      #expect(probe.marks.isEmpty)
    }

    /// Nothing the wrapper takes can hold a text.
    @Test func theWrapperTakesNoText() throws {
      let sources = try SourceScan.code(in: "Sources/WorkspaceUI")
      let wrapper = try #require(sources["Sources/WorkspaceUI/TranscriptSignposts.swift"])
      // To the body's brace, so a signature over several lines is read whole.
      let signatures = try SourceScan.matches(of: #"\b(?:func\s+\w+|init)\b[^{]*"#, in: wrapper).map { $0[0] }
      #expect(signatures.count >= 3)
      for signature in signatures {
        let texts = try SourceScan.matches(of: #"\b(?:String|Substring|Any|JSONValue)\b"#, in: signature)
        #expect(texts.isEmpty, "\(signature)")
      }
    }
  }
#endif
