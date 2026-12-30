import SwiftUI
import WorkspaceProtocol

/// A new thread's choices as small menus, under its field on the Mac and on the iPhone inside it: the folder on the
/// left, and against the right edge the provider, the model and the permission (the composer small menus design). `ComposerChoices` says
/// the words, and every menu's items are `ComposerPickerMenu`'s. The folder calls `openPlaces`, whose list
/// or sheet the caller shows.
///
/// The Mac has a menu each for the provider and the model. The iPhone, too narrow for four, has one for
/// both, the model behind its provider's logo. For a thread it draws no folder, and its provider is text; no
/// screen asks for that since the Mac's thread has its two choices in the field (`FieldPickers`).
///
/// When room runs out the folder is cut first, down to its floor. Then the Mac's provider drops to its
/// logo and its model is cut; the permission never is. The iPhone's is one line at the standard text sizes: a
/// permission nobody has chosen is its shield first; the model is cut to its floor after the folder, and then the
/// permission is its shield, and then the folder its icon. One that never asks stays in words: there the model is
/// its logo last. Where even that is too wide, and at the accessibility sizes, each choice takes a line, or the three
/// take two where the room is short (`isShort`).
struct ComposerChoicesRow: View {
  enum Style { case mac, phone }

  @Bindable var model: WorkspaceModel
  let source: ComposerPickerMenu.Source
  let style: Style
  let openPlaces: () -> Void
  let onChoice: () -> Void
  /// Not shown, they keep their room, take no presses and are not spoken (a new thread's page at rest).
  let isShown: Bool
  /// Something else needs the room: at the accessibility sizes the iPhone's take two lines, not three.
  let isShort: Bool
  @Environment(\.dynamicTypeSize) private var typeSize

  /// `onChoice` is called after any item is taken in a menu, the current one again included. The Mac puts
  /// the cursor in the field; the iPhone passes none, since that would raise the keyboard.
  init(
    model: WorkspaceModel, _ source: ComposerPickerMenu.Source, style: Style,
    isShown: Bool = true, isShort: Bool = false, openPlaces: @escaping () -> Void = {},
    onChoice: @escaping () -> Void = {}
  ) {
    self.model = model
    self.source = source
    self.style = style
    self.isShown = isShown
    self.isShort = isShort
    self.openPlaces = openPlaces
    self.onChoice = onChoice
  }

  private var choices: ComposerChoices { ComposerChoices.of(source, in: model) }
  /// What the menus list; not private, so a test can take an item with no system menu open.
  var menus: ComposerPickerMenu { ComposerPickerMenu(model: model, source, onChoice: onChoice) }

