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

// The comments, the sourceURL and sourceMappingURL directives, regular expression and template string rescans: the
// parts of Lexer.cpp that follow parseCommentDirective, scanSingleLineComment, scanRegExp and scanTemplateString.
//
// Nothing here is `unsafe`: every read of the source is a `Span` subscript, checked against the provider's length. The
// SIMD scans of Lexer.cpp (SIMD::find) are plain loops that stop at the same characters, so a character the C++ stops at
// is a character these stop at (parseCommentDirectiveValue, F4, has the one set both widths share).

extension Lexer {
    // Lexer.cpp's parseMultilineComment: true when the comment closed. A line terminator inside sets
    // `hasLineTerminatorBeforeToken`.
    @inline(always)
    mutating func parseMultilineComment() -> Bool {
        while true {
            while current == ascii("*") {
                shift()
                if current == ascii("/") {
                    shift()
                    return true
                }
            }

            if atEnd() {
                return false
            }

            if isLineTerminator(current) {
                shiftLineTerminator()
                hasLineTerminatorBeforeToken = true
            } else {
                shift()
                // Skip the plain characters up to the next `*`, line terminator or the end on a local index.
                var index = code
                while UInt(bitPattern: index) < UInt(bitPattern: source.count)
                    && source[index] != ascii("*") && !isLineTerminator(source[index])
                {
                    index &+= 1
                }
                code = index
                reloadCurrent()
            }
        }
    }

    // Consumes `text` as far as it matches, and reports whether all of it did. A failed match keeps the prefix it
    // consumed (F4: `consume("source")` on "sourc" and `consume("URL=")` on "UR").
    private mutating func consume(_ text: Swift.String) -> Bool {
        let bytes = text.utf8Span.span
        for index in bytes.indices {
            if current != Unit(truncatingIfNeeded: bytes[index]) {
                return false
            }
            shift()
        }
        return true
    }

    mutating func parseCommentDirective() {
        // sourceURL and sourceMappingURL directives.
        if !consume("source") {
            return
        }

        if consume("URL=") {
            sourceURLDirective = parseCommentDirectiveValue()
            return
        }

        if consume("MappingURL=") {
            sourceMappingURLDirective = parseCommentDirectiveValue()
            return
        }
    }

    // The directive's value as a range of the source, or the absent extent when something other than white space follows
    // it on the line (the C++ returns the null String). The value stops at the first white space, line terminator or
    // quote; a NUL character stops neither width, and an 8-bit source stops at the end of the range, a 16-bit one at
    // `atEnd()`.
    private mutating func parseCommentDirectiveValue() -> JSC.JSParseExtent {
        skipWhitespace()
        let start = code
        if Unit.bitWidth == 8 {
            var index = start
            while index < codeEnd {
                let character = source[index]
                if isWhiteSpace(character) || isLineTerminator(character) || character == ascii("\"") || character == ascii("'") {
                    break
                }
                index += 1
            }
            code = index
            reloadCurrent()
        } else {
            while !isWhiteSpace(current) && !isLineTerminator(current) && current != ascii("\"") && current != ascii("'")
                && !atEnd()
            {
                shift()
            }
        }
        let end = code

        skipWhitespace()
        if !isLineTerminator(current) && !atEnd() {
            return JSC.JSParseExtent()
        }

        var extent = JSC.JSParseExtent()
        extent.start = UInt32(truncatingIfNeeded: start)
        extent.length = Int32(truncatingIfNeeded: end - start)
        return extent
    }

    // Lexer.cpp's scanSingleLineComment: the cursor is after the comment's opening. Returns the token to return from
    // the scan, or nil when the caller restarts the scan.
    mutating func scanSingleLineComment(_ tokenRecord: inout Token, checkForDirectives: Bool) -> TokenType? {
        if checkForDirectives {
            // Script comment directives like "//# sourceURL=test.js".
            if (current == ascii("#") || current == ascii("@")) && isWhiteSpace(peek(1)) {
                shift()
                shift()
                parseCommentDirective()
            }
        }

        let endPosition = currentPosition

        var index = code
        while index < codeEnd && !isLineTerminator(source[index]) {
            index &+= 1
        }
        code = index
        if code == codeEnd {
            current = 0
            fillTokenInfo(&tokenRecord, endPosition)
            return .eof
        }

        current = source[code]
        shiftLineTerminator()
        atLineStart = true
        hasLineTerminatorBeforeToken = true
        // The caller restarts the token scan unless a restricted keyword needs the
        // automatic semicolon that the line terminator implies.
        if !isRestrictedKeyword(tokenRecord.type) {
            return nil
        }

        fillTokenInfo(&tokenRecord, endPosition)
        return .semicolon
    }

