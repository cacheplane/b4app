import CoreGraphics

/// How the Mac thread's field fits its two pickers beside the text on one row: by the field's width and what
/// is chosen alone, never by the draft or by what the thread is doing, so the field keeps its shape as
/// someone types and as work starts and ends.
struct FieldFit: Equatable {
  /// False draws the permission as its shield.
  var permissionInWords = true
  /// Where the model's face is cut; nil draws it whole.
  var modelWidth: CGFloat?
  /// A choice the running turn does not have yet says so in the row.
  var saysNextTurn = false

  struct Input: Equatable {
    /// The field's.
    var width: CGFloat
    /// The faces' natural widths. An agent with nothing to choose has none.
    var model: CGFloat
    var permission: CGFloat
    var shield: CGFloat
    /// What the "next turn" words add to both.
    var nextTurn: CGFloat = 0
    /// The permission never asks, and is always said in words.
    var neverAsks = false
    /// What of the row is neither text nor picker.
    var around: CGFloat
  }

  /// The text's room while the permission is in words.
  static let textRoom: CGFloat = 200
  /// A long model name's width beside a permission that never asks.
  static let modelCut: CGFloat = 96
  /// The least the text is left by a model's name, however long, beside the shield.
  static let textFloor: CGFloat = 120

  static func of(_ input: Input) -> FieldFit {
    // Not laid out yet.
    guard input.width > 0 else { return FieldFit() }
    let room = input.width - input.around
    let words = input.model + input.permission
    if room - words >= textRoom {
      return FieldFit(saysNextTurn: input.nextTurn > 0 && room - words - input.nextTurn >= textRoom)
    }
    if input.neverAsks {
      return FieldFit(modelWidth: input.model > modelCut ? modelCut : nil)
    }
    let most = max(modelCut, room - input.shield - textFloor)
    return FieldFit(permissionInWords: false, modelWidth: input.model > most ? most : nil)
  }
}
