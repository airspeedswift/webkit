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

struct LexerFlags: OptionSet {
    let rawValue: UInt8

    static let ignoreReservedWords = LexerFlags(rawValue: 1 << 0)
    static let dontBuildStrings = LexerFlags(rawValue: 1 << 1)
    static let dontBuildKeywords = LexerFlags(rawValue: 1 << 2)
}

enum RawStringsBuildMode {
    case buildRawStrings
    case dontBuildRawStrings
}

// What the lexer reports for an error, in the order the C++ lexer's message is assembled. The parser appends it to the
// facade's message with `appendErrorMessage`.
enum LexerErrorMessage {
    case none
    case text(Swift.String)
    case unterminatedRegularExpression(start: Int, end: Int)
    case invalidRegularExpressionFlag(start: Int, end: Int, codePoint: UInt32)
}

enum NumberParseResult {
    case number(Double)
    case bigInt(JSC.JSParseIdentifier)
}

enum StringParseResult {
    case parsedSuccessfully
    case unterminated
    case cannotBeParsed
}

@inline(always)
func ascii<Unit: FixedWidthInteger>(_ scalar: Unicode.Scalar) -> Unit {
    Unit(truncatingIfNeeded: scalar.value)
}

func textPosition(_ offset: Int) -> JSC.JSTextPosition {
    var position = JSC.JSTextPosition()
    position.offset = Int32(truncatingIfNeeded: offset)
    return position
}

/// Integer for a finite whole value that the saturating conversion to Int64 (ARM64's) reproduces, Double otherwise.
func tokenTypeForIntegerLikeToken(_ value: Double) -> TokenType {
    if value == 0 && value.sign == .minus {
        return .double
    }
    let truncated: Int64
    if value.isNaN {
        truncated = 0
    } else if value >= 9223372036854775808.0 {
        truncated = Int64.max
    } else if value <= -9223372036854775808.0 {
        truncated = Int64.min
    } else {
        truncated = Int64(value)
    }
    return Double(truncated) == value ? .integer : .double
}

/// The lexer, over the characters of the whole source provider. `code` is an index into `source` and `codeEnd` the end
/// of the range being lexed, so every read of the source is bounds-checked against the provider.
struct Lexer<Unit: LexerCharacter>: ~Copyable, ~Escapable {
    let source: Span<Unit>
    var code: Int
    let codeEnd: Int
    var current: Unit
    var hasLineTerminatorBeforeToken = false
    var atLineStart = true
    let parsingBuiltinFunction: Bool
    var buffer8 = UniqueArray<UInt8>()
    var buffer16 = UniqueArray<UInt16>()
    var bufferForRawTemplateString16 = UniqueArray<UInt16>()
    var isReparsingFunction = false
    var error = false
    var errorMessage = LexerErrorMessage.none
    var sourceURLDirective = JSC.JSParseExtent()
    var sourceMappingURLDirective = JSC.JSParseExtent()
    let scriptMode: JSC.JSParserScriptMode

    static var initialReadBufferCapacity: Int { 32 }
    // The limit is 1 << (52 - 1) = 2251799813685248
    static var numberOfDigitsForSafeInt52: Int { 15 }

    @_lifetime(copy source)
    init(source: Span<Unit>, modes: JSC.JSParseModes) {
        // The span ends at the end of the range being lexed, so one unsigned comparison with its count bounds every read.
        let end = Int(modes.endOffset)
        self.source = source.extracting(first: end)
        parsingBuiltinFunction = modes.builtinMode == .Builtin || modes.exposePrivateIdentifiers
        scriptMode = modes.scriptMode
        code = Int(modes.startOffset)
        codeEnd = end
        current = self.source.count > code && code >= 0 ? self.source[code] : 0
        buffer8.reserveCapacity(Self.initialReadBufferCapacity)
        buffer16.reserveCapacity(Self.initialReadBufferCapacity)
        bufferForRawTemplateString16.reserveCapacity(Self.initialReadBufferCapacity)
    }

    // MARK: Cursor

    var currentOffset: Int { code }
    var currentPosition: JSC.JSTextPosition { textPosition(code) }
    var codeLength: Int { codeEnd }
    var nextCharacterIsCommaOrCloseBracket: Bool { current == ascii(",") || current == ascii("]") }