    // MARK: Rescans the parser asks for

    // The regular expression whose opening '/' (and `patternPrefix`, the '=' of a '/=' token, or 0) the parser
    // consumed. The pattern is taken verbatim from the source, including the prefix.
    mutating func scanRegExp(
        _ tokenRecord: inout Token,
        _ patternPrefix: UInt16,
        _ facade: inout JSC.JSParseFacade
    )
        -> TokenType
    {
        var lastWasEscape = false
        var inBrackets = false
        var charactersOredTogether: UInt16 = 0

        var patternStart = code
        if patternPrefix != 0 {
            patternStart -= 1
            // The C++ asserts this; the check is on the source's own character, so a wrong prefix cannot give a wrong span.
            precondition(source[patternStart] == Unit(truncatingIfNeeded: patternPrefix))
            charactersOredTogether |= patternPrefix
        }

        while true {
            if isLineTerminator(current) || atEnd() {
                fillTokenInfo(&tokenRecord, currentPosition)
                error = true
                errorMessage = .unterminatedRegularExpression(start: Int(tokenRecord.startPosition.offset), end: code)
                return .unterminatedRegexpLiteralError
            }

            let previous = current

            shift()

            if previous == ascii("/") && !lastWasEscape && !inBrackets {
                break
            }

            charactersOredTogether |= UInt16(truncatingIfNeeded: previous)

            if lastWasEscape {
                lastWasEscape = false
                continue
            }

            switch previous {
            case ascii("["):
                inBrackets = true
            case ascii("]"):
                inBrackets = false
            case ascii("\\"):
                lastWasEscape = true
            default:
                break
            }
        }

        tokenRecord.data.pattern = Unit.makePatternIdentifier(
            source.extracting(patternStart..<(code - 1)),
            charactersOredTogether,
            &facade
        )

        let flagsStart = code
        while isLatin1(current) {
            if !isIdentPart(UInt32(current)) {
                break
            }
            shift()
        }

        // Normally this would not be a lex error but dealing with surrogate pairs here is annoying and it's going to be an error anyway...
        if !isLatin1(current) && !isWhiteSpace(current) && !isLineTerminator(current) {
            fillTokenInfo(&tokenRecord, currentPosition)
            error = true
            errorMessage = .invalidRegularExpressionFlag(
                start: Int(tokenRecord.startPosition.offset),
                end: code,
                codePoint: currentCodePoint()
            )
            return .invalidIdentifierUnicodeError
        }

        tokenRecord.data.flags = Unit.makeLatin1Identifier(source.extracting(flagsStart..<code), &facade)

        // Since RegExp always ends with / or flags (IdentifierPart), atLineStart always becomes false.
        atLineStart = false

        fillTokenInfo(&tokenRecord)
        return .regExp
    }

    /// The template string that continues after a '`' or a '}' the previous token scan already consumed.
    mutating func scanTemplateString(
        _ tokenRecord: inout Token,
        _ rawStringsBuildMode: RawStringsBuildMode,
        _ facade: inout JSC.JSParseFacade
    ) -> TokenType {
        let result = parseTemplateLiteral(&tokenRecord.data, rawStringsBuildMode, &facade)
        let token: TokenType
        if result != .parsedSuccessfully {
            token = result == .unterminated ? .unterminatedTemplateLiteralError : .invalidTemplateLiteralError
            error = true
        } else {
            token = .template
        }

        // Since TemplateString always ends with ` or }, atLineStart always becomes false.
        atLineStart = false
        fillTokenInfo(&tokenRecord)
        return token
    }
}
