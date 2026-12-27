#if os(macOS)
  import Observation
  import SwiftUI
  import UniformTypeIdentifiers
  import WorkspaceClient
  import WorkspaceProtocol

  /// A single presentation of the inspector. Settings tears down its sheets on account switch.
  @MainActor @Observable final class DeploymentReview {
    enum Input {
      case folder, report

      var label: String { self == .folder ? "Package folder" : "JSON report" }
    }

    private var folder: URL?
    private var report: URL?
    private var request: UUID?
    private(set) var result: DeploymentInspection?
    private(set) var failure: String?

    var working: Bool { request != nil }
    var ready: Bool { folder != nil && report != nil && !working }

    func has(_ input: Input) -> Bool {
      input == .folder ? folder != nil : report != nil
    }

    func select(_ input: Input, _ url: URL?) {
      request = nil
      result = nil
      failure = nil
      let selection = url?.isFileURL == true ? url : nil
      switch input {
      case .folder: folder = selection
      case .report: report = selection
      }
      if selection == nil { failure = "Choose a local folder and its JSON report." }
    }

    func reset() {
      request = nil
      result = nil
      failure = nil
      folder = nil
      report = nil
    }

    func inspect(using model: WorkspaceModel) async {
      guard ready, let folder, let report else { return }
      result = nil
      failure = nil
      guard !model.relaysThroughHub, model.link == .ready, let client = model.client else {
        failure = "Reconnect to the Mac coordinator and try again."
        return
      }
      let generation = model.accountGeneration
      let id = UUID()
      request = id
      // Keep any transport diagnostics, including paths, out of the shared settings error line.
      let summary = try? await client.request(
        DeploymentInspect.self, .init(stage: folder.path, report: report.path))
      guard request == id else { return }
      guard !Task.isCancelled, generation == model.accountGeneration, model.client === client else {
        reset()
        return
      }
      request = nil
      guard let summary, summary.verification == "unverified" else {
        failure = "Couldn’t match the package to the report. Check both selections or run b4 pack again."
        return
      }
      result = summary
    }
  }

  struct DeploymentReviewView: View {
    let model: WorkspaceModel
    @State private var review = DeploymentReview()
    @State private var choosingFolder = false
    @State private var choosingReport = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        if let summary = review.result {
          ScrollView {
            DeploymentReviewSummary(summary: summary)
          }
          .scrollBounceBehavior(.basedOnSize)
          .frame(maxHeight: 392)
        } else {
          VStack(alignment: .leading, spacing: LLA.Space.xs) {
            Text("Inspect LangSmith package").font(LLAFont.title)
            Text(
              "Choose the output folder and separate JSON report from b4 pack. Your Mac checks the files without running project code or uploading anything."
            )
            .llaSmallMuted().fixedSize(horizontal: false, vertical: true)
          }
          LLAFormGroup {
            picker(.folder, showing: $choosingFolder)
            picker(.report, showing: $choosingReport)
          }
          if review.working {
            ProgressView("Comparing files…").controlSize(.small)
          } else if let failure = review.failure {
            Text(failure).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        HStack(spacing: LLA.Space.s) {
          if review.result != nil {
            Button("Choose another package") { review.reset() }.buttonStyle(.llaLink)
          }
          Spacer(minLength: 0)
          Button(review.result == nil ? "Cancel" : "Done") { dismiss() }
            .buttonStyle(.llaSecondary).keyboardShortcut(.cancelAction)
          Button(actionTitle) { Task { await review.inspect(using: model) } }
            .buttonStyle(.llaPrimary).keyboardShortcut(.defaultAction)
            .disabled(!review.ready || model.link != .ready)
        }
      }
      .foregroundStyle(LLA.Color.ink)
      .padding(LLA.Space.xl)
      .frame(width: 560)
      .background(LLA.Color.bg)
      .onDisappear { review.reset() }
    }

    private var actionTitle: String {
      if review.result != nil { return "Inspect again" }
      return review.failure == nil ? "Inspect" : "Try again"
    }

    private func picker(_ input: DeploymentReview.Input, showing: Binding<Bool>) -> some View {
      let chosen = review.has(input)
      return LLAFormRow(label: input.label) {
        HStack(spacing: LLA.Space.s) {
          Text(chosen ? "Selected" : "Not selected").llaSmallMuted()
          Spacer()
          Button(chosen ? "Change…" : "Choose…") { showing.wrappedValue = true }
            .buttonStyle(.llaOutline)
            .accessibilityLabel("\(chosen ? "Change" : "Choose") \(input.label)")
            .disabled(review.working)
            .fileImporter(isPresented: showing, allowedContentTypes: [input == .folder ? .folder : .json]) {
              result in
              review.select(input, try? result.get())
            }
        }
      }
    }
  }

  struct DeploymentReviewSummary: View {
    let summary: DeploymentInspection

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        VStack(alignment: .leading, spacing: LLA.Space.xs) {
          Text("LangSmith package").font(LLAFont.title)
          Text("\(summary.fileCount) files match the local report.").font(LLAFont.smallStrong)
          Text("Hosted status is unverified. Nothing was uploaded.").llaSmallMuted()
        }
        LLAFormGroup {
          LLAFormRow(label: "Graphs") {
            VStack(alignment: .leading, spacing: LLA.Space.xs) {
              ForEach(summary.graphs, id: \.self) { graph in
                Text(verbatim: graph)
              }
            }
            .padding(.vertical, LLA.Space.s)
          }
          LLAFormRow(label: "Source hash") { Text(verbatim: summary.treeSha256) }
          LLAFormRow(label: "Stage hash") { Text(verbatim: summary.stageSha256) }
        }
        .font(LLAFont.codeSmall)
        .textSelection(.enabled)
        Text(
          "The source hash covers the captured files. The stage hash also includes generated files. Both use SHA-256."
        )
        .llaSmallMuted()
      }
      .foregroundStyle(LLA.Color.ink)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
#endif
