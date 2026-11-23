//  Copyright (C) 1999-2000 Harri Porten (porten@kde.org)
//  Copyright (C) 2006-2024 Apple Inc. All rights reserved.
//  Copyright (C) 2007 Cameron Zwarich (cwzwarich@uwaterloo.ca)
//  Copyright (C) 2010 Zoltan Herczeg (zherczeg@inf.u-szeged.hu)
//  Copyright (C) 2012 Mathias Bynens (mathias@qiwi.be)
//
//  This library is free software; you can redistribute it and/or
//  modify it under the terms of the GNU Library General Public
//  License as published by the Free Software Foundation; either
//  version 2 of the License, or (at your option) any later version.
//
//  This library is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  Library General Public License for more details.
//
//  You should have received a copy of the GNU Library General Public License
//  along with this library; see the file COPYING.LIB.  If not, write to
//  the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
//  Boston, MA 02110-1301, USA.

internal import JSCSwiftBoundary

// String literals and template literals: Lexer.cpp's parseString, parseStringSlowCase, parseComplexEscape,
// parseTemplateLiteral and parseUnicodeEscape.
//
// Nothing here is `unsafe`: every read of the source is a `Span` subscript, checked against the provider's length. The
// SIMD::find scans of parseString are plain loops that stop at the same characters (a quote, a backslash, a character
// below 0xE and, when the string is built from a 16-bit source, a non-Latin-1 character), and `found == m_codeEnd` is
// `index == codeEnd`.

/// Lexer.cpp's ParsedUnicodeEscapeValue.
enum ParsedUnicodeEscapeValue {
    case value(UInt32)
    case incomplete
    case invalid

    var isValid: Bool {
        if case .value = self { return true }
        return false
    }
}

/// UCHAR_MAX_VALUE.
private let maximumCodePoint: UInt32 = 0x10FFFF

extension Lexer {
    /// parseString's `characterRequiresParseStringSlowCase`.
    @inline(always)
    private func requiresSlowCase(_ character: Unit) -> Bool {
        character < 0xE || !isLatin1(character)
    }

    mutating func parseUnicodeEscape() -> ParsedUnicodeEscapeValue {
        if current == ascii("{") {
            shift()
            var codePoint: UInt32 = 0
            repeat {
                if !isASCIIHexDigit(current) {
                    return current != 0 ? .invalid : .incomplete
                }
                codePoint = (codePoint << 4) | UInt32(toASCIIHexValue(current))
                if codePoint > maximumCodePoint {
                    // For raw template literal syntax, we consume `NotEscapeSequence`: here, NotCodePoint's HexDigits.
                    shift()
                    while isASCIIHexDigit(current) {
                        shift()
                    }
                    return atEnd() ? .incomplete : .invalid
                }
                shift()
            } while current != ascii("}")
            shift()
            return .value(codePoint)
        }

        let character2 = peek(1)
        let character3 = peek(2)
        let character4 = peek(3)
        if !isASCIIHexDigit(current) || !isASCIIHexDigit(character2) || !isASCIIHexDigit(character3)
            || !isASCIIHexDigit(character4)
        {
            let result: ParsedUnicodeEscapeValue = (code + 4) >= codeEnd ? .incomplete : .invalid

            // For raw template literal syntax, we consume `NotEscapeSequence`.
            while isASCIIHexDigit(current) {
                shift()
            }
            return result
        }

        let result = convertUnicode(current, character2, character3, character4)
        shift()
        shift()
        shift()
        shift()
        return .value(result)
    }

    /// The first index at or after `start` of a quote, a backslash, a character below 0xE or (for a string built from
    /// 16-bit characters) a non-Latin-1 character; `codeEnd` when there is none.
    private func findStringStop(_ start: Int, _ quote: Unit, _ buildStrings: Bool) -> Int {
        let checksLatin1 = Unit.bitWidth > 8 && buildStrings
        var index = start
        while index < codeEnd {
            let character = source[index]
            if character == quote || character == ascii("\\") || character < 0xE || (checksLatin1 && !isLatin1(character)) {
                return index
            }
            index &+= 1
        }
        return codeEnd
    }