    @inline(always)
    mutating func shift() {
        // `code` never exceeds `source.count` (<= Int.max), so the increment cannot overflow.
        code &+= 1
        current = character(at: code)
    }

    /// The character at `index`, or 0 outside `0..<codeEnd`. `source` ends at `codeEnd`, so the one unsigned comparison
    /// is both the range test and the span's bounds check.
    @inline(always)
    func character(at index: Int) -> Unit {
        UInt(bitPattern: index) < UInt(bitPattern: source.count) ? source[index] : 0
    }

    /// Sets `current` from `code`, after the cursor was moved by assignment.
    @inline(always)
    mutating func reloadCurrent() {
        current = character(at: code)
    }

    @inline(always)
    func atEnd() -> Bool {
        current == 0 && code == codeEnd
    }

    /// The character `offset` (1 to 4) places ahead, or 0 past the end.
    @inline(always)
    func peek(_ offset: Int) -> Unit {
        character(at: code &+ offset)
    }

    mutating func shiftLineTerminator() {
        let previous = current
        shift()
        if isCRLFPair(previous, current) {
            shift()
        }
    }

    @inline(always)
    mutating func skipWhitespace() {
        var index = code
        while UInt(bitPattern: index) < UInt(bitPattern: source.count) && isWhiteSpace(source[index]) {
            index &+= 1
        }
        if index != code {
            code = index
            reloadCurrent()
        }
    }

    // Moves the cursor to `offset`, which must be within the source, clearing the error, as Lexer.h's setOffset does. The
    // bounds check on `source` stops an offset the parser did not get from the lexer.
    mutating func setOffset(_ offset: Int) {
        error = false
        errorMessage = .none
        code = offset
        buffer8.removeAll()
        buffer16.removeAll()
        reloadCurrent()
    }

    mutating func clearErrorCodeAndBuffers() {
        error = false
        errorMessage = .none
        buffer8.removeAll()
        buffer16.removeAll()
    }

    mutating func clear() {
        buffer8 = UniqueArray<UInt8>()
        buffer16 = UniqueArray<UInt16>()
        bufferForRawTemplateString16 = UniqueArray<UInt16>()
        isReparsingFunction = false
    }

    var sawError: Bool { error }
    mutating func setSawError(_ sawError: Bool) { error = sawError }
    mutating func setErrorMessage(_ message: LexerErrorMessage) { errorMessage = message }
    mutating func setIsReparsingFunction() { isReparsingFunction = true }
    mutating func setHasLineTerminatorBeforeToken(_ terminator: Bool) { hasLineTerminatorBeforeToken = terminator }

    /// What the parser's LexerState holds of the lexer: Parser.h's restoreLexerState calls setOffset (which clears the
    /// error) and setHasLineTerminatorBeforeToken, and nothing else (`atLineStart` is not restored, as in the C++).
    struct SavePoint {
        var offset: Int
        var hasLineTerminatorBeforeToken: Bool
    }

    func savePoint() -> SavePoint {
        SavePoint(offset: code, hasLineTerminatorBeforeToken: hasLineTerminatorBeforeToken)
    }

    mutating func restore(_ savePoint: SavePoint) {
        setOffset(savePoint.offset)
        hasLineTerminatorBeforeToken = savePoint.hasLineTerminatorBeforeToken
    }

    /// The characters of the token that starts at `start` and ends at `end` (Lexer.h's getToken).
    @_lifetime(borrow self)
    func tokenCharacters(_ start: Int, _ end: Int) -> Span<Unit> {
        source.extracting(start..<end)
    }

    /// Appends the lexer's error message to the facade's.
    func appendErrorMessage(_ facade: inout JSC.JSParseFacade) {
        switch errorMessage {
        case .none:
            break
        case .text(let text):
            appendErrorText(text, &facade)
        case .unterminatedRegularExpression(let start, let end):
            appendErrorText("Unterminated regular expression literal '", &facade)
            Unit.appendErrorCharacters(tokenCharacters(start, end), &facade)
            appendErrorText("'", &facade)
        case .invalidRegularExpressionFlag(let start, let end, let codePoint):
            appendErrorText("Invalid non-latin character in RexExp literal's flags '", &facade)
            Unit.appendErrorCharacters(tokenCharacters(start, end), &facade)
            if let scalar = Unicode.Scalar(codePoint) {
                let units = Array(Swift.String(Character(scalar)).utf16)
                facade.appendErrorCharacters16(units.span)
            } else {
                appendErrorText("`invalid unicode character`", &facade)
            }
            appendErrorText("'", &facade)
        }
    }

