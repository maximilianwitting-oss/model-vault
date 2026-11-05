import SwiftUI

/// Every shape in the design (Blender's outliner, Fusion's browser): select, rename, hide,
/// lock and delete — the only way to reach shapes buried inside or behind others.
struct CADOutlinerView: View {
    let document: CADDocument
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: CADShape?

    var body: some View {
        NavigationStack {
            List {
                if document.shapes.isEmpty {
                    ContentUnavailableView("Noch keine Formen", systemImage: "cube.transparent",
                                           description: Text("Füge über die Formen-Leiste die erste Form hinzu."))
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(document.shapes.reversed()) { shape in
                            row(shape)
                        }
                    } footer: {
                        Text("Ausgeblendete Formen werden nicht gespeichert. Gesperrte Formen lassen sich auswählen, aber nicht verschieben.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
            .navigationTitle("Objekte (\(document.shapes.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            document.selectAllForMultiSelect()
                            dismiss()
                        } label: {
                            Label("Alle auswählen", systemImage: "checklist")
                        }
                        .disabled(document.visibleShapes.count < 2)
                        Button {
                            document.showAll()
                        } label: {
                            Label("Alle einblenden", systemImage: "eye")
                        }
                        .disabled(document.hiddenShapeCount == 0)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Weitere Aktionen")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $renaming) { shape in
                TextPromptSheet(title: "Form umbenennen", initialText: shape.name) { name in
                    document.rename(shape.id, to: name)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ shape: CADShape) -> some View {
        let isSelected = document.selectedShapeID == shape.id || document.multiSelectedIDs.contains(shape.id)
        return HStack(spacing: 12) {
            Button {
                document.select(shape.id)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: shape.kind.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            (shape.role == .hole ? Color(.systemGray2) : Color(shape.color)).gradient,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(shape.name)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                        Text(subtitle(for: shape))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(shape.isHidden)

            Button {
                document.toggleLocked(shape.id)
            } label: {
                Image(systemName: shape.isLocked ? "lock.fill" : "lock.open")
                    .foregroundStyle(shape.isLocked ? Color.orange : Color.secondary)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shape.isLocked ? "Entsperren" : "Sperren")

            Button {
                document.toggleHidden(shape.id)
            } label: {
                Image(systemName: shape.isHidden ? "eye.slash" : "eye")
                    .foregroundStyle(shape.isHidden ? Color.secondary : Color.accentColor)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shape.isHidden ? "Einblenden" : "Ausblenden")
        }
        .opacity(shape.isHidden ? 0.5 : 1)
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.15) : nil)
        .swipeActions {
            Button(role: .destructive) {
                document.delete(shape.id)
            } label: {
                Label("Löschen", systemImage: "trash")
            }
            Button {
                renaming = shape
            } label: {
                Label("Umbenennen", systemImage: "pencil")
            }
            .tint(.indigo)
        }
        .accessibilityIdentifier("outlinerRow.\(shape.name)")
    }

    private func subtitle(for shape: CADShape) -> String {
        let size = shape.worldSize
        let dims = [size.x, size.z, size.y].map { $0.formatted(.number.precision(.fractionLength(0...1))) }.joined(separator: " × ")
        var parts = ["\(dims) mm"]
        if shape.role == .hole { parts.append("Loch") }
        if shape.groupedChildren != nil { parts.append("Gruppe") }
        return parts.joined(separator: " · ")
    }
}

/// The design timeline (Fusion 360's history bar): every step with a name, tap to jump back
/// or forward. Undone steps stay listed, grayed out, until a new change replaces them.
struct CADHistoryView: View {
    let document: CADDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        step(label: "Start", systemImage: "flag", doneCount: 0)
                        ForEach(Array(document.undoStack.enumerated()), id: \.element.id) { index, entry in
                            step(label: entry.label, systemImage: entry.systemImage, doneCount: index + 1)
                        }
                        ForEach(Array(document.redoStack.reversed().enumerated()), id: \.element.id) { index, entry in
                            step(label: entry.label, systemImage: entry.systemImage, doneCount: document.undoStack.count + index + 1)
                        }
                    } footer: {
                        Text("Tippe auf einen Schritt, um zu diesem Stand zurückzuspringen. Rückgängig gemachte Schritte bleiben grau sichtbar, bis du etwas Neues änderst.")
                    }
                }
                .onAppear { proxy.scrollTo(document.undoStack.count, anchor: .center) }
            }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
            .navigationTitle("Verlauf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func step(label: String, systemImage: String, doneCount: Int) -> some View {
        let current = document.undoStack.count
        let isCurrent = doneCount == current
        let isUndone = doneCount > current
        return Button {
            withAnimation(.snappy) { document.jumpToHistory(doneCount: doneCount) }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(isCurrent ? Color.accentColor : (isUndone ? Color(.systemGray5) : Color.accentColor.opacity(0.18)))
                        .frame(width: 30, height: 30)
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isCurrent ? Color.white : (isUndone ? Color.secondary : Color.accentColor))
                }
                Text(label)
                    .foregroundStyle(isUndone ? .secondary : .primary)
                    .strikethrough(isUndone, color: .secondary)
                Spacer()
                if isCurrent {
                    Text("Aktuell")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(doneCount)
        .accessibilityIdentifier("historyStep.\(doneCount)")
    }
}
