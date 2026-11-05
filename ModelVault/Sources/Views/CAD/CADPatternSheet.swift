import SwiftUI

/// Fusion 360's rectangular/circular pattern for the selected shape — screw holes in a row,
/// spokes around a hub — instead of duplicating and positioning each copy by hand.
struct CADPatternSheet: View {
    enum Kind: String, CaseIterable, Identifiable {
        case linear, circular
        var id: String { rawValue }
    }

    let document: CADDocument
    let shape: CADShape
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind = .linear
    @State private var count = 4
    @State private var axis: CADAxis = .x
    @State private var spacing: Double
    @State private var angle: Double = 360

    init(document: CADDocument, shape: CADShape) {
        self.document = document
        self.shape = shape
        // Default spacing: the shape's own width plus a 5 mm gap, so copies never overlap.
        _spacing = State(initialValue: Double((shape.worldBoundingBox().max.x - shape.worldBoundingBox().min.x) + 5).rounded())
    }

    private var axisExtent: Float {
        let box = shape.worldBoundingBox()
        let size = box.max - box.min
        return switch axis {
        case .x: size.x
        case .y: size.y
        case .z: size.z
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Art", selection: $kind) {
                        Text("Linear").tag(Kind.linear)
                        Text("Kreisförmig").tag(Kind.circular)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    Stepper("Anzahl: \(count)", value: $count, in: 2...50)
                        .accessibilityIdentifier("patternCountStepper")
                    if kind == .linear {
                        Picker("Richtung", selection: $axis) {
                            Text("X (Breite)").tag(CADAxis.x)
                            Text("Z (Tiefe)").tag(CADAxis.z)
                            Text("Y (Höhe)").tag(CADAxis.y)
                        }
                        LabeledContent("Abstand") {
                            HStack(spacing: 4) {
                                TextField("Abstand", value: $spacing, format: .number.precision(.fractionLength(0...1)))
                                    .keyboardType(.numbersAndPunctuation)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: 90)
                                Text("mm").foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        LabeledContent("Winkel") {
                            HStack(spacing: 4) {
                                TextField("Winkel", value: $angle, format: .number.precision(.fractionLength(0)))
                                    .keyboardType(.numbersAndPunctuation)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: 90)
                                Text("°").foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text(summary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(VaultBackground())
            .navigationTitle("Muster")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Erstellen", action: create)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("patternCreate")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var summary: String {
        switch kind {
        case .linear:
            let total = Float(spacing) * Float(count - 1) + axisExtent
            let gap = Float(spacing) - axisExtent
            var text = "\(count) Formen, insgesamt \(total.formatted(.number.precision(.fractionLength(0...1)))) mm lang."
            if gap < 0 { text += " Die Formen überlappen sich." }
            return text
        case .circular:
            return "\(count) Formen im Kreis um den Nullpunkt der Arbeitsebene, verteilt auf \(Int(angle))°. Liegt die Form im Nullpunkt, drehen sich die Kopien nur – schiebe sie vorher nach außen."
        }
    }

    private func create() {
        switch kind {
        case .linear:
            document.linearPatternSelected(count: count, axis: axis, spacing: Float(spacing))
        case .circular:
            document.circularPatternSelected(count: count, totalAngle: Float(min(max(angle, 1), 360)), center: SIMD3(0, shape.position.y, 0))
        }
        dismiss()
    }
}

/// Shown instead of the inspector while two or more shapes are selected — Tinkercad's
/// Align and Group tools.
struct CADMultiSelectBar: View {
    let document: CADDocument

    private var distanceText: String? {
        guard document.multiSelectedIDs.count == 2 else { return nil }
        let picked = document.shapes.filter { document.multiSelectedIDs.contains($0.id) }
        guard picked.count == 2 else { return nil }
        let a = picked[0].worldBoundingBox(), b = picked[1].worldBoundingBox()
        func gap(_ i: Int) -> String {
            max(a.min[i] - b.max[i], b.min[i] - a.max[i], 0).formatted(.number.precision(.fractionLength(1)))
        }
        return "Abstand X \(gap(0)) · Y \(gap(1)) · Z \(gap(2)) mm"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("\(document.multiSelectedIDs.count) Formen", systemImage: "checklist")
                    .font(.headline)
                Spacer()
                Button("Fertig") { document.clearMultiSelect() }
                    .buttonStyle(.glass)
            }
            if let distanceText {
                Text(distanceText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Menu {
                        alignSection(.x, [("Links", .min), ("Mitte", .center), ("Rechts", .max)])
                        alignSection(.y, [("Unten", .min), ("Mitte", .center), ("Oben", .max)])
                        alignSection(.z, [("Vorne", .min), ("Mitte", .center), ("Hinten", .max)])
                    } label: {
                        Label("Ausrichten", systemImage: "align.horizontal.center")
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("alignMenu")
                    Button(role: .destructive) {
                        document.deleteMultiSelected()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Auswahl löschen")
                    Spacer(minLength: 0)
                    Button {
                        document.groupSelected()
                    } label: {
                        Label("Gruppieren", systemImage: "square.on.square")
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut("g", modifiers: .command)
                }
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            }
            Text("Ausrichten legt die Formen an einer Kante oder Mitte an. Gruppieren verschmilzt sie zu einer Form, Löcher schneiden dabei aus.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func alignSection(_ axis: CADAxis, _ options: [(String, CADAlignEdge)]) -> some View {
        Section("Achse \(axis.label)") {
            ForEach(options, id: \.0) { option in
                Button(option.0) { document.alignSelected(axis: axis, edge: option.1) }
            }
        }
    }
}