    private func appendErrorText(_ text: Swift.String, _ facade: inout JSC.JSParseFacade) {
        facade.appendErrorCharacters8(text.utf8.span)
    }

    func invalidCharacterMessage() -> LexerErrorMessage {
        let text: Swift.String
        switch UInt32(current) {
        case 0: text = "Invalid character: '\\0'"
        case 10: text = "Invalid character: '\\n'"
        case 11: text = "Invalid character: '\\v'"
        case 13: text = "Invalid character: '\\r'"
        case 35: text = "Invalid character: '#'"
        case 64: text = "Invalid character: '@'"
        case 96: text = "Invalid character: '`'"
        default:
            let digits = Swift.String(UInt32(current), radix: 16)
            text = "Invalid character '\\u" + Swift.String(repeating: "0", count: max(0, 4 - digits.count)) + digits + "'"
        }
        return .text(text)
    }

    // MARK: Code points

    /// ICU's U16_GET at `index`, reading forward only and not past `codeEnd`.
    func codePoint(at index: Int) -> UInt32 {
        let unit = UInt32(source[index])
        if Unit.bitWidth > 8 && isSurrogate(unit) && isSurrogateLead(unit) && index + 1 != codeEnd {
            let next = UInt32(source[index + 1])
            if lexerIsTrailSurrogate(next) {
                return supplementaryCodePoint(unit, next)
            }
        }
        return unit
    }

    static var errorCodePoint: UInt32 { 0xFFFF_FFFF }

    func currentCodePoint() -> UInt32 {
        if Unit.bitWidth == 8 {
            return UInt32(current)
        }
        let unit = UInt32(current)
        if !isSurrogate(unit) {
            return unit
        }
        let trail = UInt32(peek(1))
        // U16_IS_SURROGATE_TRAIL tests one bit, so a lead followed by any unit with bit 0x400 set is taken as a pair.
        if !lexerIsLeadSurrogate(unit) || !isSurrogateTrail(trail) {
            return Self.errorCodePoint
        }
        return supplementaryCodePoint(unit, trail)
    }

    // MARK: Recording

    @inline(always)
    mutating func record8(_ character: UInt8) {
        buffer8.append(character)
    }

    @inline(always)
    mutating func record16(_ character: UInt16) {
        buffer16.append(character)
    }

    mutating func recordUnicodeCodePoint(_ codePoint: UInt32) {
        if codePoint < 0x10000 {
            record16(UInt16(truncatingIfNeeded: codePoint))
        } else {
            record16(UInt16(truncatingIfNeeded: 0xD7C0 &+ (codePoint >> 10)))
            record16(UInt16(truncatingIfNeeded: 0xDC00 | (codePoint & 0x3FF)))
        }
    }

    /// Appends source characters that are all Latin-1 to the 8-bit buffer.
    mutating func append8(_ start: Int, _ end: Int) {
        Unit.appendLatin1(source.extracting(start..<end), to: &buffer8)
    }

    mutating func append16(_ start: Int, _ end: Int) {
        Unit.append(source.extracting(start..<end), to: &buffer16)
    }

    // MARK: Identifiers

