/// Every system symbol the app draws, named for what it means. A view asks for a glyph in a role
/// (`GlyphImage`); a menu, a bar item or a swipe action, which the system draws, takes `symbol` alone.
///
/// The cases that end in where they are used are second drawings of a meaning that has a case already.
public nonisolated enum Glyph: String, CaseIterable, Sendable {
  // MARK: The window and its lists

  case viewOptions, viewOptionsFiltered, viewOptionsPhone
  case leftPanel, rightPanel
  case search, clearField
  case newThread, newThreadSidebar
  case editEnvironment, editEnvironmentPhone
  case more, back, close

  // MARK: A thread

  case openThread, rename, pin, unpin, archive, unarchive, delete, hideCard
  case markUnread, markUnreadCommand
  case closeTab, closeOtherTabs, openElsewhere, openElsewhereProfile

  // MARK: A message and its turn

  case add, addFolderPhone
  case send, choose
  case stop, stopTurnCommand, abandonTurn, checkAgain
  case question, showQuestion, hideQuestion, optionChosen, optionNotChosen
  case taskDone, taskNotDone

  // MARK: Background tasks and servers

  case backgroundTasks, backgroundTasksAccessory
  case play, copy

  // MARK: Commands and choices

  case commands, runtimeCommand, unknownCommand, useAsMessage, importSession
  case folder, folderChosen, chooseFolder, model, permission
  case disclosureClosed, disclosureOpen, crumb, opensMenu, opensProfileMenu, tick

  // MARK: Settings and the account

  case settings, account, connections, servers, remoteAccess, diagnostics
  case person, logOut, appleAccount, passkey, scan
  case agentProtocol, info, warning

  // MARK: Keys

  case keyCommand, keyShift, keyOption, keyControl, keyTab, keyReturn

  /// The SF Symbol's name.
  public var symbol: String {
    switch self {
    case .viewOptions: "line.3.horizontal.decrease"
    case .viewOptionsFiltered: "line.3.horizontal.decrease.circle.fill"
    case .viewOptionsPhone: "line.3.horizontal.decrease.circle"
    case .leftPanel: "sidebar.leading"
    case .rightPanel: "sidebar.trailing"
    case .search: "magnifyingglass"
    case .clearField: "xmark.circle.fill"
    case .newThread: "square.and.pencil"
    case .newThreadSidebar: "plus"
    case .editEnvironment: "slider.horizontal.3"
    case .editEnvironmentPhone: "pencil"
    case .more: "ellipsis"
    case .back: "chevron.backward"
    case .close: "xmark"

    case .openThread: "arrow.right"
    case .rename: "pencil"
    case .pin: "pin"
    case .unpin: "pin.slash"
    case .archive: "archivebox"
    case .unarchive: "tray.and.arrow.up"
    case .delete: "trash"
    case .hideCard: "eye.slash"
    case .markUnread: "circle.fill"
    case .markUnreadCommand: "circle"
    case .closeTab: "xmark.square"
    case .closeOtherTabs: "square.on.square"
    case .openElsewhere: "arrow.up.forward.square"
    case .openElsewhereProfile: "arrow.up.right.square"

    case .add: "plus"
    case .addFolderPhone: "plus.circle"
    case .send: "arrow.up"
    case .choose: "return"
    case .stop: "stop.fill"
    case .stopTurnCommand: "stop"
    case .abandonTurn: "xmark.circle"
    case .checkAgain: "arrow.clockwise"
    case .question: "questionmark.circle.fill"
    case .showQuestion: "chevron.up"
    case .hideQuestion: "chevron.down"
    case .optionChosen: "largecircle.fill.circle"
    case .optionNotChosen: "circle"
    case .taskDone: "checkmark.square"
    case .taskNotDone: "square"

    case .backgroundTasks: "play.circle"
    case .backgroundTasksAccessory: "play.fill"
    case .play: "play.fill"
    case .copy: "doc.on.doc"

    case .commands: "slash.circle"
    case .runtimeCommand: "terminal"
    case .unknownCommand: "questionmark"
    case .useAsMessage: "text.bubble"
    case .importSession: "square.and.arrow.down"
    case .folder: "folder"
    case .folderChosen: "folder.fill"
    case .chooseFolder: "folder.badge.plus"
    case .model: "cube"
    case .permission: "shield"
    case .disclosureClosed: "chevron.right"
    case .disclosureOpen: "chevron.down"
    case .crumb: "chevron.right"
    case .opensMenu: "chevron.down"
    case .opensProfileMenu: "chevron.up.chevron.down"
    case .tick: "checkmark"

    case .settings: "gearshape"
    case .account: "person.crop.circle"
    case .connections: "link"
    case .servers: "server.rack"
    case .remoteAccess: "iphone"
    case .diagnostics: "waveform.path.ecg"
    case .person: "person.fill"
    case .logOut: "rectangle.portrait.and.arrow.right"
    case .appleAccount: "apple.logo"
    case .passkey: "person.badge.key"
    case .scan: "viewfinder"
    case .agentProtocol: "network"
    case .info: "info.circle"
    case .warning: "exclamationmark.triangle"

    case .keyCommand: "command"
    case .keyShift: "shift"
    case .keyOption: "option"
    case .keyControl: "control"
    case .keyTab: "arrow.right.to.line.compact"
    case .keyReturn: "return"
    }
  }
}
