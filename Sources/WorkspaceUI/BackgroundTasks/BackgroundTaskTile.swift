import SwiftUI
import WorkspaceProtocol

/// The square card that draws one background task. Solid, never glass; the words come from
/// `BackgroundTaskTileModel`.
struct BackgroundTaskTile: View {
  let task: WorkspaceProtocol.BackgroundTask
  var canStop = true
  var now: @Sendable () -> Date = { Date() }
  var stop: () -> Void
  var showInTranscript: (() -> Void)? = nil
  #if os(iOS)
    /// The menus of the scroll view the tile is in.
    var menus = TouchMenus()
    @State private var lift = MenuLift()
  #endif

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.openURL) private var openURL
  /// Only a tile on screen runs its one-second clock; a tile the grid never built runs none.
  @State private var visible = true

  private var model: BackgroundTaskTileModel { BackgroundTaskTileModel(task: task) }
  private var large: Bool { dynamicTypeSize.isAccessibilitySize }

  var body: some View {
    let model = model
    let card = content(model)
      .padding(LLA.Metrics.tilePadding)
      .modifier(TileShape(square: !large))
      .background(
        RoundedRectangle(cornerRadius: LLA.Radius.tile, style: .continuous).fill(LLA.Color.bg)
      )
      .overlay(
        RoundedRectangle(cornerRadius: LLA.Radius.tile, style: .continuous)
          .strokeBorder(LLA.Color.rule, lineWidth: 1 / pixelScale)
      )
    let held = withMenu(card, menu(model))
      .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
    // An open task's spoken "running for" is read again each minute; an ended one's words do not move
    // by the minute ("3 min. ago" is re-read whenever the tile is drawn).
    if task.isOpen {
      TimelineView(.everyMinute) { _ in accessible(held, model) }
    } else {
      accessible(held, model)
    }
  }

  /// The tile as one accessibility element: its spoken label read at `now()`, its state, and its actions.
  private func accessible(_ card: some View, _ model: BackgroundTaskTileModel) -> some View {
    card
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(model.spokenLabel(now: now()))
      .accessibilityIdentifier("background-task-tile")
      .accessibilityValue(task.state.rawValue)
      .modifier(
        TileActions(
          canStop: model.stop == .button && canStop, stop: stop,
          copyURL: model.url.map { url in { Clipboard.copy(url.absoluteString) } }))
  }

  @Environment(\.displayScale) private var pixelScale

  private func content(_ model: BackgroundTaskTileModel) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .top) {
        BackgroundTaskMark(model.mark)
        Spacer(minLength: 0)
        stopControl(model)
      }
      Spacer(minLength: 0)
      if let time = model.time(now: now()) {
        clock(time)
      } else if let outcome = model.outcome {
        Text(outcome).font(LLAFont.tileOutcome)
          .foregroundStyle(model.outcomeIsDanger ? LLA.Color.danger : LLA.Color.ink)
      }
      if let caption = model.caption {
        Text(caption).font(LLAFont.caption).foregroundStyle(LLA.Color.muted)
      }
      Text(model.command).font(LLAFont.tileCommand).foregroundStyle(LLA.Color.muted)
        .lineLimit(large ? 3 : 1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let url = model.url, let text = model.urlText {
        urlRow(url, text)
      } else if let ended = model.endedLine(now: now()) {
        // "exit 1 · 3 min. ago" is wider than a 128 pt tile's text: there the parts take a line each.
        ViewThatFits(in: .horizontal) {
          Text(ended).lineLimit(1)
          VStack(alignment: .leading, spacing: 2) {
            ForEach(model.endedParts(now: now()), id: \.self) { Text($0).lineLimit(1) }
          }
        }
        .font(LLAFont.tileCommand).foregroundStyle(LLA.Color.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func clock(_ time: String) -> some View {
    if visible {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        Text(model.time(now: context.date) ?? time)
      }
      .font(LLAFont.tileTime).monospacedDigit().lineLimit(1)
    } else {
      Text(time).font(LLAFont.tileTime).monospacedDigit().lineLimit(1)
    }
  }

  @ViewBuilder private func stopControl(_ model: BackgroundTaskTileModel) -> some View {
    switch model.stop {
    case .button:
      Button(action: stop) {
        ZStack {
          Circle().fill(LLA.Color.surfaceRaised)
          GlyphImage(.stop, role: .fitted(LLA.Metrics.tileStop * 0.4))
            .foregroundStyle(LLA.Color.ink)
        }
        .frame(width: LLA.Metrics.tileStop, height: LLA.Metrics.tileStop)
        #if os(iOS)
          .frame(width: 44, height: 44).contentShape(Rectangle())
        #endif
      }
      .buttonStyle(.plain)
      .disabled(!canStop)
      #if os(iOS)
        .padding(-7)
      #endif
    case .spinner:
      ProgressView().controlSize(.small)
        .frame(width: LLA.Metrics.tileStop, height: LLA.Metrics.tileStop)
    case .hidden:
      EmptyView()
    }
  }

  private func urlRow(_ url: URL, _ text: String) -> some View {
    HStack(spacing: 4) {
      #if os(macOS)
        Button {
          if LinkPolicy.opens(url) { openURL(url) }
        } label: {
          urlText(text)
        }
        .buttonStyle(.plain)
      #else
        urlText(text)
      #endif
      Button {
        Clipboard.copy(url.absoluteString)
      } label: {
        Image(systemName: Glyph.copy.symbol).font(LLAFont.tileURL).foregroundStyle(LLA.Color.muted)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Copy URL")
      #if os(macOS)
        .help("Copy URL")
      #endif
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The link's words. `localhost:5173` is a few points wider than a 128 to 146 pt tile leaves beside the
  /// copy button, and the middle of it cut ("localh…t:8766") read as nothing: it shrinks a little first,
  /// and only a longer link is cut.
  private func urlText(_ text: String) -> some View {
    Text(text).font(LLAFont.tileURL).foregroundStyle(LLA.Color.accent).lineLimit(1)
      .minimumScaleFactor(0.8).truncationMode(.middle)
  }

  /// The tile with its long-press menu, or on the Mac its right click's. On iOS it is UIKit's, which keeps a
  /// finger that slides to an item (`TouchMenuAnchor`).
  private func withMenu(_ card: some View, _ items: [TouchMenuItem]) -> some View {
    #if os(iOS)
      card
        .modifier(GivesWayToPicture(lift: lift))
        .background {
          TouchMenuAnchor(face: card, items: items, lift: lift, menus: menus)
        }
    #else
      card.contextMenu {
        ForEach(items, id: \.title) { item in
          Button(item.title, action: item.choose).disabled(!item.isEnabled)
        }
      }
    #endif
  }

  private func menu(_ model: BackgroundTaskTileModel) -> [TouchMenuItem] {
    var items = [TouchMenuItem(title: "Copy Command") { Clipboard.copy(model.command) }]
    if let url = model.url {
      items.append(TouchMenuItem(title: "Copy URL") { Clipboard.copy(url.absoluteString) })
      #if os(macOS)
        if LinkPolicy.opens(url) { items.append(TouchMenuItem(title: "Open URL") { openURL(url) }) }
      #endif
    }
    if let showInTranscript {
      items.append(TouchMenuItem(title: "Show in Transcript") { showInTranscript() })
    }
    // A stopping row's Stop is already asked for: only a running row offers it.
    if task.state == .running {
      items.append(TouchMenuItem(title: "Stop", isEnabled: canStop) { stop() })
    }
    return items
  }
}

/// A square at the width it is given, or at accessibility sizes a card at least `tileMin` tall.
private struct TileShape: ViewModifier {
  let square: Bool
  func body(content: Content) -> some View {
    if square {
      SquareLayout { content }
    } else {
      content.frame(minHeight: LLA.Metrics.tileMin)
    }
  }
}

private struct TileActions: ViewModifier {
  let canStop: Bool
  let stop: () -> Void
  let copyURL: (() -> Void)?
  func body(content: Content) -> some View {
    // Each action is offered only when it can act: Stop on a running row that may stop, Copy URL with a URL.
    content.accessibilityActions {
      if canStop { Button("Stop", action: stop) }
      if let copyURL { Button("Copy URL", action: copyURL) }
    }
  }
}

/// Takes the width it is offered and is as tall as it is wide. `aspectRatio` shrank to nothing when a
/// host proposed a zero height, so the side is read from the width alone.
private struct SquareLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let side = proposal.width ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0
    return CGSize(width: side, height: side)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
