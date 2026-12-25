import Foundation
import Testing

@testable import NIOTransport

struct UnixSocketTransportBootstrapTests {
  @Test func aFinishedReaderReleasesTheWriterWaiter() async {
    let box = WriterBox()
    let waiting = Task { await box.waitForWriter() }
    let deadline = ContinuousClock.now + .seconds(1)
    var registered = false
    while ContinuousClock.now < deadline {
      if await box.hasPendingWaiter {
        registered = true
        break
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    await box.finish()

    #expect(registered, "the waiter never suspended")
    #expect((await waiting.value).map { _ in true } == nil)
    #expect((await box.waitForWriter()).map { _ in true } == nil)
  }
}
