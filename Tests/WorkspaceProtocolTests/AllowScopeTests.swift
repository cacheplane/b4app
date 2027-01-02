import Foundation
import Testing

@testable import WorkspaceProtocol

@Suite struct AllowScopeTests {
  @Test func allowScopeReadsOnlyRecognizedRequestValues() {
    #expect(AllowScope(requestPayload: ["request": ["allowScope": "session"]]) == .session)
    #expect(AllowScope(requestPayload: ["request": ["allowScope": "always"]]) == .always)
    #expect(AllowScope(requestPayload: ["request": ["command": "ls"]]) == nil)
    #expect(AllowScope(requestPayload: ["request": ["allowScope": "forever"]]) == nil)
    #expect(AllowScope(requestPayload: [:]) == nil)
    #expect(AllowScope(requestPayload: ["allowScope": "session"]) == nil)
  }
}
