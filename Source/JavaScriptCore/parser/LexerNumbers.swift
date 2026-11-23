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

private enum RadixLiteral {
    case hexadecimal
    case binary
    case octal

    var radix: UInt8 {
        switch self {
        case .hexadecimal: 16
        case .binary: 2
        case .octal: 8
        }
    }

    var missingDigitsMessage: Swift.String {
        switch self {
        case .hexadecimal: "No hexadecimal digits after '0x'"
        case .binary: "No binary digits after '0b'"
        case .octal: "No octal digits after '0o'"
        }
    }

    var identifierAfterMessage: Swift.String {
        switch self {
        case .hexadecimal: "No space between hexadecimal literal and identifier"
        case .binary: "No space between binary literal and identifier"
        case .octal: "No space between octal literal and identifier"
        }
    }

    var errorToken: TokenType {
        switch self {
        case .hexadecimal: .unterminatedHexNumberError
        case .binary: .unterminatedBinaryNumberError
        case .octal: .unterminatedOctalNumberError
        }
    }

    func hasDigit<Unit: FixedWidthInteger>(_ character: Unit) -> Bool {
        switch self {
        case .hexadecimal: isASCIIHexDigit(character)
        case .binary: isASCIIBinaryDigit(character)
        case .octal: isASCIIOctalDigit(character)
        }
    }
}

private let maxMantissaDigitsForDecimalNumber = 19

private enum DecimalFractionSyntax {
    case requiresDigit
    case allowsEmpty
}

private struct ScannedDecimalNumber {
    var end: Int
    var mantissa: UInt64
    var exponent: Int64
    var digitCount: Int
}

extension Lexer {
    // MARK: Number tokens

    /// The number that starts with a '.' the cursor has passed; the current character is a digit.
    mutating func lexNumberAfterDot(_ data: inout TokenData, _ facade: inout JSC.JSParseFacade) -> TokenType {
        let type = lexDecimalWithoutSeparators(&data, code - 1, code - 1, 0, &facade)
        if type != .error {
            return type
        }
        if !parseNumberAfterDecimalPoint() {
            errorMessage = .text("Non-number found after decimal point")
            return atEnd() ? .unterminatedNumericLiteralError : .invalidNumericLiteralError
        }
        if isASCIIAlphaCaselessEqual(current, 0x65) && !parseNumberAfterExponentIndicator() {
            errorMessage = .text("Non-number found after exponent indicator")
            return atEnd() ? .unterminatedNumericLiteralError : .invalidNumericLiteralError
        }
        var parsedLength = 0
        data.doubleValue = facade.parseDouble8(buffer8.span, &parsedLength)

        if cannotBeIdentStart(current) {
            buffer8.removeAll()
            return .double
        }
        if isIdentStart(currentCodePoint()) {
            errorMessage = .text("No identifiers allowed directly after numeric literal")
            return atEnd() ? .unterminatedNumericLiteralError : .invalidNumericLiteralError
        }
        buffer8.removeAll()
        return .double
    }

