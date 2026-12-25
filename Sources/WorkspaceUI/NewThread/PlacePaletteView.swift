import SwiftUI
import WorkspaceProtocol

#if os(iOS)
  /// Where a new thread starts, on the phone: the palette's list as a sheet, without "Choose folder…"
  /// (the phone cannot browse the Mac), then "No folder".
  struct PlaceSheet: View {
    let draft: NewThreadDraft
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let rows = PlacePalette.rows(draft.environments, place: draft.palettePlace)
      NavigationStack {
        List {
          if !rows.isEmpty {
            Section {
              ForEach(rows) { row in
                choice(row.title, checked: row.checked, indented: row.indented) {
                  draft.choose(row)
                }
                .accessibilityHint(row.indented ? "In \(row.environmentName)" : "")
                .accessibilityIdentifier("place-row-\(row.id)")
              }
            }
          }
          Section {
            choice("No folder", checked: draft.isNoFolder, indented: false) { draft.selectNoFolder() }
              .accessibilityIdentifier("no-folder")
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, LLA.Metrics.row)
        .background(LLA.Color.bg)
        .navigationTitle("Start in")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
      }
      .presentationDetents([.medium, .large])
      .accessibilityIdentifier("place-sheet")
    }

    private func choice(
      _ title: String, checked: Bool, indented: Bool, action: @escaping () -> Void
    ) -> some View {
      Button {
        action()
        dismiss()
      } label: {
        HStack(spacing: LLA.Space.s) {
          Text(title).font(LLAFont.row).foregroundStyle(LLA.Color.ink)
            // At the accessibility sizes a long name wraps instead of being cut to one line.
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
          Spacer(minLength: LLA.Space.s)
          if checked {
            Image(systemName: "checkmark").foregroundStyle(LLA.Color.ink).accessibilityHidden(true)
          }
        }
        .padding(.leading, indented ? LLA.Space.l : 0)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(checked ? .isSelected : [])
    }
  }
#endif
