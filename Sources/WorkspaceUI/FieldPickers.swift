#if os(macOS)
  import SwiftUI
  import WorkspaceProtocol

  /// The model and the permission a thread's next turn uses, inside its field beside the round button: each
  /// its own words, arrow and menu, on one row at every width (`FieldFit`). `ComposerChoices` says the words
  /// and `ComposerPickerMenu` lists the items, as on the new-thread screen. An agent with neither draws
  /// nothing.
  struct FieldPickers: View {
    @Bindable var model: WorkspaceModel
    let thread: ConversationThread
    /// The field's, and what of its row is neither text nor picker.
    let fieldWidth: CGFloat
    let around: CGFloat
    /// A turn runs, so a choice made now is for the next one.
    let turnRuns: Bool
    let nextTurn: NextTurn
    /// Called after any item is taken in a menu.
    let onChoice: () -> Void

    @State private var widths = Widths()

    private struct Widths: Equatable {
      var model: CGFloat = 0
      var permission: CGFloat = 0
      var shield: CGFloat = 0
      var nextTurn: CGFloat = 0
    }

    static let nextTurnWords = "next turn"

    var body: some View {
      let choices = ComposerChoices.of(.thread(thread), in: model)
      if let chosenModel = choices.model, let permission = choices.permission {
        let neverAsks = neverAsks
        let fit = FieldFit.of(
          FieldFit.Input(
            width: fieldWidth, model: widths.model, permission: widths.permission, shield: widths.shield,
            nextTurn: widths.nextTurn, neverAsks: neverAsks, around: around))
        let menus = ComposerPickerMenu(model: model, .thread(thread), onChoice: onChoice)
        HStack(spacing: 0) {
          picker(
            "Model", chosenModel, waits: nextTurn.model, id: "picker-model",
            label: modelLabel(chosenModel, waits: fit.saysNextTurn && nextTurn.model)
          ) { menus.modelItems }
          .frame(width: fit.modelWidth)
          .quietPicker(round: true)
          picker(
            "Permissions", permission, waits: nextTurn.permission, id: "picker-permission",
            label: permissionLabel(
              permission, inWords: fit.permissionInWords, waits: fit.saysNextTurn && nextTurn.permission)
          ) { menus.permissionItems }
          .quietPicker(ink: neverAsks, round: true)
        }
        .fixedSize()
        .background { measures(chosenModel, permission) }
      }
    }

    private var neverAsks: Bool {
      model.connection(id: thread.connectionId).map {
        RuntimeOptions.neverAsks(thread.permission, kind: $0.kind)
      } ?? false
    }

    private func picker<Items: View>(
      _ title: String, _ choice: ComposerChoices.Choice, waits: Bool, id: String, label: ChoiceLabel,
      @ViewBuilder items: @escaping () -> Items
    ) -> some View {
      let spoken = waits ? "\(choice.spoken), \(Self.nextTurnWords)" : choice.spoken
      return ChoiceMenu(title: title, spoken: spoken, id: id, label: label) {
        if turnRuns {
          Section("From the next turn") { items() }
        } else {
          items()
        }
      }
      .help("\(title): \(spoken)")
    }

    private func words(_ choice: ComposerChoices.Choice, waits: Bool) -> String {
      waits ? "\(choice.text) \u{00B7} \(Self.nextTurnWords)" : choice.text
    }

    private func modelLabel(_ choice: ComposerChoices.Choice, waits: Bool) -> ChoiceLabel {
      ChoiceLabel(text: words(choice, waits: waits), opens: true, style: .mac, font: LLAFont.small)
    }

    private func permissionLabel(
      _ choice: ComposerChoices.Choice, inWords: Bool, waits: Bool
    ) -> ChoiceLabel {
      ChoiceLabel(
        icon: .shield, text: words(choice, waits: waits), opens: true, style: .mac, iconOnly: !inWords,
        font: LLAFont.small)
    }

    /// Hidden copies of the faces at their natural widths: what fits is decided before anything is cut.
    private func measures(_ model: ComposerChoices.Choice, _ permission: ComposerChoices.Choice) -> some View
    {
      ZStack {
        modelLabel(model, waits: false)
          .fixedSize().onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.model = $0 }
        permissionLabel(permission, inWords: true, waits: false)
          .fixedSize().onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.permission = $0 }
        permissionLabel(permission, inWords: false, waits: false)
          .fixedSize().onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.shield = $0 }
        HStack(spacing: 0) {
          if nextTurn.model { nextTurnMeasure }
          if nextTurn.permission { nextTurnMeasure }
        }
        .fixedSize().onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.nextTurn = $0 }
      }
      .hidden()
      .accessibilityHidden(true)
    }

    private var nextTurnMeasure: some View {
      Text(" \u{00B7} \(Self.nextTurnWords)").font(LLAFont.small).lineLimit(1)
    }
  }
#endif