    /// The number token that starts at the cursor, whose first character is a digit.
    mutating func lexNumber(_ data: inout TokenData, _ strictMode: Bool, _ facade: inout JSC.JSParseFacade) -> TokenType {
        var token = TokenType.error

        if current == ascii("0") {
            shift()
            if isASCIIAlphaCaselessEqual(current, 0x78) {
                return lexRadixLiteral(.hexadecimal, &data, &facade)
            }
            if isASCIIAlphaCaselessEqual(current, 0x62) {
                return lexRadixLiteral(.binary, &data, &facade)
            }
            if isASCIIAlphaCaselessEqual(current, 0x6F) {
                return lexRadixLiteral(.octal, &data, &facade)
            }

            if current == ascii("_") {
                errorMessage = .text("Numeric literals may not begin with 0_")
                return .unterminatedOctalNumberError
            }
            if strictMode && isASCIIDigit(current) {
                errorMessage = .text("Decimal integer literals with a leading zero are forbidden in strict mode")
                return .unterminatedOctalNumberError
            }

            if isASCIIOctalDigit(current) {
                record8(0x30)
                if case .number(let value)? = parseOctal(&facade) {
                    data.doubleValue = value
                    token = tokenTypeForIntegerLikeToken(value)
                }
            } else {
                if !isASCIIDigit(current) && current != ascii(".") && cannotBeIdentStart(current) {
                    data.doubleValue = 0
                    return .integer
                }
                if current == ascii(".") || isASCIIAlphaCaselessEqual(current, 0x65) {
                    let type = lexDecimalWithoutSeparators(&data, code - 1, code, 0, &facade)
                    if type != .error {
                        return type
                    }
                }
                record8(0x30)
            }
        }

        if token != .integer && token != .double {
            if buffer8.isEmpty {
                let start = code
                var pointer = code + 1
                var result = UInt64(source[start] &- 0x30)
                while pointer < codeEnd && isASCIIDigit(source[pointer]) {
                    result = result &* 10 &+ UInt64(source[pointer] &- 0x30)
                    pointer += 1
                }

                if pointer < codeEnd && (source[pointer] != ascii(".") && cannotBeIdentStart(source[pointer]))
                    && pointer - start <= Self.numberOfDigitsForSafeInt52
                {
                    data.doubleValue = Double(result)
                    code = pointer
                    current = source[pointer]
                    return .integer
                }

                // Separators, BigInt suffixes, and identifiers cannot follow a literal that the fast path accepts.
                if pointer == codeEnd || source[pointer] == ascii(".") || isASCIIAlphaCaselessEqual(source[pointer], 0x65)
                    || cannotBeIdentStart(source[pointer])
                {
                    let type = lexDecimalWithoutSeparators(&data, start, pointer, result, &facade)
                    if type != .error {
                        return type
                    }
                }
            }

            if let parsed = parseDecimal(&facade) {
                switch parsed {
                case .number(let value):
                    data.doubleValue = value
                    token = tokenTypeForIntegerLikeToken(value)
                case .bigInt(let digits):
                    token = .bigInt
                    shift()
                    data.bigIntString = digits
                    data.radix = 10
                }
            } else {
                token = .integer
                if current == ascii(".") {
                    shift()
                    if isASCIIDigit(current) && !parseNumberAfterDecimalPoint() {
                        errorMessage = .text("Non-number found after decimal point")
                        return atEnd() ? .unterminatedNumericLiteralError : .invalidNumericLiteralError
                    }
                    token = .double
                }
                if isASCIIAlphaCaselessEqual(current, 0x65) && !parseNumberAfterExponentIndicator() {
                    errorMessage = .text("Non-number found after exponent indicator")
                    return atEnd() ? .unterminatedNumericLiteralError : .invalidNumericLiteralError
                }
                var parsedLength = 0
                data.doubleValue = facade.parseDouble8(buffer8.span, &parsedLength)
                if token == .integer {
                    token = tokenTypeForIntegerLikeToken(data.doubleValue)
                }
            }
        }

        if cannotBeIdentStart(current) {
            buffer8.removeAll()
            return token
        }
        if isIdentStart(currentCodePoint()) {
            errorMessage = .text("No identifiers allowed directly after numeric literal")
            return atEnd() ? .unterminatedNumericLiteralError : .invalidNumericLiteralError
        }
        buffer8.removeAll()
        return token
    }

    /// A hexadecimal, binary or octal literal; the cursor is at its prefix letter.
    private mutating func lexRadixLiteral(
        _ literal: RadixLiteral,
        _ data: inout TokenData,
        _ facade: inout JSC.JSParseFacade
    )
        -> TokenType
    {
        if !literal.hasDigit(peek(1)) {
            errorMessage = .text(literal.missingDigitsMessage)
            return literal.errorToken
        }

        // Shift out the prefix letter.
        shift()

        let parsed: NumberParseResult?
        switch literal {
        case .hexadecimal: parsed = parseHex(&facade)
        case .binary: parsed = parseBinary(&facade)
        case .octal: parsed = parseOctal(&facade)
        }

        var token = TokenType.error
        switch parsed {
        case nil:
            data.doubleValue = 0
        case .number(let value)?:
            data.doubleValue = value
        case .bigInt(let digits)?:
            token = .bigInt
            shift()
            data.bigIntString = digits
            data.radix = literal.radix
        }

        if cannotBeIdentStart(current) {
            if token != .bigInt {
                token = tokenTypeForIntegerLikeToken(data.doubleValue)
            }
            buffer8.removeAll()
            return token
        }

        if isIdentStart(currentCodePoint()) {
            errorMessage = .text(literal.identifierAfterMessage)
            return literal.errorToken
        }
        if token != .bigInt {
            token = tokenTypeForIntegerLikeToken(data.doubleValue)
        }
        buffer8.removeAll()
        return token
    }

