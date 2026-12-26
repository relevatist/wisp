import Foundation

public struct SRVRecord: Sendable, Equatable {
    public let priority: UInt16
    public let weight: UInt16
    public let port: UInt16
    public let target: String

    public init(priority: UInt16, weight: UInt16, port: UInt16, target: String) {
        self.priority = priority
        self.weight = weight
        self.port = port
        self.target = target
    }
}

public struct MXRecord: Sendable, Equatable {
    public let preference: UInt16
    public let exchange: String

    public init(preference: UInt16, exchange: String) {
        self.preference = preference
        self.exchange = exchange
    }
}

/// Parses wire-format DNS SRV and MX RDATA and applies RFC 6186 / MX selection order.
public enum DNSRecordParser {
    private static let maxCompressionJumps = 16
    private static let maxDomainNameLength = 255

    public static func parseSRV(rdata: Data) -> SRVRecord? {
        guard rdata.count >= 7 else { return nil }
        let start = rdata.startIndex
        let priority = readUInt16(in: rdata, at: start)
        let weight = readUInt16(in: rdata, at: start + 2)
        let port = readUInt16(in: rdata, at: start + 4)

        guard let parsed = parseDomainName(in: rdata, at: start + 6),
              parsed.nextOffset == rdata.endIndex else {
            return nil
        }

        return SRVRecord(priority: priority, weight: weight, port: port, target: parsed.name)
    }

    public static func parseMX(rdata: Data) -> MXRecord? {
        guard rdata.count >= 3 else { return nil }
        let start = rdata.startIndex
        let preference = readUInt16(in: rdata, at: start)

        guard let parsed = parseDomainName(in: rdata, at: start + 2),
              parsed.nextOffset == rdata.endIndex else {
            return nil
        }

        return MXRecord(preference: preference, exchange: parsed.name)
    }

    /// Parses a DNS wire-format domain name, supporting RFC 1035 label compression pointers.
    public static func parseDomainName(in data: Data, at startOffset: Int) -> (name: String, nextOffset: Int)? {
        guard startOffset >= data.startIndex, startOffset < data.endIndex else {
            return nil
        }

        var labels: [String] = []
        var totalLength = 0
        var offset = startOffset
        var nextOffsetAfterName: Int?
        var jumps = 0

        while true {
            guard offset >= data.startIndex, offset < data.endIndex else {
                return nil
            }

            let lengthByte = data[offset]

            // Compression pointer (top two bits = 11).
            if (lengthByte & 0xC0) == 0xC0 {
                guard offset + 1 < data.endIndex else {
                    return nil
                }
                jumps += 1
                guard jumps <= maxCompressionJumps else {
                    return nil
                }

                let pointer = Int(lengthByte & 0x3F) << 8 | Int(data[offset + 1])
                let targetOffset = data.startIndex + pointer
                guard targetOffset >= data.startIndex, targetOffset < data.endIndex else {
                    return nil
                }

                if nextOffsetAfterName == nil {
                    nextOffsetAfterName = offset + 2
                }
                offset = targetOffset
                continue
            }

            // Reserved label types (top two bits = 01 or 10).
            if (lengthByte & 0xC0) != 0 {
                return nil
            }

            // Root terminator.
            if lengthByte == 0 {
                if nextOffsetAfterName == nil {
                    nextOffsetAfterName = offset + 1
                }
                break
            }

            let labelLength = Int(lengthByte)
            guard labelLength <= 63, offset + 1 + labelLength <= data.endIndex else {
                return nil
            }

            totalLength += labelLength + 1
            guard totalLength + 1 <= maxDomainNameLength else {
                return nil
            }

            let labelRange = (offset + 1)..<(offset + 1 + labelLength)
            guard let label = String(bytes: data[labelRange], encoding: .ascii),
                  !label.isEmpty,
                  !label.contains(".") else {
                return nil
            }

            labels.append(label.lowercased())
            offset += 1 + labelLength
        }

        guard let finalNextOffset = nextOffsetAfterName else {
            return nil
        }

        let name = labels.isEmpty ? "." : labels.joined(separator: ".")
        return (name, finalNextOffset)
    }

    /// Filters out `.` and blank targets, then sorts by lowest priority and highest weight.
    public static func selectSRV(from records: [SRVRecord]) -> [SRVRecord] {
        records
            .compactMap { record -> SRVRecord? in
                guard let normalized = normalizeTarget(record.target) else { return nil }
                return SRVRecord(
                    priority: record.priority,
                    weight: record.weight,
                    port: record.port,
                    target: normalized
                )
            }
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority < rhs.priority
                }
                return lhs.weight > rhs.weight
            }
    }

    /// Filters out `.` and blank exchanges, then sorts by lowest preference.
    public static func selectMX(from records: [MXRecord]) -> [MXRecord] {
        records
            .compactMap { record -> MXRecord? in
                guard let normalized = normalizeTarget(record.exchange) else { return nil }
                return MXRecord(preference: record.preference, exchange: normalized)
            }
            .sorted { $0.preference < $1.preference }
    }

    private static func normalizeTarget(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.isEmpty || value == "." {
            return nil
        }
        while value.hasSuffix(".") {
            value.removeLast()
        }
        return value.isEmpty ? nil : value
    }

    private static func readUInt16(in data: Data, at index: Int) -> UInt16 {
        UInt16(data[index]) << 8 | UInt16(data[index + 1])
    }
}
