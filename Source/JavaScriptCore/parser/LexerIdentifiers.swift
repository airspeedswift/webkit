//  Copyright (C) 1999-2000 Harri Porten (porten@kde.org)
//  Copyright (C) 2002-2023 Apple Inc. All rights reserved.
//  Copyright (C) 2010 Zoltan Herczeg (zherczeg@inf.u-szeged.hu)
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

// Lexer<T>::parseIdentifier (both widths), parseIdentifierSlowCase and the identifier case of fillBuffer, from
// Lexer.cpp. One generic body serves both widths: the 8-bit path's builtin names (`@name`, `@@name`) are gated on
// Unit.bitWidth == 8, as the 16-bit C++ asserts there are none. parseUnicodeEscape is in another file.
//
// Differences from the C++, none visible in the result:
//  - The SIMD scan is a scalar loop. It stops at the first character that is not [A-Za-z0-9$_], and the scalar
//    fallback loop that follows it continues over every identifier part, so the loop here (isIdentPart at 8 bits,
//    isSingleCharacterIdentPart at 16) stops at the same place.
//  - isSafeBuiltinIdentifier is `true` in the C++ without ASSERT_ENABLED (Lexer.h), so its check is omitted, and so is
//    the store of undefinedPrivateName that the C++ overwrites on the next line.
//  - A keyword is looked up by the identifier's characters (keywordToken) instead of by the Identifier (mainTable.entry).
//
// Nothing here is `unsafe`: every read of the source is a `Span` subscript.

