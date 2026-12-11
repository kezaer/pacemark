import Foundation

/// The portion of an xterm screen used by the Grok probe. Unknown display
/// controls fail closed because the resulting screen cannot authorize input.
struct GrokTerminalScreen {
    private enum Input {
        case text, escape, csi, controlString, stringEscape, charset
    }

    static let rows: UInt16 = 45
    static let columns: UInt16 = 140

    private static let height = Int(rows)
    private static let width = Int(columns)
    private static let blankLine = Array(repeating: " ", count: width)
    private static let blankScreen = Array(repeating: blankLine, count: height)
    private var cells = blankScreen
    private var row = 0
    private var column = 0
    private var savedCursor = (row: 0, column: 0)
    private var primary: (cells: [[String]], row: Int, column: Int)?
    private var synchronizing = false
    private var wraps = true
    private var wrapPending = false
    private var input = Input.text
    private var command: [UInt8] = []
    private var utf8: [UInt8] = []
    private var utf8Length = 0
    private var isValid = true

    var text: String? {
        guard isValid, !synchronizing, input == .text, utf8.isEmpty else { return nil }
        return cells.map { $0.joined().trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    mutating func append(_ data: Data) {
        for byte in data {
            switch input {
            case .text: consumeText(byte)
            case .escape: consumeEscape(byte)
            case .csi:
                if (0x40...0x7e).contains(byte) {
                    applyCSI(byte)
                    command.removeAll(keepingCapacity: true)
                    input = .text
                } else if (0x20...0x3f).contains(byte), command.count < 64 {
                    command.append(byte)
                } else {
                    isValid = false
                    input = .text
                }
            case .controlString:
                if byte == 0x07 { input = .text }
                if byte == 0x1b { input = .stringEscape }
            case .stringEscape:
                input = byte == 0x5c ? .text : .controlString
            case .charset:
                isValid = isValid && byte == 0x42 // US ASCII
                input = .text
            }
        }
    }

    private mutating func consumeText(_ byte: UInt8) {
        if utf8Length > 0 || byte >= 0x80 {
            if utf8Length == 0 {
                switch byte {
                case 0xc2...0xdf: utf8Length = 2
                case 0xe0...0xef: utf8Length = 3
                case 0xf0...0xf4: utf8Length = 4
                default: isValid = false; return
                }
            } else if !(0x80...0xbf).contains(byte) {
                isValid = false
                utf8Length = 0
                utf8.removeAll()
                return
            }
            utf8.append(byte)
            if utf8.count == utf8Length {
                if let scalar = String(bytes: utf8, encoding: .utf8)?.unicodeScalars.first {
                    put(scalar)
                } else {
                    isValid = false
                }
                utf8.removeAll(keepingCapacity: true)
                utf8Length = 0
            }
            return
        }

        switch byte {
        case 0x1b: input = .escape
        case 0x08: move(row, column - 1)
        case 0x09: move(row, (column / 8 + 1) * 8)
        case 0x0a...0x0c: lineFeed()
        case 0x0d: move(row, 0)
        case 0x00, 0x07, 0x7f: break // padding, bell, delete
        case 0x20...0x7e: put(Unicode.Scalar(byte))
        default: isValid = false
        }
    }

    private mutating func consumeEscape(_ byte: UInt8) {
        input = .text
        switch byte {
        case 0x5b: input = .csi
        case 0x5d: input = .controlString // OSC
        case 0x28, 0x29: input = .charset
        case 0x37: savedCursor = (row, column)
        case 0x38: move(savedCursor.row, savedCursor.column)
        case 0x44: lineFeed()
        case 0x45: move(row, 0); lineFeed()
        case 0x4d:
            if row == 0 {
                cells.removeLast()
                cells.insert(Self.blankLine, at: 0)
            } else {
                move(row - 1, column)
            }
        case 0x3d, 0x3e: break // keypad mode
        default: isValid = false
        }
    }

    private mutating func applyCSI(_ final: UInt8) {
        let raw = String(decoding: command, as: UTF8.self)
        if final == 0x6d { return } // graphic rendition
        if final == 0x68 || final == 0x6c { // set and reset mode
            setModes(raw, enabled: final == 0x68)
            return
        }
        // Cursor shape and keyboard protocol reporting.
        if (final == 0x71 && raw.hasSuffix(" "))
            || (final == 0x75 && (raw.hasPrefix(">") || raw.hasPrefix("<") || raw == "?")) { return }
        guard raw.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ";") }) else {
            isValid = false
            return
        }
        let values = raw.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        let first = min(values.first ?? 0, 1000)
        let count = max(1, first)
        let second = max(1, min(values.dropFirst().first ?? 1, 1000))
        switch final {
        case 0x41: move(row - count, column) // CUU
        case 0x42, 0x65: move(row + count, column) // CUD, VPR
        case 0x43, 0x61: move(row, column + count) // CUF, HPR
        case 0x44: move(row, column - count) // CUB
        case 0x45: move(row + count, 0) // CNL
        case 0x46: move(row - count, 0) // CPL
        case 0x47, 0x60: move(row, count - 1) // CHA, HPA
        case 0x48, 0x66: move(count - 1, second - 1) // CUP, HVP
        case 0x64: move(count - 1, column) // VPA
        case 0x4a: eraseDisplay(first)
        case 0x4b: eraseLine(first)
        case 0x58: clearColumns(column..<min(column + count, Self.width)) // ECH
        case 0x50: // DCH
            let length = min(count, Self.width - column)
            cells[row].removeSubrange(column..<(column + length))
            cells[row].append(contentsOf: Self.blankLine.prefix(length))
        case 0x40: // ICH
            let length = min(count, Self.width - column)
            cells[row].insert(contentsOf: Self.blankLine.prefix(length), at: column)
            cells[row].removeLast(length)
        case 0x73: savedCursor = (row, column)
        case 0x75: move(savedCursor.row, savedCursor.column)
        case 0x6e, 0x63: break // status and device attribute queries
        default: isValid = false
        }
    }

    private mutating func setModes(_ raw: String, enabled: Bool) {
        guard raw.hasPrefix("?") else { isValid = false; return }
        for mode in raw.dropFirst().split(separator: ";") {
            switch mode {
            case "7": wraps = enabled
            case "1049", "1047", "47":
                if enabled, primary == nil {
                    primary = (cells, row, column)
                    cells = Self.blankScreen
                    move(0, 0)
                } else if !enabled, let primary {
                    cells = primary.cells
                    move(primary.row, primary.column)
                    self.primary = nil
                }
            case "2026": synchronizing = enabled
            case "1", "12", "25", "1000", "1002", "1003", "1004", "1005", "1006", "1015", "2004":
                break // input modes, cursor appearance, synchronized updates
            default: isValid = false
            }
        }
    }

    private mutating func eraseDisplay(_ mode: Int) {
        switch mode {
        case 0:
            eraseLine(0)
            for index in (row + 1)..<Self.height { cells[index] = Self.blankLine }
        case 1:
            eraseLine(1)
            for index in 0..<row { cells[index] = Self.blankLine }
        case 2: cells = Self.blankScreen
        case 3: break // scrollback only
        default: isValid = false
        }
    }

    private mutating func eraseLine(_ mode: Int) {
        switch mode {
        case 0: clearColumns(column..<Self.width)
        case 1: clearColumns(0..<(column + 1))
        case 2: cells[row] = Self.blankLine
        default: isValid = false
        }
    }

    private mutating func clearColumns(_ range: Range<Int>) {
        for index in range { eraseCell(at: index) }
    }

    private mutating func eraseCell(at index: Int) {
        if cells[row][index].isEmpty, index > 0 { cells[row][index - 1] = " " }
        if index + 1 < Self.width, cells[row][index + 1].isEmpty { cells[row][index + 1] = " " }
        cells[row][index] = " "
    }

    private mutating func move(_ targetRow: Int, _ targetColumn: Int) {
        row = min(max(0, targetRow), Self.height - 1)
        column = min(max(0, targetColumn), Self.width - 1)
        wrapPending = false
    }

    private mutating func lineFeed() {
        wrapPending = false
        if row == Self.height - 1 {
            cells.removeFirst()
            cells.append(Self.blankLine)
        } else {
            row += 1
        }
    }

    private mutating func put(_ scalar: Unicode.Scalar) {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format:
            let previous = wrapPending ? column : column - 1
            if previous >= 0 {
                let index = cells[row][previous].isEmpty ? previous - 1 : previous
                if index >= 0 { cells[row][index].unicodeScalars.append(scalar) }
            }
            return
        default: break
        }
        let wide = scalar.properties.isEmojiPresentation
            || (0x1100...0x115f).contains(scalar.value) || (0x2e80...0xa4cf).contains(scalar.value)
            || (0xac00...0xd7a3).contains(scalar.value) || (0xf900...0xfaff).contains(scalar.value)
            || (0xff01...0xff60).contains(scalar.value) || (0x20000...0x3fffd).contains(scalar.value)
        if wraps && (wrapPending || (wide && column == Self.width - 1)) {
            lineFeed()
            column = 0
        }
        eraseCell(at: column)
        if wide, column + 1 < Self.width {
            eraseCell(at: column + 1)
            cells[row][column + 1] = ""
        }
        cells[row][column] = String(scalar)
        let next = column + (wide ? 2 : 1)
        column = min(next, Self.width - 1)
        wrapPending = wraps && next >= Self.width
    }
}
