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
    #expect(defaults.quietThreads == .shown)
    #expect(defaults.showArchived == false)
    #expect(try decode("{}") == defaults)
    #expect(
      try decode(#"{"arrangement":null,"quietThreads":null,"showArchived":null,"density":null}"#) == defaults)
    #expect(ViewSettings.rowId == "view")
  }

  @Test func anUnknownValueReadsAsTheDefault() throws {
    #expect(try decode(#"{"quietThreads":"micro"}"#) == ViewSettings())
    // One unknown field does not cost the others their values.
    let mixed = try decode(#"{"arrangement":"byEnvironment","quietThreads":7,"showArchived":"yes"}"#)
    #expect(mixed == ViewSettings(arrangement: .byEnvironment))
    // And a known value round-trips.
    let set = ViewSettings(arrangement: .byEnvironment, quietThreads: .hidden, showArchived: true)
    #expect(try decode(String(decoding: try JSONCoding.encoder.encode(set), as: UTF8.self)) == set)
  }

  @Test func oldSidebarValuesReadAsShown() {
    func read(_ quiet: String?) -> ViewSettings {
      ViewSettings(arrangement: nil, quietThreads: quiet, showArchived: nil)
    }
    #expect(read("small") == ViewSettings())
    #expect(read("tiny") == ViewSettings())
    #expect(read(nil) == ViewSettings())
    #expect(read("nonsense") == ViewSettings())
    #expect(read("collapsed") == ViewSettings(quietThreads: .collapsed))
    #expect(read("hidden") == ViewSettings(quietThreads: .hidden))
  }

  @Test func aStoredDensityIsIgnoredAndNeverWritten() throws {
    #expect(
      try decode(#"{"quietThreads":"hidden","density":"dense"}"#) == ViewSettings(quietThreads: .hidden))
    #expect(try decode(#"{"density":"huge"}"#) == ViewSettings())
    #expect(try decode(#"{"density":7}"#) == ViewSettings())
    #expect(
      try decode(#"{"arrangement":"needsYouFirst","quietThreads":"tiny","showArchived":false}"#)
        == ViewSettings())
    let data = try JSONCoding.encoder.encode(ViewSettings(quietThreads: .hidden))
    let object = try JSONCoding.decoder.decode([String: JSONValue].self, from: data)
    #expect(Set(object.keys) == ["arrangement", "quietThreads", "showArchived"])
  }

  @Test func aSetDecodesLeniently() throws {
    func params(_ json: String) throws -> ViewSettingsSet.Params {
      try JSONCoding.decoder.decode(ViewSettingsSet.Params.self, from: Data(json.utf8))
    }
    // A newer client's unknown value is left out (the stored value stays); the known fields still set.
    #expect(
      try params(
        #"{"arrangement":"byEnvironment","quietThreads":"micro","density":"huge","showArchived":true}"#)
        == ViewSettingsSet.Params(arrangement: .byEnvironment, showArchived: true))
    #expect(try params(#"{"arrangement":"sideways","showArchived":"yes"}"#) == ViewSettingsSet.Params())
    // The old values read as the readers read them: `small` and `tiny` are `.shown`.
    #expect(try params(#"{"quietThreads":"small"}"#) == ViewSettingsSet.Params(quietThreads: .shown))
    #expect(try params(#"{"quietThreads":"tiny"}"#) == ViewSettingsSet.Params(quietThreads: .shown))
    #expect(try params(#"{"density":"dense"}"#) == ViewSettingsSet.Params())
    #expect(
      try params(#"{"density":"dense","showArchived":true}"#) == ViewSettingsSet.Params(showArchived: true))
    // A known set round-trips.
    let all = ViewSettingsSet.Params(arrangement: .byEnvironment, quietThreads: .hidden, showArchived: false)
    let encoded = try JSONCoding.encoder.encode(all)
    #expect(try params(String(decoding: encoded, as: UTF8.self)) == all)
    #expect(try JSONCoding.decoder.decode([String: JSONValue].self, from: encoded)["density"] == nil)
  }
}