  var body: some View {
    let choices = choices
    Group {
      switch style {
      case .mac: macLine(choices)
      case .phone: phoneLines(choices)
      }
    }
    .foregroundStyle(LLA.Color.muted)
    // The choices' own inset makes up the rest, so their words start under the field's text and end as
    // far from its right edge. Inside the iPhone's field, the field places them.
    .padding(
      .horizontal,
      style == .mac ? ComposerField<EmptyView>.textLeading - ChoiceLabel.horizontalInset(style) : 0
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("composer-choices")
    .allowsHitTesting(isShown)
    .accessibilityHidden(!isShown)
  }

  // MARK: The Mac's line

  private func macLine(_ choices: ComposerChoices) -> some View {
    ViewThatFits(in: .horizontal) {
      macLine(choices, providerNamed: true)
      macLine(choices, providerNamed: false)
    }
  }

  private func macLine(_ choices: ComposerChoices, providerNamed: Bool) -> some View {
    HStack(spacing: 0) {
      folder(choices)
      Spacer(minLength: 0)
      provider(choices, named: providerNamed).layoutPriority(1)
      // Ahead of the folder, which is at its floor before the model is cut.
      modelMenu(choices).layoutPriority(0.5)
      permission(choices).layoutPriority(2)
    }
  }

  // MARK: The iPhone's lines

  @ViewBuilder private func phoneLines(_ choices: ComposerChoices) -> some View {
    if typeSize.isAccessibilitySize {
      if isShort { phoneTwoLines(choices) } else { phoneStack(choices) }
    } else {
      ViewThatFits(in: .horizontal) {
        if !chosePermission { phoneLine(choices, folderWhole: true) }
        phoneLine(choices, permissionNamed: chosePermission)
        if !neverAsks { phoneLine(choices, permissionNamed: false) }
        phoneLine(choices, folderNamed: false, permissionNamed: neverAsks)
        if neverAsks { phoneLine(choices, folderNamed: false, modelNamed: false) }
        phoneStack(choices)
      }
    }
  }

  private func phoneLine(
    _ choices: ComposerChoices, folderNamed: Bool = true, folderWhole: Bool = false,
    modelNamed: Bool = true, permissionNamed: Bool = true
  ) -> some View {
    HStack(spacing: 0) {
      folder(choices, named: folderNamed, whole: folderWhole)
      Spacer(minLength: 0)
      // Ahead of the folder, which is at its floor before the model is cut.
      GivesWay(floor: folderWhole ? .infinity : ChoiceLabel.phoneModelFloor) {
        runtime(choices, named: modelNamed)
      }
      .layoutPriority(1)
      permission(choices, named: permissionNamed).layoutPriority(2)
    }
  }

  private var chosenPermission: (id: String?, kind: ConnectionKind?) {
    switch source {
    case .draft(let draft): (draft.permission, draft.connection?.kind)
    case .thread(let thread): (thread.permission, model.connection(id: thread.connectionId)?.kind)
    }
  }
  /// With none chosen its words say nothing, so they are the first to go.
  private var chosePermission: Bool { chosenPermission.id != nil }
  /// Whether it lets the runtime do anything without asking: that is always said in words.
  private var neverAsks: Bool {
    let (id, kind) = chosenPermission
    return kind.map { RuntimeOptions.neverAsks(id, kind: $0) } ?? false
  }

  /// One choice a line.
  private func phoneStack(_ choices: ComposerChoices) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      folder(choices)
      runtime(choices)
      permission(choices)
    }
  }

  /// The model beside whichever of the other two is its icon alone.
  private func phoneTwoLines(_ choices: ComposerChoices) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if neverAsks {
        HStack(spacing: 0) {
          folder(choices, named: false)
          runtime(choices)
        }
        permission(choices)
      } else {
        folder(choices)
        HStack(spacing: 0) {
          runtime(choices)
          permission(choices, named: false).layoutPriority(1)
        }
      }
    }
  }

  // MARK: The choices

  @ViewBuilder private func folder(
    _ choices: ComposerChoices, named: Bool = true, whole: Bool = false
  ) -> some View {
    if let folder = choices.folder {
      Button(action: openPlaces) {
        ChoiceLabel(
          icon: .folder, text: folder.text, opens: folder.opens, style: style, iconOnly: !named, cut: .middle,
          floor: named && !whole ? ChoiceLabel.folderFloor(style) : nil)
      }
      .buttonStyle(.plain)
      .modifier(Hover(style: style))
      .accessibilityLabel("Folder")
      .accessibilityValue(folder.spoken)
      .accessibilityIdentifier("picker-place")
      .modifier(ChoiceArrival(isShown: isShown, order: 0))
    }
  }

  private func provider(_ choices: ComposerChoices, named: Bool) -> some View {
    choice(
      opens: choices.provider.opens, title: "Provider", spoken: choices.provider.spoken,
      id: "picker-provider",
      items: { menus.providerItems },
      label: ChoiceLabel(
        icon: choices.providerKind.map(ChoiceLabel.Icon.mark), text: choices.provider.text,
        opens: choices.provider.opens, style: style, iconOnly: !named)
    )
    .help(choices.provider.text)
    .modifier(ChoiceArrival(isShown: isShown, order: 1))
  }

  @ViewBuilder private func modelMenu(_ choices: ComposerChoices) -> some View {
    if let model = choices.model {
      choice(
        opens: model.opens, title: "Model", spoken: model.spoken, id: "picker-model",
        items: { menus.modelItems },
        label: ChoiceLabel(text: model.text, opens: model.opens, style: style)
      )
      .modifier(ChoiceArrival(isShown: isShown, order: 1))
    }
  }

  @ViewBuilder private func permission(_ choices: ComposerChoices, named: Bool = true) -> some View {
    if let permission = choices.permission {
      choice(
        opens: permission.opens, title: "Permissions", spoken: permission.spoken, id: "picker-permission",
        items: { menus.permissionItems },
        label: ChoiceLabel(
          icon: .shield, text: permission.text, opens: permission.opens, style: style, iconOnly: !named)
      )
      .modifier(ChoiceArrival(isShown: isShown, order: 2))
    }
  }

  /// The iPhone's provider and model in one. The provider is drawn as its logo alone, so it is spoken; an
  /// agent, which has no model to choose, is drawn by its name.
  private func runtime(_ choices: ComposerChoices, named: Bool = true) -> some View {
    let opens = menus.hasRuntimeMenu
    let spoken = [choices.provider.spoken, choices.model?.short].compactMap { $0 }.joined(separator: ", ")
    return choice(
      opens: opens, title: menus.runtimeTitle, spoken: spoken, id: "picker-runtime",
      items: { menus.runtimeItems },
      label: ChoiceLabel(
        icon: choices.providerKind.map(ChoiceLabel.Icon.mark),
        text: choices.model?.short ?? choices.provider.text, opens: opens, style: style, iconOnly: !named)
    )
    .modifier(ChoiceArrival(isShown: isShown, order: 1))
  }

  /// A system menu whose face is `label`, or the label alone, read as text, when there is nothing to open.
  @ViewBuilder private func choice<Items: View>(
    opens: Bool, title: String, spoken: String, id: String, @ViewBuilder items: @escaping () -> Items,
    label: ChoiceLabel
  ) -> some View {
    if opens {
      ChoiceMenu(title: title, spoken: spoken, id: id, label: label, items: items)
        .modifier(Hover(style: style))
    } else {
      label
        .accessibilityLabel(title)
        .accessibilityValue(spoken)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier(id)
    }
  }
}

/// The Mac's hover on a choice that opens: ink words on the raised fill, as the picker row draws it.
private struct Hover: ViewModifier {
  let style: ComposerChoicesRow.Style

  func body(content: Content) -> some View {
    switch style {
    case .mac: content.quietPicker()
    case .phone: content
    }
  }
}