extension Lexer {
    /// Lexer<T>::parseIdentifier: the identifier, keyword or private name at the cursor.
    mutating func parseIdentifier(
        _ data: inout TokenData,
        _ lexerFlags: LexerFlags,
        _ strictMode: Bool,
        buildIdentifiers: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> TokenType {
        data.escaped = false
        let remaining = codeEnd - code
        let ignoreReservedWords = lexerFlags.contains(.ignoreReservedWords)
        if remaining >= maxTokenLength && !ignoreReservedWords {
            if let keyword = keywordAtCursor() {
                code += keyword.length
                reloadCurrent()
                if buildIdentifiers {
                    data.ident = facade.wellKnownIdentifier(keyword.name)
                }
                return keyword.type == .reservedIfStrict && !strictMode ? .identifier : keyword.type
            }
        }

        let isPrivateName = current == ascii("#")
        let isBuiltinName = Unit.bitWidth == 8 && current == ascii("@") && parsingBuiltinFunction
        var isWellKnownSymbol = false
        if isBuiltinName {
            shift()
            if current == ascii("@") {
                isWellKnownSymbol = true
                shift()
            }
        }

        let identifierStart = code
        if isPrivateName {
            shift()
        }

        var orAllChars: UInt32 = 0
        if Unit.bitWidth == 8 {
            // On a local index, written back once: `source` ends at `codeEnd`, so the one unsigned comparison is the end
            // test and the bounds check, and `index` cannot overflow.
            var index = code
            while UInt(bitPattern: index) < UInt(bitPattern: source.count) && isIdentPart(UInt32(source[index])) {
                index &+= 1
            }
            code = index
            reloadCurrent()
            if current == ascii("\\") {
                return parseIdentifierSlowCase(
                    &data,
                    lexerFlags,
                    strictMode,
                    identifierStart,
                    buildIdentifiers: buildIdentifiers,
                    &facade
                )
            }
        } else {
            var index = code
            while UInt(bitPattern: index) < UInt(bitPattern: source.count) && isSingleCharacterIdentPart(source[index]) {
                orAllChars |= UInt32(source[index])
                index &+= 1
            }
            code = index
            reloadCurrent()
            if isSurrogate(UInt32(current)) || current == ascii("\\") {
                return parseIdentifierSlowCase(
                    &data,
                    lexerFlags,
                    strictMode,
                    identifierStart,
                    buildIdentifiers: buildIdentifiers,
                    &facade
                )
            }
        }

        if buildIdentifiers || (Unit.bitWidth == 8 && parsingBuiltinFunction) {
            let characters = source.extracting(identifierStart..<code)
            if isBuiltinName {
                data.ident = Unit.makeBuiltinIdentifier(characters, isWellKnownSymbol, &facade)
            } else if orAllChars & ~0xFF == 0 {
                data.ident = Unit.makeLatin1Identifier(characters, &facade)
            } else {
                data.ident = Unit.makeIdentifier(characters, &facade)
            }
        } else {
            data.ident = JSC.JSParseIdentifier()
        }

        let identType = isPrivateName ? TokenType.privateName : TokenType.identifier
        if remaining < maxTokenLength && !ignoreReservedWords && !isBuiltinName && !isPrivateName {
            precondition(buildIdentifiers)
            guard let token = keywordToken(of: source.extracting(identifierStart..<code)) else {
                return identType
            }
            return token != .reservedIfStrict || strictMode ? token : identType
        }
        return identType
    }

    // Lexer<T>::parseIdentifierSlowCase: an identifier with a `\u` escape or a surrogate pair, from `identifierStart`
    // to the cursor already scanned. Collects its characters in `buffer16`.
    private mutating func parseIdentifierSlowCase(
        _ data: inout TokenData,
        _ lexerFlags: LexerFlags,
        _ strictMode: Bool,
        _ start: Int,
        buildIdentifiers: Bool,
        _ facade: inout JSC.JSParseFacade
    ) -> TokenType {
        var identifierStart = start
        var identCharsStart = identifierStart
        let isPrivateName = source[identifierStart] == ascii("#")
        if isPrivateName {
            identCharsStart += 1
        }
        let identType = isPrivateName ? TokenType.privateName : TokenType.identifier

        var type = fillIdentifierBuffer(
            &data,
            &identifierStart,
            identType,
            isStart: identCharsStart == code,
            buildIdentifiers: buildIdentifiers
        )
        if type.canBeError {
            return type
        }

        while true {
            if isSingleCharacterIdentPart(current) {
                shift()
                continue
            }
            if !isSurrogate(UInt32(current)) && current != ascii("\\") {
                break
            }
            type = fillIdentifierBuffer(
                &data,
                &identifierStart,
                identType,
                isStart: false,
                buildIdentifiers: buildIdentifiers
            )
            if type.canBeError {
                return type
            }
        }

        if buildIdentifiers {
            if identifierStart != code {
                append16(identifierStart, code)
            }
            data.ident = UInt16.makeIdentifier(buffer16.span, &facade)
        } else {
            data.ident = JSC.JSParseIdentifier()
        }

        var keyword: TokenType?
        if !lexerFlags.contains(.ignoreReservedWords) {
            precondition(buildIdentifiers)
            keyword = keywordToken(of: buffer16.span)
        }
        buffer16.removeAll()

        if let token = keyword, token != .reservedIfStrict || strictMode {
            return .escapedKeyword
        }
        return identType
    }

    /// parseIdentifierSlowCase's fillBuffer: flushes the characters from `identifierStart` to the cursor to
    /// `buffer16`, then consumes the `\u` escape or surrogate pair at the cursor.
    private mutating func fillIdentifierBuffer(
        _ data: inout TokenData,
        _ identifierStart: inout Int,
        _ identType: TokenType,
        isStart: Bool,
        buildIdentifiers: Bool
    ) -> TokenType {
        if identifierStart != code {
            append16(identifierStart, code)
        }

        if current == ascii("\\") {
            data.escaped = true
            shift()
            if current != ascii("u") {
                return atEnd() ? .unterminatedIdentifierEscapeError : .invalidIdentifierEscapeError
            }
            shift()
            let character = parseUnicodeEscape()
            guard case .value(let codePoint) = character else {
                if case .incomplete = character {
                    return .unterminatedIdentifierUnicodeEscapeError
                }
                return .invalidIdentifierUnicodeEscapeError
            }
            if isStart ? !isIdentStart(codePoint) : !isIdentPart(codePoint) {
                return .invalidIdentifierUnicodeEscapeError
            }
            if buildIdentifiers {
                recordUnicodeCodePoint(codePoint)
            }
            identifierStart = code
            return identType
        }

        if !isSurrogateLead(UInt32(current)) {
            return .invalidUnicodeEncodingError
        }
        let codePoint = currentCodePoint()
        if codePoint == Self.errorCodePoint {
            return .invalidUnicodeEncodingError
        }
        if isStart ? !isNonLatin1IdentStart(codePoint) : !isNonLatin1IdentPart(codePoint) {
            return .invalidIdentifierUnicodeError
        }
        append16(code, code + 2)
        shift()
        shift()
        identifierStart = code
        return identType
    }
}