    // MARK: Number parts

    /// Records the digits of `start..<code` the lexer consumed: everything but numeric separators.
    private mutating func recordDigits(from start: Int) {
        var index = start
        while index < code {
            let character = source[index]
            if character != ascii("_") {
                record8(UInt8(truncatingIfNeeded: character))
            }
            index += 1
        }
    }

    private mutating func parseHex(_ facade: inout JSC.JSParseFacade) -> NumberParseResult? {
        // Most hexadecimal values fit into 4 bytes.
        var hexValue: UInt32 = 0
        var maximumDigits = 7

        repeat {
            if current == ascii("_") {
                if !isASCIIHexDigit(peek(1)) {
                    return nil
                }
                shift()
            }
            hexValue = (hexValue << 4) &+ UInt32(toASCIIHexValue(current))
            shift()
            maximumDigits -= 1
        } while isASCIIHexDigitOrSeparator(current) && maximumDigits >= 0

        if maximumDigits >= 0 && current != ascii("n") {
            return .number(Double(hexValue))
        }

        // No more place in the hexValue buffer. The values are shifted out and placed into the buffer.
        for _ in 0..<8 {
            let digit = UInt8(truncatingIfNeeded: hexValue >> 28)
            record8(digit < 10 ? digit + 0x30 : digit - 10 + 0x61)
            hexValue <<= 4
        }

        while isASCIIHexDigitOrSeparator(current) {
            if current == ascii("_") {
                if !isASCIIHexDigit(peek(1)) {
                    return nil
                }
                shift()
            }
            record8(UInt8(truncatingIfNeeded: current))
            shift()
        }

        if current == ascii("n") {
            return .bigInt(UInt8.makeIdentifier(buffer8.span, &facade))
        }
        return .number(facade.parseIntOverflow8(buffer8.span, 16))
    }

    private mutating func parseBinary(_ facade: inout JSC.JSParseFacade) -> NumberParseResult? {
        let start = code

        // Most binary values fit into 4 bytes.
        var binaryValue: UInt32 = 0
        let maximumDigits = 32
        var digit = maximumDigits - 1

        repeat {
            if current == ascii("_") {
                if !isASCIIBinaryDigit(peek(1)) {
                    return nil
                }
                shift()
            }
            binaryValue = (binaryValue << 1) &+ UInt32(current &- 0x30)
            shift()
            digit -= 1
        } while isASCIIBinaryDigitOrSeparator(current) && digit >= 0

        if !isASCIIDigitOrSeparator(current) && digit >= 0 && current != ascii("n") {
            return .number(Double(binaryValue))
        }

        recordDigits(from: start)

        while isASCIIBinaryDigitOrSeparator(current) {
            if current == ascii("_") {
                if !isASCIIBinaryDigit(peek(1)) {
                    return nil
                }
                shift()
            }
            record8(UInt8(truncatingIfNeeded: current))
            shift()
        }

        if current == ascii("n") {
            return .bigInt(UInt8.makeIdentifier(buffer8.span, &facade))
        }
        if isASCIIDigit(current) {
            return nil
        }
        return .number(facade.parseIntOverflow8(buffer8.span, 2))
    }

