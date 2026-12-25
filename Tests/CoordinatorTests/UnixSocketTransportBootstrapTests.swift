import Foundation
import Testing

@testable import NIOTransport

@Suite(.timeLimit(.minutes(5))) struct UnixSocketTransportBootstrapTests {
  @Test func aFinishedReaderReleasesTheWriterWaiter() async throws {
    let box = WriterBox()
    let waiting = Task { await box.waitForWriter() }
    // The task starts when a thread is free, which took longer than a second on a busy CI Mac. Nothing here
    // depends on how long, so the only limit is the suite's, for a waiter that never suspends.
    while !(await box.hasPendingWaiter) { try await Task.sleep(for: .milliseconds(10)) }
    await box.finish()

    #expect((await waiting.value).map { _ in true } == nil)
    #expect((await box.waitForWriter()).map { _ in true } == nil)
  }
}