    @inline(always)
    func makeIdentifier(_ start: Int, _ end: Int, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseIdentifier {
        Unit.makeIdentifier(source.extracting(start..<end), &facade)
    }

    // MARK: Tokens

    @inline(always)
    mutating func lex(
        _ token: inout Token,
        _ flags: LexerFlags,
        _ strictMode: Bool,
        _ facade: inout JSC.JSParseFacade
    )
        -> TokenType
    {
        hasLineTerminatorBeforeToken = false
        return lexWithoutClearingLineTerminator(&token, flags, strictMode, &facade)
    }

    func nextTokenIsColon() -> Bool {
        var index = code
        while index < codeEnd && (isWhiteSpace(source[index]) || isLineTerminator(source[index])) {
            index += 1
        }
        return index < codeEnd && source[index] == ascii(":")
    }

    @inline(always)
    func isRestrictedKeyword(_ token: TokenType) -> Bool {
        token == .continueKeyword || token == .breakKeyword || token == .returnKeyword || token == .throwKeyword
    }

    @inline(always)
    func fillTokenInfo(_ token: inout Token) {
        token.endPosition = currentPosition
    }

    func fillTokenInfo(_ token: inout Token, _ endPosition: JSC.JSTextPosition) {
        token.endPosition = endPosition
    }

    mutating func returnError(_ type: TokenType, _ token: inout Token) -> TokenType {
        error = true
        fillTokenInfo(&token)
        precondition(type.canBeError)
        return type
    }

    /// The character type of the cursor, for the main dispatch: the table's for a Latin-1 character, and for another
    /// the identifier start, line terminator or invalid character it is.
    @inline(always)
    private func dispatchType() -> CharacterType {
        if isLatin1(current) {
            return typeOfLatin1Character(UInt8(truncatingIfNeeded: current))
        }
        if isNonLatin1IdentStart(codePoint(at: code)) {
            return .nonLatin1IdentifierStart
        }
        if isLineTerminator(current) {
            return .lineTerminator
        }
        return .invalid
    }

    mutating func lexWithoutClearingLineTerminator(
        _ tokenRecord: inout Token,
        _ flags: LexerFlags,
        _ strictMode: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> TokenType {
        var lexerFlags = flags
        var token = TokenType.error

        start: while true {
            skipWhitespace()
            tokenRecord.startPosition = currentPosition

            switch dispatchType() {
            case .greater:
                shift()
                if current == ascii(">") {
                    shift()
                    if current == ascii(">") {
                        shift()
                        if current == ascii("=") {
                            shift()
                            token = .urShiftEqual
                        } else {
                            token = .urShift
                        }
                    } else if current == ascii("=") {
                        shift()
                        token = .rShiftEqual
                    } else {
                        token = .rShift
                    }
                } else if current == ascii("=") {
                    shift()
                    token = .ge
                } else {
                    token = .gt
                }

            case .equal:
                if peek(1) == ascii(">") {
                    token = .arrowFunction
                    shift()
                    shift()
                    break
                }
                shift()
                if current == ascii("=") {
                    shift()
                    if current == ascii("=") {
                        shift()
                        token = .strEq
                    } else {
                        token = .eqEq
                    }
                } else {
                    token = .equal
                }

            case .less:
                shift()
                if current == ascii("!") && peek(1) == ascii("-") && peek(2) == ascii("-") && scriptMode == .Classic {
                    // <!-- marks the beginning of a line comment (for www usage)
                    if let result = scanSingleLineComment(&tokenRecord, checkForDirectives: false) {
                        return result
                    }
                    continue start
                }
                if current == ascii("<") {
                    shift()
                    if current == ascii("=") {
                        shift()
                        token = .lShiftEqual
                    } else {
                        token = .lShift
                    }
                } else if current == ascii("=") {
                    shift()
                    token = .le
                } else {
                    token = .lt
                }

            case .exclamationMark:
                shift()
                if current == ascii("=") {
                    shift()
                    if current == ascii("=") {
                        shift()
                        token = .strNEq
                    } else {
                        token = .ne
                    }
                } else {
                    token = .exclamation
                }

            case .add:
                shift()
                if current == ascii("+") {
                    shift()
                    token = !hasLineTerminatorBeforeToken ? .plusPlus : .autoPlusPlus
                } else if current == ascii("=") {
                    shift()
                    token = .plusEqual
                } else {
                    token = .plus
                }

            case .sub:
                shift()
                if current == ascii("-") {
                    shift()
                    if (atLineStart || hasLineTerminatorBeforeToken) && current == ascii(">") && scriptMode == .Classic {
                        shift()
                        if let result = scanSingleLineComment(&tokenRecord, checkForDirectives: false) {
                            return result
                        }
                        continue start
                    }
                    token = !hasLineTerminatorBeforeToken ? .minusMinus : .autoMinusMinus
                } else if current == ascii("=") {
                    shift()
                    token = .minusEqual
                } else {
                    token = .minus
                }

            case .multiply:
                shift()
                if current == ascii("=") {
                    shift()
                    token = .multEqual
                } else if current == ascii("*") {
                    shift()
                    if current == ascii("=") {
                        shift()
                        token = .powEqual
                    } else {
                        token = .pow
                    }
                } else {
                    token = .times
                }

            case .slash:
                shift()
                if current == ascii("/") {
                    shift()
                    if let result = scanSingleLineComment(&tokenRecord, checkForDirectives: true) {
                        return result
                    }
                    continue start
                }
                if current == ascii("*") {
                    shift()
                    if parseMultilineComment() {
                        continue start
                    }
                    errorMessage = .text("Multiline comment was not closed properly")
                    return returnError(.unterminatedMultilineCommentError, &tokenRecord)
                }
                if current == ascii("=") {
                    shift()
                    token = .divEqual
                } else {
                    token = .divide
                }

            case .and:
                shift()
                if current == ascii("&") {
                    shift()
                    if current == ascii("=") {
                        shift()
                        token = .andEqual
                    } else {
                        token = .and
                    }
                } else if current == ascii("=") {
                    shift()
                    token = .bitAndEqual
                } else {
                    token = .bitAnd
                }

            case .xor:
                shift()
                if current == ascii("=") {
                    shift()
                    token = .bitXorEqual
                } else {
                    token = .bitXor
                }

            case .modulo:
                shift()
                if current == ascii("=") {
                    shift()
                    token = .modEqual
                } else {
                    token = .mod
                }

            case .or:
                shift()
                if current == ascii("=") {
                    shift()
                    token = .bitOrEqual
                } else if current == ascii("|") {
                    shift()
                    if current == ascii("=") {
                        shift()
                        token = .orEqual
                    } else {
                        token = .or
                    }
                } else {
                    token = .bitOr
                }

            case .openParen:
                token = .openParen
                shift()

            case .closeParen:
                token = .closeParen
                shift()

            case .openBracket:
                token = .openBracket
                shift()

            case .closeBracket:
                token = .closeBracket
                shift()

            case .comma:
                token = .comma
                shift()

            case .colon:
                token = .colon
                shift()

            case .question:
                shift()
                if current == ascii("?") {
                    shift()
                    if current == ascii("=") {
                        shift()
                        token = .coalesceEqual
                    } else {
                        token = .coalesce
                    }
                } else if current == ascii(".") && !isASCIIDigit(peek(1)) {
                    shift()
                    token = .questionDot
                } else {
                    token = .question
                }

            case .tilde:
                token = .tilde
                shift()

            case .semicolon:
                shift()
                token = .semicolon

            case .backQuote:
                shift()
                token = .backQuote

            case .openBrace:
                shift()
                token = .openBrace

            case .closeBrace:
                shift()
                token = .closeBrace

            case .dot:
                shift()
                if !isASCIIDigit(current) {
                    if current == ascii(".") && peek(1) == ascii(".") {
                        shift()
                        shift()
                        token = .dotDotDot
                    } else {
                        token = .dot
                    }
                    break
                }
                token = lexNumberAfterDot(&tokenRecord.data, &facade)
                if token.canBeError {
                    return returnError(token, &tokenRecord)
                }

            case .zero, .number:
                token = lexNumber(&tokenRecord.data, strictMode, &facade)
                if token.canBeError {
                    return returnError(token, &tokenRecord)
                }

            case .quote:
                let result =
                    lexerFlags.contains(.dontBuildStrings)
                    ? parseString(&tokenRecord.data, strictMode, buildStrings: false, &facade)
                    : parseString(&tokenRecord.data, strictMode, buildStrings: true, &facade)
                if result != .parsedSuccessfully {
                    token = result == .unterminated ? .unterminatedStringLiteralError : .invalidStringLiteralError
                    error = true
                    fillTokenInfo(&tokenRecord)
                    return token
                }
                shift()
                atLineStart = false
                fillTokenInfo(&tokenRecord)
                return .string

            case .latin1IdentifierStart, .whiteSpace, .nonLatin1IdentifierStart, .backSlash:
                token = lexIdentifierStartingAtCursor(&tokenRecord.data, lexerFlags, strictMode, &facade)

            case .lineTerminator:
                shiftLineTerminator()
                atLineStart = true
                hasLineTerminatorBeforeToken = true
                continue start

            case .hash:
                // Hashbang is only permitted at the start of the source text.
                let next = peek(1)
                if next == ascii("!") && currentOffset == 0 {
                    shift()
                    shift()
                    if let result = scanSingleLineComment(&tokenRecord, checkForDirectives: false) {
                        return result
                    }
                    continue start
                }

                let isValidPrivateName: Bool
                if isLatin1(next) {
                    isValidPrivateName =
                        typeOfLatin1Character(UInt8(truncatingIfNeeded: next)) == .latin1IdentifierStart || next == ascii("\\")
                } else {
                    isValidPrivateName = isNonLatin1IdentStart(codePoint(at: code + 1))
                }
                if !isValidPrivateName {
                    errorMessage = invalidCharacterMessage()
                    return returnError(.error, &tokenRecord)
                }
                lexerFlags.remove(.dontBuildKeywords)
                token = lexIdentifierStartingAtCursor(&tokenRecord.data, lexerFlags, strictMode, &facade)

            case .privateIdentifierStart:
                if !parsingBuiltinFunction {
                    errorMessage = invalidCharacterMessage()
                    return returnError(.error, &tokenRecord)
                }
                token = lexIdentifierStartingAtCursor(&tokenRecord.data, lexerFlags, strictMode, &facade)

            case .otherIdentifierPart:
                errorMessage = invalidCharacterMessage()
                return returnError(.error, &tokenRecord)

            case .invalid:
                if current == 0 && atEnd() {
                    fillTokenInfo(&tokenRecord)
                    return .eof
                }
                errorMessage = invalidCharacterMessage()
                return returnError(.error, &tokenRecord)
            }

            atLineStart = false
            fillTokenInfo(&tokenRecord)
            return token
        }
    }

    /// An identifier, keyword or private name at the cursor, or a one-character identifier when the next character ends it.
    private mutating func lexIdentifierStartingAtCursor(
        _ data: inout TokenData,
        _ lexerFlags: LexerFlags,
        _ strictMode: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> TokenType {
        // One-character identifiers are frequent in minified sources.
        if dispatchType() == .latin1IdentifierStart {
            let next = peek(1)
            // This quickly detects that the next character is neither an identifier part nor a back-slash.
            if isLatin1(next) && typeOfLatin1Character(UInt8(truncatingIfNeeded: next)) > .backSlash {
                let start = code
                shift()
                data.ident =
                    lexerFlags.contains(.dontBuildKeywords) ? JSC.JSParseIdentifier() : makeIdentifier(start, start + 1, &facade)
                return .identifier
            }
        }
        return lexerFlags.contains(.dontBuildKeywords)
            ? parseIdentifier(&data, lexerFlags, strictMode, buildIdentifiers: false, &facade)
            : parseIdentifier(&data, lexerFlags, strictMode, buildIdentifiers: true, &facade)
    }

    // Consumes a decimal literal or `null` immediately followed by ',' (including the ',') and returns the literal's
    // token type. Otherwise consumes nothing and returns the error token.
    @inline(always)
    mutating func scanSimpleArrayElementFollowedByComma(_ value: inout Double, _ facade: inout JSC.JSParseFacade) -> TokenType {
        let start = code
        var pointer = start
        let type: TokenType
        if pointer < codeEnd && isASCIIDigit(source[pointer]) {
            var result = UInt64(source[pointer] &- 0x30)
            pointer += 1
            if result != 0 {
                while pointer < codeEnd && isASCIIDigit(source[pointer]) {
                    result = result &* 10 &+ UInt64(source[pointer] &- 0x30)
                    pointer += 1
                }
            }
            if pointer - start > Self.numberOfDigitsForSafeInt52
                || (pointer < codeEnd && (source[pointer] == ascii(".") || isASCIIAlphaCaselessEqual(source[pointer], 0x65)))
            {
                return scanDecimalArrayElementFollowedByComma(&value, start, pointer, result, &facade)
            }
            value = Double(result)
            type = .integer
        } else if codeEnd - pointer >= 2 && source[pointer] == ascii(".") && isASCIIDigit(source[pointer + 1]) {
            return scanDecimalArrayElementFollowedByComma(&value, start, start, 0, &facade)
        } else if codeEnd - pointer >= 4 && source[pointer] == ascii("n") && source[pointer + 1] == ascii("u")
            && source[pointer + 2] == ascii("l") && source[pointer + 3] == ascii("l")
        {
            pointer += 4
            type = .nullKeyword
        } else {
            return .error
        }

        if pointer >= codeEnd || source[pointer] != ascii(",") {
            return .error
        }

        code = pointer + 1
        reloadCurrent()
        hasLineTerminatorBeforeToken = false
        return type
    }
}
