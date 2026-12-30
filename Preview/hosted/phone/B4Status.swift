import Observation
import SwiftUI
import UIKit
import WorkspaceProtocol
import WorkspaceSync
import WorkspaceUI

struct PreviewStatusView: View {
  let status: PhonePreviewStatus
  let origin: String
  @State private var entry = PhoneCodeEntry()
  private struct Scan: Identifiable { let id = UUID() }
  private enum Focus { case issue, state, submit, scan }

  @State private var scan: Scan?
  @State private var suspended = false
  @State private var unlocked = UIApplication.shared.isProtectedDataAvailable
  @AccessibilityFocusState private var focus: Focus?
  @Environment(\.scenePhase) private var phase
  private var visible: Bool { phase == .active && unlocked }

  private var warning: String? {
    if entry.rejectedScan { return "That QR code isn’t a phone code. Scan the one in Project sync." }
    if entry.invalidEntry { return "Check the 47-character phone code on your Mac and try again." }
    return status.issue.map(message)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: LLA.Space.xl) {
        Text("B4 Projects · Private beta").llaSmallMuted()
        if !suspended, let warning {
          Text(warning).font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.danger)
            .accessibilityIdentifier("status.error")
            .accessibilityFocused($focus, equals: .issue)
        }
        if suspended || (status.summary == nil && status.checking) {
          ProgressView("Checking status…")
          Button("Cancel") {
            status.forget()
            suspended = false
          }.buttonStyle(.llaSecondary)
        } else if let summary = status.summary {
          details(summary)
        } else {
          connect
        }
      }
      .frame(maxWidth: 480, alignment: .leading)
      .padding(LLA.Metrics.margin)
      .frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.immediately)
    .background(LLA.Color.bg)
    .tint(LLA.Color.accent)
    .concealStatus(unless: visible)
    .sheet(
      item: $scan,
      onDismiss: {
        if entry.rejectedScan { focus = .issue }
        if entry.valid { focus = .submit }
      }
    ) { attempt in
      QRScannerView(deniedMessage: "Allow camera access in Settings, or cancel and enter the phone code.") {
        guard attempt.id == scan?.id, unlocked, !suspended else { return }
        entry.acceptScan($0)
      }
      .safeAreaInset(edge: .bottom) {
        Text("Point the camera at the phone code in Project sync on your Mac.")
          .llaBody().padding().frame(maxWidth: .infinity).background(LLA.Color.bg)
      }
      .concealStatus(unless: visible)
    }
    .onReceive(
      NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
    ) { _ in
      unlocked = false
      clearDraft()
      status.forget()
    }
    .onReceive(
      NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
    ) { _ in
      unlocked = true
    }
    .onChange(of: phase, initial: true) { _, phase in
      if phase == .active {
        unlocked = UIApplication.shared.isProtectedDataAvailable
        if !unlocked {
          clearDraft()
          status.forget()
        }
      }
      if phase == .background {
        clearDraft()
        if status.checking { status.forget() }
        suspended = status.summary != nil
      }
      status.expire()
    }
    // Do not reveal a cached result on foreground before checking for revocation or expiry.
    .task(id: suspended && visible) {
      guard suspended && visible else { return }
      await status.refresh()
      if !Task.isCancelled { suspended = false }
    }
    .onChange(of: status.checking || suspended) { _, busy in
      guard !busy, visible else { return }
      focus = warning != nil ? .issue : status.summary != nil ? .state : .scan
    }
    .onChange(of: status.issue) { _, issue in
      if issue != nil && visible && !suspended { focus = .issue }
    }
    .onChange(of: entry.invalidEntry) { _, invalid in
      if invalid && visible { focus = .issue }
    }
    .task(id: entry.hasInput) {
      guard entry.hasInput else { return }
      try? await Task.sleep(for: .seconds(900))
      if !Task.isCancelled { entry.clear() }
    }
  }

  private func clearDraft() {
    scan = nil
    entry.clear()
    focus = nil
  }

  @ViewBuilder private var connect: some View {
    LLASectionHead(
      "Check a private preview",
      intro:
        "On your Mac, open Project sync, choose Show phone code and select Create code. You have 15 minutes.")
    VStack(alignment: .leading, spacing: LLA.Space.xs) {
      Text("Check that this service matches your Mac.").llaBody()
      Text(verbatim: origin).font(LLAFont.codeSmall)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("status.origin")
      Text("Read-only access to one project.").llaSmallMuted()
    }
    if QRScannerView.isAvailable {
      Button("Scan QR code") {
        status.forget()
        entry.clear()
        scan = Scan()
      }.buttonStyle(.llaSecondary)
        .accessibilityIdentifier("status.scan")
        .accessibilityFocused($focus, equals: .scan)
    }
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      Text("Phone code").llaBody().accessibilityHidden(true)
      PhoneCodeField(entry: entry, scan: entry.pendingScan)
        .padding(.horizontal, 10)
        .frame(minHeight: LLA.Metrics.control)
        .background(LLA.Color.surface, in: RoundedRectangle(cornerRadius: LLA.Radius.input))
      Text(
        entry.valid
          ? "Phone code entered."
          : "For manual entry, reveal the 47-character code on your Mac. It starts with b4s_."
      )
      .llaSmallMuted()
    }
    .onChange(of: entry.hasInput) { _, hasInput in
      if hasInput { status.forget() }
    }
    Button("View status") {
      Task {
        guard entry.valid, unlocked, !suspended, UIApplication.shared.applicationState == .active else {
          return
        }
        await status.open { entry.take() }
      }
    }
    .buttonStyle(.llaPrimary)
    .disabled(!entry.valid)
    .accessibilityIdentifier("status.open")
    .accessibilityHint("Checks one project on the displayed service.")
    .accessibilityFocused($focus, equals: .submit)
  }

  @ViewBuilder private func details(_ summary: PhonePreviewStatus.Summary) -> some View {
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      Text("Private preview").llaSmallMuted()
      Text(title(summary.previewState)).llaDisplay().accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("status.state")
        .accessibilityLabel("\(title(summary.previewState)), generation \(summary.generation)")
        .accessibilityFocused($focus, equals: .state)
      TimelineView(.periodic(from: .now, by: 5)) { context in
        if let seconds = status.observationAge(at: context.date) {
          Text(age(seconds)).llaMuted().accessibilityIdentifier("status.age")
        }
      }
    }
    LLACard(fill: .surface) {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        VStack(alignment: .leading, spacing: LLA.Space.xs) {
          Text("Project").llaSmallMuted()
          Text(verbatim: summary.projectId.uuidString.lowercased()).font(LLAFont.codeSmall)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("status.project")
        Hairline()
        LLAFacts {
          LLAFact("Generation") { Text(String(summary.generation)) }
          LLAFact("Checked") { Text(summary.observedAt.formatted(date: .abbreviated, time: .standard)) }
          LLAFact("Access ends") { Text(summary.expiresAt.formatted(date: .abbreviated, time: .standard)) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("status.facts")
      }
      .llaBody()
    }
    Text(
      "Read-only. Refresh to check this generation’s preview job. An earlier preview may still be serving."
    )
    .llaSmallMuted()
    Button(status.checking ? "Checking…" : "Refresh") {
      Task {
        guard unlocked, !suspended, UIApplication.shared.applicationState == .active else { return }
        await status.refresh()
      }
    }
    .buttonStyle(.llaPrimary)
    .disabled(status.checking)
    .accessibilityIdentifier("status.refresh")
    Button("Forget code") {
      status.forget()
      focus = .scan
    }.buttonStyle(.llaLink)
      .accessibilityIdentifier("status.forget")
      .accessibilityHint("Clears this phone’s code and last status.")
  }

  private func age(_ seconds: Int) -> String {
    if seconds < 10 { return "Checked just now" }
    if seconds < 60 { return "Checked \(seconds) seconds ago" }
    let minutes = seconds / 60
    let elapsed = minutes == 1 ? "1 minute" : "\(minutes) minutes"
    return "Checked \(elapsed) ago. Refresh for an update."
  }

  private func title(_ state: PhonePreviewStatus.Summary.State) -> String {
    switch state {
    case .disabled: "No preview requested"
    case .queued: "Queued"
    case .building: "Building"
    case .submitting: "Submitting"
    case .unconfirmed: "Awaiting confirmation"
    case .failed: "Preview failed"
    case .ready: "Preview ready"
    case .superseded: "Superseded"
    case .removing: "Removing preview"
    case .removed: "Preview removed"
    }
  }

  private func message(_ issue: PhonePreviewStatus.Issue) -> String {
    switch issue {
    case .invalidCode: "Use the phone code for this project."
    case .expired: "Access ended. The code expired or was revoked. Get a new code on your Mac."
    case .unavailable:
      status.summary == nil
        ? "Couldn’t reach the service. Check your connection and enter the code again."
        : "Refresh failed. Showing the last known status. Check your connection and try again."
    case .invalidResponse: "Couldn’t verify this status. Check your device clock and beta service."
    }
  }
}