    /// The digits of a legacy octal literal (after a recorded '0') or of a literal with the 0o prefix.
    private mutating func parseOctal(_ facade: inout JSC.JSParseFacade) -> NumberParseResult? {
        let isLegacyLiteral = !buffer8.isEmpty
        let start = code

        // Most octal values fit into 4 bytes.
        var octalValue: UInt32 = 0
        let maximumDigits = 10
        var digit = maximumDigits - 1

        repeat {
            if current == ascii("_") {
                if !isASCIIOctalDigit(peek(1)) || isLegacyLiteral {
                    return nil
                }
                shift()
            }
            octalValue = octalValue &* 8 &+ UInt32(current &- 0x30)
            shift()
            digit -= 1
        } while isASCIIOctalDigitOrSeparator(current) && digit >= 0

        if !isASCIIDigitOrSeparator(current) && digit >= 0 && current != ascii("n") {
            return .number(Double(octalValue))
        }

        recordDigits(from: start)

        while isASCIIOctalDigitOrSeparator(current) {
            if current == ascii("_") {
                if !isASCIIOctalDigit(peek(1)) || isLegacyLiteral {
                    return nil
                }
                shift()
            }
            record8(UInt8(truncatingIfNeeded: current))
            shift()
        }

        if current == ascii("n") && !isLegacyLiteral {
            return .bigInt(UInt8.makeIdentifier(buffer8.span, &facade))
        }
        if isASCIIDigit(current) {
            return nil
        }
        return .number(facade.parseIntOverflow8(buffer8.span, 8))
    }

    private mutating func parseDecimal(_ facade: inout JSC.JSParseFacade) -> NumberParseResult? {
        let isLegacyLiteral = !buffer8.isEmpty && isASCIIDigitOrSeparator(current)

        // parseOctal may have run first, leaving digits in the buffer.
        if buffer8.isEmpty {
            let start = code

            // Most decimal values fit into 4 bytes.
            var decimalValue: UInt32 = 0
            let maximumDigits = 10
            var digit = maximumDigits - 1

            repeat {
                if current == ascii("_") {
                    if !isASCIIDigit(peek(1)) || isLegacyLiteral {
                        return nil
                    }
                    shift()
                }
                decimalValue = decimalValue &* 10 &+ UInt32(current &- 0x30)
                shift()
                digit -= 1
            } while isASCIIDigitOrSeparator(current) && digit >= 0

            if digit >= 0 && current != ascii(".") && !isASCIIAlphaCaselessEqual(current, 0x65) && current != ascii("n") {
                return .number(Double(decimalValue))
            }

            recordDigits(from: start)
        }

        while isASCIIDigitOrSeparator(current) {
            if current == ascii("_") {
                if !isASCIIDigit(peek(1)) || isLegacyLiteral {
                    return nil
                }
                shift()
            }
            record8(UInt8(truncatingIfNeeded: current))
            shift()
        }

        if current == ascii("n") && !isLegacyLiteral {
            return .bigInt(UInt8.makeIdentifier(buffer8.span, &facade))
        }
        return nil
    }

    private mutating func parseNumberAfterDecimalPoint() -> Bool {
        record8(0x2E)

        repeat {
            if current == ascii("_") {
                if !isASCIIDigit(peek(1)) {
                    return false
                }
                shift()
            }
            record8(UInt8(truncatingIfNeeded: current))
            shift()
        } while isASCIIDigitOrSeparator(current)

        return true
    }

    private mutating func parseNumberAfterExponentIndicator() -> Bool {
        record8(0x65)
        shift()
        if current == ascii("+") || current == ascii("-") {
            record8(UInt8(truncatingIfNeeded: current))
            shift()
        }

        if !isASCIIDigit(current) {
            return false
        }

        repeat {
            if current == ascii("_") {
                if !isASCIIDigit(peek(1)) {
                    return false
                }
                shift()
            }
            record8(UInt8(truncatingIfNeeded: current))
            shift()
        } while isASCIIDigitOrSeparator(current)

        return true
    }

    // MARK: Decimals scanned in place

    // Converts a decimal literal as it is scanned, rather than copying it into the buffer for the double parser. A literal
    // with separators, a BigInt suffix or too many digits, a syntax error, or an identifier directly after it consumes
    // nothing and gives the error token, so that the general path handles it.
    @inline(never)
    mutating func lexDecimalWithoutSeparators(
        _ data: inout TokenData,
        _ start: Int,
        _ integerEnd: Int,
        _ integer: UInt64,
        _ facade: inout JSC.JSParseFacade
    ) -> TokenType {
        guard let decimal = scanDecimalNumber(.allowsEmpty, start, integerEnd, integer) else {
            return .error
        }
        let next = decimal.end < codeEnd ? source[decimal.end] : 0
        if !cannotBeIdentStart(next) {
            return .error
        }
        let value = facade.parseDoubleFromDecimalDigits(decimal.mantissa, decimal.exponent, decimal.digitCount)
        data.doubleValue = value
        code = decimal.end
        current = next
        if integerEnd < codeEnd && source[integerEnd] == ascii(".") {
            return .double
        }
        return tokenTypeForIntegerLikeToken(value)
    }

