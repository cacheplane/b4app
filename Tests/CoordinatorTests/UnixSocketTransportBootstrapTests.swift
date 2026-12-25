import Testing

@testable import NIOTransport

struct UnixSocketTransportBootstrapTests {
  @Test func aFinishedReaderReleasesTheWriterWaiter() async {
    await Self.checkFinish(on: WriterBox())
  }

  private static func checkFinish(on box: isolated WriterBox) async {
    // Start on the box's executor so the waiter registers before the task first suspends.
    let waiting = Task.immediate { await box.waitForWriter() }
    let registered = box.hasPendingWaiter
    #expect(registered, "the waiter never suspended")
    box.finish()

    #expect((await waiting.value).map { _ in true } == nil)
    #expect((await box.waitForWriter()).map { _ in true } == nil)
  }
}
