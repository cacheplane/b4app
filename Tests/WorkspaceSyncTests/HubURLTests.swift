import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceSync

@Suite struct HubURLTests {
  @Test func canonicalSpellingsOfOneHubAreEqual() throws {
    #expect(try HubURL.canonical("http://localhost:8080/") == "http://localhost:8080")
    #expect(try HubURL.canonical("HTTP://LOCALHOST:8080") == "http://localhost:8080")
    #expect(try HubURL.canonical(" https://hub.b4.run// ") == "https://hub.b4.run")
    #expect(throws: WorkspaceError.self) { try HubURL.canonical("http://hub.example.test") }
  }

  @Test func rejectsPlainHTTPOffLoopback() {
    for url in [
      "http://192.168.1.10:8080", "http://hub.example.test", "http://localhost.evil.test",
      "ftp://hub.example.test",
    ] {
      let error = #expect(throws: WorkspaceError.self) { try HubURL.validate(url) }
      #expect(error?.code == .protocolInvalid, "\(url)")
      #expect(error?.message == "The hub URL must use https (http is allowed only for localhost).")
    }
  }

  @Test func acceptsHTTPSAnywhereAndHTTPOnLoopback() throws {
    #expect(try HubURL.validate("https://hub.example.test").scheme == "https")
    #expect(try HubURL.validate("http://localhost:8080").host == "localhost")
    #expect(try HubURL.validate("http://127.0.0.1:8080").host == "127.0.0.1")
    #expect(try HubURL.validate("http://[::1]:8080").host == "::1")
    #expect(try HubURL.validate("  HTTPS://Hub.Example.test/base  ").host == "hub.example.test")
  }

  @Test func rejectsStringsThatAreNotURLs() {
    #expect(throws: WorkspaceError.self) { try HubURL.validate("") }
    #expect(throws: WorkspaceError.self) { try HubURL.validate("not a url") }
    #expect(throws: WorkspaceError.self) { try HubURL.validate("https://") }
  }
}
