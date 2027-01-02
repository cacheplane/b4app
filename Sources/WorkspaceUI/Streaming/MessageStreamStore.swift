import Foundation
import Observation
import StreamingMarkdown
import WorkspaceProtocol

/// The streaming assistant messages of the open thread, by native item id, held outside
/// `ThreadDetail` so a delta re-evaluates only the row that reads its stream.
///
/// Never less than was shown: until the turn finishes, a completion carrying stale or empty text (the
/// phone's gap) leaves the row drawing what it showed, and a later delta for the same item id opens
/// a new stream that continues from the reader's place instead of replaying.
@MainActor @Observable public final class MessageStreamStore {
  /// Observed, so a row re-evaluates when its stream appears or goes.
  private var streams: [String: MessageStream] = [:]
  /// Bumps on every reveal of any stream; the transcript's follower reads it.
  private(set) var revision = 0

  /// Applied to every open stream, and to the streams opened later.
  @ObservationIgnored public var pacing: RevealPacing {
    didSet {
      guard pacing != oldValue else { return }
      for stream in streams.values { stream.pacing = pacing }
    }
  }

  /// The pacing the store was made with: paced in the app, immediate for a test that drives no
  /// ticker. The store keeps it until a transcript registers; from then on it applies while any viewer
  /// sees the text without Reduce Motion (`StreamViewer.pacing`).
  @ObservationIgnored private let preferredPacing: RevealPacing

  @ObservationIgnored private let makeTicker: @MainActor () -> any RevealTicker

  /// A settled reply's document and the text it was parsed from.
  private typealias Settled = (text: String, document: MarkdownDocument)
  /// The settled replies drawn from this store, by item id: what is on screen is never let go. A cache:
  /// reading it never changes what a view observes.
  @ObservationIgnored private var settled: [String: Settled] = [:]
  /// The documents of the threads read lately, shared by the model's stores. `reset()` leaves it alone, so
  /// another thread does not forget them. The model forgets what is gone, in `forget(threadId:)` (a deleted
  /// thread), `forgetWorkspace()` (the account) and `refreshSnapshot` (a thread no longer listed): a new way
  /// for a thread to go must forget it here too.
  let documents: SettledDocuments
  /// The last documents of the streams a turn's end let go, by native item id, with the text each
  /// received: the row takes one in place of a parse when its stored text is that text.
  @ObservationIgnored private var handedOver: [String: Settled] = [:]
  /// How many times a settled text was parsed; read by tests.
  @ObservationIgnored private(set) var settledParses = 0
  /// Told, as a turn ends, how many characters were still to show when the end shows them at once:
  /// once for the turn, all its streams together, and not at all when none were.
  @ObservationIgnored var onEndBurst: (@MainActor (Int) -> Void)?
  /// Told of every reveal of any stream, as `revision` is raised.
  @ObservationIgnored var onShown: (@MainActor () -> Void)?

  public convenience init() { self.init(documents: SettledDocuments()) }

  convenience init(documents: SettledDocuments) {
    self.init(pacing: .paced, makeTicker: { DisplayTicker() }, documents: documents)
  }

  init(
    pacing: RevealPacing, makeTicker: @escaping @MainActor () -> any RevealTicker,
    documents: SettledDocuments = SettledDocuments()
  ) {
    self.pacing = pacing
    preferredPacing = pacing
    self.makeTicker = makeTicker
    self.documents = documents
  }

  /// The transcripts that draw this store, by an id each makes for itself: two windows can show one
  /// thread, and a thread's new transcript can appear before the last one has gone.
  @ObservationIgnored private var viewers: [UUID: StreamViewer] = [:]

  /// While no viewer sees the text without Reduce Motion, every stream shows what it has received at
  /// once and no ticker runs; otherwise the store's own pacing applies.
  func transcriptAppeared(_ id: UUID, as viewer: StreamViewer) {
    viewers[id] = viewer
    updatePacing()
  }

  /// Does nothing for an id that is not registered: a transcript that has left can still be told that
  /// its window changed, and must not come back as a viewer.
  func transcriptChanged(_ id: UUID, to viewer: StreamViewer) {
    guard viewers[id] != nil else { return }
    viewers[id] = viewer
    updatePacing()
  }