private extension View {
  /// The scanner is presented in its own layer, above the cover on the underlying view.
  func concealStatus(unless visible: Bool) -> some View {
    privacySensitive()
      .accessibilityHidden(!visible)
      .allowsHitTesting(visible)
      .overlay { if !visible { LLA.Color.bg.ignoresSafeArea() } }
  }
}

/// SwiftUI may create multiple native controls while measuring the same field. Only the
/// control receiving edits owns a manual draft. A scan gets its own short-lived opaque grant.
@MainActor
@Observable
private final class PhoneCodeEntry {
  @ObservationIgnored private weak var editingField: UITextField?
  private(set) var pendingScan: HostedCodeReference?
  private(set) var hasInput = false
  private(set) var valid = false
  private(set) var rejectedScan = false
  private(set) var invalidEntry = false

  func edited(_ field: UITextField, finished: Bool) {
    editingField = field
    pendingScan?.erase()
    pendingScan = nil
    rejectedScan = false
    hasInput = field.hasText
    valid = HostedPhoneCode.accepts(field.text ?? "")
    invalidEntry = finished && hasInput && !valid
  }

  func acceptScan(_ value: String) {
    clear()
    guard HostedPhoneCode.accepts(value) else {
      rejectedScan = true
      return
    }
    pendingScan = HostedCodeReference(value, expiresAt: Date.now.addingTimeInterval(900))
    hasInput = true
    valid = true
  }