    @inline(never)
    mutating func scanDecimalArrayElementFollowedByComma(
        _ value: inout Double,
        _ start: Int,
        _ integerEnd: Int,
        _ integer: UInt64,
        _ facade: inout JSC.JSParseFacade
    ) -> TokenType {
        guard let decimal = scanDecimalNumber(.allowsEmpty, start, integerEnd, integer),
            decimal.end < codeEnd, source[decimal.end] == ascii(",")
        else {
            return .error
        }
        value = facade.parseDoubleFromDecimalDigits(decimal.mantissa, decimal.exponent, decimal.digitCount)
        code = decimal.end + 1
        reloadCurrent()
        hasLineTerminatorBeforeToken = false
        if source[integerEnd] == ascii(".") {
            return .double
        }
        return tokenTypeForIntegerLikeToken(value)
    }

    // Finishes scanning a number without a sign whose integer part, `start..<integerEnd`, has the value `integer`, rather
    // than having the double parser scan it again from the start. The integer part may be empty, as in ".5". Returns nil
    // for more than 19 significant digits, and for every syntax error. Scanning stops at the first character that cannot
    // continue the number, so the caller must check what follows it.
    private func scanDecimalNumber(
        _ fractionSyntax: DecimalFractionSyntax,
        _ start: Int,
        _ integerEnd: Int,
        _ integer: UInt64
    )
        -> ScannedDecimalNumber?
    {
        let integerDigits = integerEnd - start
        if integerDigits > maxMantissaDigitsForDecimalNumber {
            return nil
        }

        var mantissa = integer
        var cursor = integerEnd
        var fractionStart = integerEnd
        if cursor < codeEnd && source[cursor] == ascii(".") {
            cursor += 1
            fractionStart = cursor
            while cursor < codeEnd && isASCIIDigit(source[cursor]) {
                mantissa = mantissa &* 10 &+ UInt64(source[cursor] &- 0x30)
                cursor += 1
            }
            if cursor == fractionStart && (fractionSyntax == .requiresDigit || integerDigits == 0) {
                return nil
            }
        }
        let fractionDigits = cursor - fractionStart
        var exponent = -Int64(fractionDigits)
        if cursor < codeEnd && (source[cursor] == ascii("e") || source[cursor] == ascii("E")) {
            cursor += 1
            var negativeExponent = false
            if cursor < codeEnd && (source[cursor] == ascii("+") || source[cursor] == ascii("-")) {
                negativeExponent = source[cursor] == ascii("-")
                cursor += 1
            }
            if cursor >= codeEnd || !isASCIIDigit(source[cursor]) {
                return nil
            }
            // An exponent this large gives zero or infinity, unless as many leading zeros in the fraction offset it,
            // so it is left to the double parser.
            let maxExplicitExponent: Int64 = 100000
            var explicitExponent: Int64 = 0
            while cursor < codeEnd && isASCIIDigit(source[cursor]) {
                explicitExponent = explicitExponent * 10 + Int64(source[cursor] &- 0x30)
                if explicitExponent >= maxExplicitExponent {
                    return nil
                }
                cursor += 1
            }
            exponent += negativeExponent ? -explicitExponent : explicitExponent
        }

        var digitCount = integerDigits + fractionDigits
        if digitCount > maxMantissaDigitsForDecimalNumber {
            // An integer part of 0 and the zeros after it are not significant, and add nothing to the mantissa.
            if integer != 0 {
                return nil
            }
            var firstSignificant = fractionStart
            while firstSignificant < cursor && source[firstSignificant] == ascii("0") {
                firstSignificant += 1
            }
            digitCount = fractionStart + fractionDigits - firstSignificant
            if digitCount > maxMantissaDigitsForDecimalNumber {
                return nil
            }
        }
        return ScannedDecimalNumber(end: cursor, mantissa: mantissa, exponent: exponent, digitCount: digitCount)
    }
}
