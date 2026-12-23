import Foundation
import Testing
import WorkspaceProtocol

@Suite struct ViewSettingsTests {
  private func decode(_ json: String) throws -> ViewSettings {
    try JSONCoding.decoder.decode(ViewSettings.self, from: Data(json.utf8))
  }

  @Test func defaultsWhenEverythingIsMissing() throws {
    let defaults = ViewSettings()
    #expect(defaults.arrangement == .needsYouFirst)
    #expect(defaults.showArchived == false)
    #expect(try decode("{}") == defaults)
    #expect(
      try decode(#"{"arrangement":null,"quietThreads":null,"showArchived":null,"density":null}"#) == defaults)
    #expect(ViewSettings.rowId == "view")
  }

  @Test func anUnknownValueReadsAsTheDefault() throws {
    #expect(try decode(#"{"arrangement":"spiral"}"#) == ViewSettings())
    // One unknown field does not cost the other its value.
    #expect(
      try decode(#"{"arrangement":"byEnvironment","showArchived":"yes"}"#)
        == ViewSettings(arrangement: .byEnvironment))
    #expect(try decode(#"{"arrangement":7,"showArchived":true}"#) == ViewSettings(showArchived: true))
    // And a known value round-trips.
    let set = ViewSettings(arrangement: .byEnvironment, showArchived: true)
    #expect(try decode(String(decoding: try JSONCoding.encoder.encode(set), as: UTF8.self)) == set)
  }

  @Test func storedValuesReadLeniently() {
    func read(_ arrangement: String?, _ showArchived: Bool?) -> ViewSettings {
      ViewSettings(arrangement: arrangement, showArchived: showArchived)
    }
    #expect(read(nil, nil) == ViewSettings())
    #expect(read("nonsense", true) == ViewSettings(showArchived: true))
    #expect(read("byEnvironment", nil) == ViewSettings(arrangement: .byEnvironment))
  }

  @Test func aStoredDensityIsIgnoredAndNeverWritten() throws {
    #expect(
      try decode(#"{"showArchived":true,"density":"dense"}"#) == ViewSettings(showArchived: true))
    #expect(try decode(#"{"density":"huge"}"#) == ViewSettings())
    #expect(try decode(#"{"density":7}"#) == ViewSettings())
    let data = try JSONCoding.encoder.encode(ViewSettings(showArchived: true))
    let object = try JSONCoding.decoder.decode([String: JSONValue].self, from: data)
    #expect(Set(object.keys) == ["arrangement", "showArchived"])
  }

  /// Where the threads that do not need you went (`quietThreads`), gone since the lists stopped
  /// reading it: an older build's settings and sets that carry it, whatever the value, still decode,
  /// and this build never writes it.
  @Test func anOlderBuildsQuietThreadsIsIgnored() throws {
    let expected = ViewSettings(arrangement: .byEnvironment, showArchived: true)
    for value in [#""hidden""#, #""collapsed""#, #""tiny""#, #""micro""#, "7", "null"] {
      let json = #"{"arrangement":"byEnvironment","quietThreads":\#(value),"showArchived":true}"#
      let settings = try decode(json)
      #expect(settings == expected, "\(value)")
      let encoded = try JSONCoding.encoder.encode(settings)
      let object = try JSONCoding.decoder.decode([String: JSONValue].self, from: encoded)
      #expect(Set(object.keys) == ["arrangement", "showArchived"], "\(value)")

      let set = try JSONCoding.decoder.decode(ViewSettingsSet.Params.self, from: Data(json.utf8))
      #expect(set == ViewSettingsSet.Params(arrangement: .byEnvironment, showArchived: true), "\(value)")
      // A set of it alone names no field.
      let alone = try JSONCoding.decoder.decode(
        ViewSettingsSet.Params.self, from: Data(#"{"quietThreads":\#(value)}"#.utf8))
      #expect(alone == ViewSettingsSet.Params(), "\(value)")
    }
  }

  @Test func aSetDecodesLeniently() throws {
    func params(_ json: String) throws -> ViewSettingsSet.Params {
      try JSONCoding.decoder.decode(ViewSettingsSet.Params.self, from: Data(json.utf8))
    }
    // A newer client's unknown value is left out (the stored value stays); the known fields still set.
    #expect(
      try params(
        #"{"arrangement":"spiral","density":"huge","showArchived":true}"#)
        == ViewSettingsSet.Params(showArchived: true))
    #expect(
      try params(#"{"arrangement":"byEnvironment","showArchived":"yes"}"#)
        == ViewSettingsSet.Params(arrangement: .byEnvironment))
    #expect(try params(#"{"arrangement":"sideways","showArchived":"yes"}"#) == ViewSettingsSet.Params())
    #expect(try params(#"{"density":"dense"}"#) == ViewSettingsSet.Params())
    #expect(
      try params(#"{"density":"dense","showArchived":true}"#) == ViewSettingsSet.Params(showArchived: true))
    // A known set round-trips.
    let all = ViewSettingsSet.Params(arrangement: .byEnvironment, showArchived: false)
    let encoded = try JSONCoding.encoder.encode(all)
    #expect(try params(String(decoding: encoded, as: UTF8.self)) == all)
    #expect(try JSONCoding.decoder.decode([String: JSONValue].self, from: encoded)["density"] == nil)
  }
}