  func transcriptDisappeared(_ id: UUID) {
    guard viewers.removeValue(forKey: id) != nil else { return }
    updatePacing()
  }

  private func updatePacing() {
    pacing = StreamViewer.pacing(for: viewers.values, preferred: preferredPacing)
  }

  func append(_ delta: String, to nativeItemId: String) {
    guard !delta.isEmpty else { return }
    let previous = streams[nativeItemId]
    if let previous, previous.isAccepting {
      previous.append(delta)
      return
    }
    // A completed stream may still be draining its backlog (the phone sends a gap's completion and
    // the whole-text delta back to back): it shows the rest now, and the new stream starts from it.
    if let previous, previous.phase == .streaming { previous.pacing = .immediate }
    previous?.discard()
    let stream = MessageStream(
      pacing: pacing, ticker: makeTicker(), revealedPrefix: previous?.shown ?? "")
    stream.onReveal = { [weak self] in
      guard let self else { return }
      self.revision += 1
      self.onShown?()
    }
    streams[nativeItemId] = stream
    stream.append(delta)
  }

  func complete(_ nativeItemId: String, finalText: String) {
    streams[nativeItemId]?.complete(finalText: finalText)
  }

  /// Completes every open stream with what it received, then forgets them all: the stored items'
  /// texts win from here.
  func turnFinished() {
    if pacing == .paced {
      let unshown = streams.values.reduce(0) { $0 + $1.unshownCharacters }
      if unshown > 0 { onEndBurst?(unshown) }
    }
    for (id, stream) in streams {
      stream.pacing = .immediate
      stream.complete(finalText: stream.received)
      handedOver[id] = (stream.received, stream.document)
    }
    forgetAll()
  }

  /// Another thread, no thread, or another account.
  func reset() {
    for stream in streams.values { stream.discard() }
    forgetAll()
    settled = [:]
    handedOver = [:]
  }

  /// A page can reuse its preview cache when there is no live text or
  /// completed document waiting to be picked up by the stored message.
  var hasReplies: Bool { !streams.isEmpty || !handedOver.isEmpty }

  /// The item's stream while the turn runs.
  func stream(for nativeItemId: String) -> MessageStream? { streams[nativeItemId] }

  func isStreaming(_ nativeItemId: String) -> Bool { streams[nativeItemId]?.phase == .streaming }

  /// What the row draws: the stream's shown text while it streams or while the stored text is only a
  /// prefix of it; otherwise the stored text.
  func text(for item: DisplayItem) -> String {
    let stored = item.payload["text"]?.stringValue ?? ""
    return winningStream(for: item, stored: stored)?.shown ?? stored
  }

  /// The document the row draws, chosen as `text(for:)` chooses. The stream's own document when it
  /// wins, so a reveal re-evaluates only the row that reads that stream; otherwise the document
  /// of the stored text: this store's own, the shared cache's, the last document of the item's stream when
  /// the turn's end handed it over with this very text, or a parse.
  func document(for item: DisplayItem) -> MarkdownDocument {
    let stored = item.payload["text"]?.stringValue ?? ""
    if let stream = winningStream(for: item, stored: stored) { return stream.document }
    if let entry = settled[item.id], entry.text == stored { return entry.document }
    // Taken whichever document is used: one left waiting would keep a page on the live store.
    let handed = item.nativeItemId.flatMap { handedOver.removeValue(forKey: $0) }
    let document: MarkdownDocument
    if let kept = documents.document(for: item, text: stored) {
      document = kept
    } else {
      if let handed, handed.text == stored {
        document = handed.document
      } else {
        settledParses += 1
        RenderWork.note(.parses, in: item.threadId)
        document = MarkdownParser.parse(stored)
      }
      documents.keep(document, for: item, text: stored)
    }
    settled[item.id] = (stored, document)
    return document
  }

  private func winningStream(for item: DisplayItem, stored: String) -> MessageStream? {
    guard let id = item.nativeItemId, let stream = streams[id] else { return nil }
    return stream.phase == .streaming || stream.shown.utf8.starts(with: stored.utf8) ? stream : nil
  }

  private func forgetAll() {
    for stream in streams.values { stream.onReveal = nil }
    if !streams.isEmpty { streams = [:] }
  }
}