    mutating func parseString(
        _ data: inout TokenData,
        _ strictMode: Bool,
        buildStrings: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> StringParseResult {
        let startingOffset = currentOffset
        let quote = current
        shift()

        var stringStart = code

        var found = findStringStop(stringStart, quote, buildStrings)
        if found == codeEnd {
            setOffset(startingOffset)
            return parseStringSlowCase(&data, strictMode, buildStrings: buildStrings, &facade)
        }

        code = found
        current = source[found]
        if current == quote {
            if buildStrings {
                data.ident = makeIdentifier(stringStart, found, &facade)
            } else {
                data.ident = JSC.JSParseIdentifier()
            }
            return .parsedSuccessfully
        }

        while current != quote {
            if current == ascii("\\") {
                if buildStrings && stringStart != code {
                    append8(stringStart, code)
                }
                shift()

                let escape = singleEscape(current)

                // Most common escape sequences first.
                if escape != 0 {
                    if buildStrings {
                        record8(escape)
                    }
                    shift()
                } else if isLineTerminator(current) {
                    shiftLineTerminator()
                } else if current == ascii("x") {
                    shift()
                    if !isASCIIHexDigit(current) || !isASCIIHexDigit(peek(1)) {
                        errorMessage = .text("\\x can only be followed by a hex character sequence")
                        return (atEnd() || (isASCIIHexDigit(current) && (code + 1 == codeEnd)))
                            ? .unterminated : .cannotBeParsed
                    }
                    let previous = current
                    shift()
                    if buildStrings {
                        record8(convertHex(previous, current))
                    }
                    shift()
                } else {
                    setOffset(startingOffset)
                    buffer8.removeAll()
                    return parseStringSlowCase(&data, strictMode, buildStrings: buildStrings, &facade)
                }
                stringStart = code

                // Retry the scan to skip the next plain segment to an interesting character.
                found = findStringStop(stringStart, quote, buildStrings)
                if found == codeEnd {
                    setOffset(startingOffset)
                    buffer8.removeAll()
                    return parseStringSlowCase(&data, strictMode, buildStrings: buildStrings, &facade)
                }
                code = found
                current = source[found]

                if requiresSlowCase(current) {
                    setOffset(startingOffset)
                    buffer8.removeAll()
                    return parseStringSlowCase(&data, strictMode, buildStrings: buildStrings, &facade)
                }
                continue
            }

            if requiresSlowCase(current) {
                setOffset(startingOffset)
                buffer8.removeAll()
                return parseStringSlowCase(&data, strictMode, buildStrings: buildStrings, &facade)
            }

            shift()
        }

        if buildStrings {
            if code != stringStart {
                append8(stringStart, code)
            }
            data.ident = UInt8.makeIdentifier(buffer8.span, &facade)
            buffer8.removeAll()
        } else {
            data.ident = JSC.JSParseIdentifier()
        }

        return .parsedSuccessfully
    }

    mutating func parseComplexEscape(_ strictMode: Bool, buildStrings: Bool) -> StringParseResult {
        if current == ascii("x") {
            shift()
            if !isASCIIHexDigit(current) || !isASCIIHexDigit(peek(1)) {
                // For raw template literal syntax, we consume `NotEscapeSequence`.
                if isASCIIHexDigit(current) {
                    shift()
                }
                precondition(!isASCIIHexDigit(current))

                errorMessage = .text("\\x can only be followed by a hex character sequence")
                return atEnd() ? .unterminated : .cannotBeParsed
            }

            let previous = current
            shift()
            if buildStrings {
                record16(UInt16(convertHex(previous, current)))
            }
            shift()

            return .parsedSuccessfully
        }

        if current == ascii("u") {
            shift()

            let character = parseUnicodeEscape()
            if case .value(let codePoint) = character {
                if buildStrings {
                    recordUnicodeCodePoint(codePoint)
                }
                return .parsedSuccessfully
            }

            errorMessage = .text("\\u can only be followed by a Unicode character sequence")
            return atEnd() ? .unterminated : .cannotBeParsed
        }

        if strictMode {
            if isASCIIDigit(current) {
                // The only valid numeric escape in strict mode is '\0', and this must not be followed by a decimal digit.
                let character1 = current
                shift()
                if character1 != ascii("0") || isASCIIDigit(current) {
                    // For raw template literal syntax, we consume `NotEscapeSequence`.
                    if character1 == ascii("0") {
                        shift()
                    }

                    errorMessage = .text("The only valid numeric escape in strict mode is '\\0'")
                    return atEnd() ? .unterminated : .cannotBeParsed
                }
                if buildStrings {
                    record16(0)
                }
                return .parsedSuccessfully
            }
        } else {
            if isASCIIOctalDigit(current) {
                // Octal character sequences
                let character1 = Int(current)
                shift()
                if isASCIIOctalDigit(current) {
                    // Two octal characters
                    let character2 = Int(current)
                    shift()
                    if character1 >= 0x30 && character1 <= 0x33 && isASCIIOctalDigit(current) {
                        if buildStrings {
                            record16(UInt16(truncatingIfNeeded: (character1 - 0x30) * 64 + (character2 - 0x30) * 8 + Int(current) - 0x30))
                        }
                        shift()
                    } else if buildStrings {
                        record16(UInt16(truncatingIfNeeded: (character1 - 0x30) * 8 + character2 - 0x30))
                    }
                } else if buildStrings {
                    record16(UInt16(truncatingIfNeeded: character1 - 0x30))
                }
                return .parsedSuccessfully
            }
        }

        if !atEnd() {
            if buildStrings {
                record16(UInt16(truncatingIfNeeded: current))
            }
            shift()
            return .parsedSuccessfully
        }

        errorMessage = .text("Unterminated string constant")
        return .unterminated
    }

    mutating func parseStringSlowCase(
        _ data: inout TokenData,
        _ strictMode: Bool,
        buildStrings: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> StringParseResult {
        let quote = current
        shift()

        var stringStart = code

        while current != quote {
            if current == ascii("\\") {
                if buildStrings && stringStart != code {
                    append16(stringStart, code)
                }
                shift()

                let escape = singleEscape(current)

                // Most common escape sequences first
                if escape != 0 {
                    if buildStrings {
                        record16(UInt16(escape))
                    }
                    shift()
                } else if isLineTerminator(current) {
                    shiftLineTerminator()
                } else {
                    let result = parseComplexEscape(strictMode, buildStrings: buildStrings)
                    if result != .parsedSuccessfully {
                        return result
                    }
                }

                stringStart = code
                continue
            }
            if characterNeedsLiteralSpecialHandling(current) {
                // New-line or end of input is not allowed
                if atEnd() || current == ascii("\r") || current == ascii("\n") {
                    errorMessage = .text("Unexpected EOF")
                    return atEnd() ? .unterminated : .cannotBeParsed
                }
                // An unescaped LS or PS may appear in a string literal, but it does not stop being a LineTerminator
                // (ECMA-262 #11.3): it stays part of the string's value and ends the line.
                if isLineTerminator(current) {
                    shiftLineTerminator()
                    continue
                }
                // Anything else is just a normal character
            }
            shift()
        }

        if buildStrings {
            if code != stringStart {
                append16(stringStart, code)
            }
            data.ident = UInt16.makeIdentifier(buffer16.span, &facade)
        } else {
            data.ident = JSC.JSParseIdentifier()
        }

        buffer16.removeAll()
        return .parsedSuccessfully
    }

    mutating func parseTemplateLiteral(
        _ data: inout TokenData,
        _ rawStringsBuildMode: RawStringsBuildMode,
        _ facade: inout JSC.JSParseFacade
    ) -> StringParseResult {
        var parseCookedFailed = false
        var stringStart = code
        var rawStringStart = code
        let buildRaw = rawStringsBuildMode == .buildRawStrings

        while current != ascii("`") {
            if current == ascii("\\") {
                if stringStart != code {
                    append16(stringStart, code)
                }
                shift()

                let escape = singleEscape(current)

                // Most common escape sequences first.
                if escape != 0 {
                    record16(UInt16(escape))
                    shift()
                } else if isLineTerminator(current) {
                    // Normalize <CR>, <CR><LF> to <LF>.
                    if current == ascii("\r") {
                        precondition(rawStringStart != code, "We should have at least shifted the escape.")

                        if buildRaw {
                            Unit.append(source.extracting(rawStringStart..<code), to: &bufferForRawTemplateString16)
                            bufferForRawTemplateString16.append(0x0A)
                        }

                        shiftLineTerminator()
                        rawStringStart = code
                    } else {
                        shiftLineTerminator()
                    }
                } else {
                    let result = parseComplexEscape(true, buildStrings: true)
                    if result != .parsedSuccessfully {
                        guard buildRaw && result == .cannotBeParsed else {
                            return result
                        }
                        parseCookedFailed = true
                    }
                }

                stringStart = code
                continue
            }

            if current == ascii("$") && peek(1) == ascii("{") {
                break
            }

            if characterNeedsLiteralSpecialHandling(current) {
                // End of input is not allowed. Unlike String, line terminator is allowed.
                if atEnd() {
                    errorMessage = .text("Unexpected EOF")
                    return .unterminated
                }

                if isLineTerminator(current) {
                    if current == ascii("\r") {
                        // Normalize <CR>, <CR><LF> to <LF>.
                        if stringStart != code {
                            append16(stringStart, code)
                        }
                        if rawStringStart != code && buildRaw {
                            Unit.append(source.extracting(rawStringStart..<code), to: &bufferForRawTemplateString16)
                        }

                        record16(0x0A)
                        if buildRaw {
                            bufferForRawTemplateString16.append(0x0A)
                        }
                        shiftLineTerminator()
                        stringStart = code
                        rawStringStart = code
                    } else {
                        shiftLineTerminator()
                    }
                    continue
                }
                // Anything else is just a normal character
            }

            shift()
        }

        let isTail = current == ascii("`")

        if code != stringStart {
            append16(stringStart, code)
        }
        if rawStringStart != code && buildRaw {
            Unit.append(source.extracting(rawStringStart..<code), to: &bufferForRawTemplateString16)
        }

        if !parseCookedFailed {
            data.cooked = UInt16.makeIdentifier(buffer16.span, &facade)
        } else {
            data.cooked = JSC.JSParseIdentifier()
        }

        // Line terminator normalization (e.g. <CR> => <LF>) applies to both the raw and cooked representations.
        if buildRaw {
            data.raw = UInt16.makeIdentifier(bufferForRawTemplateString16.span, &facade)
        } else {
            data.raw = JSC.JSParseIdentifier()
        }

        data.isTail = isTail

        buffer16.removeAll()
        bufferForRawTemplateString16.removeAll()

        if isTail {
            // Skip `
            shift()
        } else {
            // Skip $ and {
            shift()
            shift()
        }

        return .parsedSuccessfully
    }
}
