import Foundation

/// Converte as linhas de texto devolvidas pelo ELM327 em mensagens OBD (bytes).
///
/// Pressupõe cabeçalhos desligados (ATH0). Aceita respostas com ou sem espaços,
/// várias linhas (várias mensagens ou várias ECUs) e o formato multi-frame do CAN:
///
///     014
///     0: 49 02 01 39 42 47
///     1: 53 55 31 39 46 30 45
///     2: 42 31 32 33 34 35 36
public enum ELMResponseParser {

    public static func messages(from lines: [String]) throws -> [[UInt8]] {
        let cleaned = lines.map { ELM327Client.compact($0) }.filter { !$0.isEmpty }
        var result: [[UInt8]] = []
        var firstError: OBDError?
        var index = 0

        while index < cleaned.count {
            let line = cleaned[index]
            if isInformational(line) {
                index += 1
                continue
            }
            if let error = adapterError(in: line) {
                if firstError == nil { firstError = error }
                index += 1
                continue
            }
            if line.count == 3, let total = Int(line, radix: 16), total > 0,
               index + 1 < cleaned.count, cleaned[index + 1].contains(":") {
                var bytes: [UInt8] = []
                index += 1
                while index < cleaned.count, let colon = cleaned[index].firstIndex(of: ":") {
                    let hex = String(cleaned[index][cleaned[index].index(after: colon)...])
                    if let part = hexBytes(hex) { bytes += part }
                    index += 1
                }
                if bytes.count >= total {
                    result.append(Array(bytes.prefix(total)))
                }
                continue
            }
            if let bytes = hexBytes(line), !bytes.isEmpty {
                result.append(bytes)
            }
            index += 1
        }

        if !result.isEmpty { return result }
        if let firstError { throw firstError }
        throw OBDError.invalidResponse(lines.joined(separator: " | "))
    }

    static func isInformational(_ line: String) -> Bool {
        line.hasPrefix("SEARCHING") || (line.hasPrefix("BUSINIT") && line.hasSuffix("OK"))
    }

    static func adapterError(in line: String) -> OBDError? {
        if line == "NODATA" { return .noData }
        if line.contains("UNABLETOCONNECT") { return .unableToConnect }
        if line.hasPrefix("BUSINIT") && line.contains("ERROR") { return .unableToConnect }
        if line == "?" { return .unknownCommand }
        let markers = ["ERROR", "ERR", "BUSBUSY", "BUFFERFULL", "STOPPED", "ACTALERT", "LVRESET", "LPALERT"]
        if markers.contains(where: { line.contains($0) }) { return .adapterError(line) }
        return nil
    }

    static func hexBytes(_ text: String) -> [UInt8]? {
        guard text.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16), text[index] != "+", text[index] != "-" else {
                return nil
            }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}