  func clear() {
    editingField?.resignFirstResponder()
    editingField?.text = nil
    editingField = nil
    pendingScan?.erase()
    pendingScan = nil
    hasInput = false
    valid = false
    rejectedScan = false
    invalidEntry = false
  }

  func take() -> String {
    defer { clear() }
    if let pendingScan { return pendingScan.consume() ?? "" }
    return editingField?.text ?? ""
  }
}

private struct PhoneCodeField: UIViewRepresentable {
  let entry: PhoneCodeEntry
  let scan: HostedCodeReference?

  func makeUIView(context: Context) -> UITextField {
    let field = UITextField()
    field.isSecureTextEntry = true
    field.clearButtonMode = .whileEditing
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.textContentType = .oneTimeCode
    field.keyboardType = .asciiCapable
    field.returnKeyType = .done
    field.adjustsFontForContentSizeCategory = true
    field.font = .preferredFont(forTextStyle: .body)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.placeholder = "Enter code"
    field.accessibilityLabel = "Phone code"
    field.accessibilityHint = "Enter the full code from Project sync on your Mac."
    field.accessibilityIdentifier = "status.code"
    field.addAction(
      UIAction { [weak entry, weak field] _ in
        if let field { entry?.edited(field, finished: false) }
      }, for: .editingChanged)
    field.addAction(
      UIAction { [weak entry, weak field] _ in
        if let field { entry?.edited(field, finished: true) }
      }, for: .editingDidEnd)
    field.addAction(
      UIAction { [weak field] _ in field?.resignFirstResponder() }, for: .editingDidEndOnExit)
    return field
  }

  func updateUIView(_ field: UITextField, context: Context) {
    if let scan {
      field.text = scan.read()
    } else if !entry.hasInput {
      field.text = nil
    }
  }

  static func dismantleUIView(_ field: UITextField, coordinator: ()) {
    field.text = nil
  }
}
