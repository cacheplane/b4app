import AppKit
import WorkspaceUI

/// TEMPORARY (the stall meter's control, in Debug), for `StallControlSmokeTests`. From its sixth press on
/// F13 holds the main thread for 100 ms, inside the press; the first five are what a press costs by itself.
/// F16 writes what the meter has stored beside the fixture's other files. Not F14, which macOS can take
/// for the screen's brightness.
enum StallControl {
  private static var monitor: Any?
  private static var presses = 0
  private static var held = 0
  private static var writes = 0

  static func startIfAsked(_ model: WorkspaceModel) {
    let environment = ProcessInfo.processInfo.environment
    guard environment["SMOKE_STALL_CONTROL"] == "1", let socket = environment["SMOKE_SOCKET"],
      socket.hasPrefix("/tmp/b4smk-")
    else { return }
    let file = URL(fileURLWithPath: socket).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("stall-control.json")
    model.startStallMeter()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      switch event.keyCode {
      case 105:  // F13
        presses += 1
        if presses > 5 {
          usleep(100_000)
          held += 1
        }
        return nil
      case 106:  // F16
        model.inUse.flush()
        writes += 1
        let counts = #"{"presses":\#(presses),"held":\#(held),"writes":\#(writes),"report":"#
        let report = model.preferences.data(forKey: "inUse") ?? Data("null".utf8)
        try? (Data(counts.utf8) + report + Data("}".utf8)).write(to: file, options: .atomic)
        return nil
      default:
        return event
      }
    }
  }
}
