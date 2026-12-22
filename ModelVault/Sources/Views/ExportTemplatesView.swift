import SwiftUI

struct ExportTemplatesView: View {
    @Binding var templates: [ExportTemplate]
    let current: ExportTemplate?
    let onApply: (ExportTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Aktuelle Einstellungen sichern", systemImage: "plus") {
                        name = ""
                        naming = true
                    }
                    .disabled(current == nil)
                    .accessibilityIdentifier("saveExportTemplate")
                }
                Section {
                    if templates.isEmpty {
                        Label("Noch keine Exportvorlagen", systemImage: "slider.horizontal.3")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(templates) { template in
                        Button {
                            onApply(template)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(template.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("\(template.format.displayName) · \(template.sizing.summary)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Text("\(template.orientation.title) · \(template.placement.title)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("applyExportTemplate.\(template.name)")
                        .swipeActions {
                            Button("Entfernen", systemImage: "trash", role: .destructive) {
                                templates.removeAll { $0.id == template.id }
                            }
                        }
                    }
                } footer: {
                    Text("Tippe auf eine Vorlage, um sie auf das aktuelle Modell anzuwenden.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
            .navigationTitle("Exportvorlagen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                        .accessibilityIdentifier("closeExportTemplates")
                }
            }
            .alert("Exportvorlage sichern", isPresented: $naming) {
                TextField("Name", text: $name)
                    .accessibilityIdentifier("exportTemplateName")
                Button("Abbrechen", role: .cancel) {}
                Button("Sichern", action: save)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var template = current, !trimmedName.isEmpty else { return }
        template.id = UUID()
        template.name = trimmedName
        templates.insert(template, at: 0)
    }
}
