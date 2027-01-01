import Testing

@Suite struct EndlessMotionTests {
  /// A repeating SwiftUI animation draws the whole window for every frame (D-419). Motion that goes on for
  /// as long as something does is Core Animation's: `LayerMotion`, `BreathingLight`.
  @Test func nothingRepeatsForeverInSwiftUI() throws {
    func files(naming word: String) throws -> [String] {
      try ["Sources", "Apps"].flatMap { directory in
        try SourceScan.code(in: directory)
          .filter { try !SourceScan.matches(of: word, in: $0.value).isEmpty }.map(\.key)
      }.sorted()
    }
    #expect(try files(naming: "repeatForever") == [])
    // The control: the scan reads the files where such motion belongs.
    #expect(
      try files(naming: "CABasicAnimation") == [
        "Sources/WorkspaceUI/Theme/BreathingLight.swift", "Sources/WorkspaceUI/Theme/LayerMotion.swift",
      ])
  }
}
