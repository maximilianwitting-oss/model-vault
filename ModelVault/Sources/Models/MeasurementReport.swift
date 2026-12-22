import Foundation

struct MeasurementReport: Codable, Equatable, Identifiable {
    struct Reading: Codable, Equatable, Identifiable {
        enum Unit: String, Codable {
            case millimeters, degrees
        }

        let id: Int
        let value: Double
        let unit: Unit
        let estimated: Bool

        var title: String { "\(unit == .degrees ? "Winkel" : "Strecke") \(id)" }

        var formattedValue: String {
            let number = value.formatted(.number.precision(.fractionLength(0...2)))
            return (estimated ? "≈ " : "") + number + (unit == .degrees ? "°" : " mm")
        }
    }

    let id: UUID
    let createdAt: Date
    let modelModifiedAt: Date
    let readings: [Reading]

    func text(modelName: String) -> String {
        ([modelName, createdAt.formatted(date: .abbreviated, time: .shortened)] +
         readings.map { "\($0.title): \($0.formattedValue)" }).joined(separator: "\n")
    }

    /// German spreadsheet conventions: semicolon separator, decimal comma and UTF-8 BOM.
    func csvData(modelName: String) -> Data {
        let firstVisible = modelName.trimmingCharacters(in: .whitespacesAndNewlines).first
        let safeName = firstVisible.map { "=+-@".contains($0) } == true ? "'" + modelName : modelName
        let decimal = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "de_DE"))
            .grouping(.never)
            .precision(.fractionLength(0...8))
        let timestamp = createdAt.ISO8601Format()
        let header = ["Modell", "Erfasst (UTC)", "Messung", "Typ", "Wert", "Einheit", "Geschätzt"]
        let rows = readings.map { reading in
            let angle = reading.unit == .degrees
            return [safeName, timestamp, String(reading.id), angle ? "Winkel" : "Strecke",
                    reading.value.formatted(decimal), angle ? "Grad" : "mm", reading.estimated ? "Ja" : "Nein"]
        }
        let csv = ([header] + rows).map { row in
            row.map { field in
                "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: ";")
        }.joined(separator: "\r\n")
        return Data(("\u{FEFF}" + csv + "\r\n").utf8)
    }

    func writeCSV(modelName: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Messbericht-" + id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("ModelVault-Messbericht.csv")
        try csvData(modelName: modelName).write(to: url, options: .atomic)
        return url
    }

}
