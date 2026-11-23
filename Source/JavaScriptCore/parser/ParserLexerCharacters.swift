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
//
// Copyright (C) 2026 Anthropic PBC.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
// CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
// EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
// PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
// OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

internal import JSCSwiftBoundary

// A width of the source's characters: Latin-1 at 8 bits, UTF-16 at 16. The lexer is generic over it, and specialized
// for each; what differs between the widths is here.
protocol LexerCharacter: FixedWidthInteger & UnsignedInteger & BitwiseCopyable {
    static func makeIdentifier(_ characters: Span<Self>, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseIdentifier
    /// Every character must be Latin-1.
    static func makeLatin1Identifier(_ characters: Span<Self>, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseIdentifier
    /// A regular expression's pattern: Lexer.h's makeRightSizedIdentifier at 16 bits.
    static func makePatternIdentifier(
        _ characters: Span<Self>,
        _ orAllCharacters: UInt16,
        _ facade: inout JSC.JSParseFacade
    )
        -> JSC.JSParseIdentifier
    static func makeBuiltinIdentifier(
        _ characters: Span<Self>,
        _ isWellKnownSymbol: Bool,
        _ facade: inout JSC.JSParseFacade
    )
        -> JSC.JSParseIdentifier
    static func append(_ characters: Span<Self>, to buffer: inout UniqueArray<UInt16>)
    /// Every character must be Latin-1.
    static func appendLatin1(_ characters: Span<Self>, to buffer: inout UniqueArray<UInt8>)
    static func appendErrorCharacters(_ characters: Span<Self>, _ facade: inout JSC.JSParseFacade)
    /// The characters as Parser::logError prints them, through UTF-8: an unpaired surrogate becomes U+FFFD.
    static func appendPrintedErrorCharacters(_ characters: Span<Self>, _ facade: inout JSC.JSParseFacade)
}

extension UInt8: LexerCharacter {
    @inline(always)
    static func makeIdentifier(_ characters: Span<UInt8>, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseIdentifier {
        // The arena makes the empty identifier for no characters, and a std::span is made only from a span with an
        // address, which an empty Span may lack.
        characters.isEmpty ? facade.makeEmptyIdentifier() : facade.makeIdentifier8(characters)
    }

    @inline(always)
    static func makeLatin1Identifier(_ characters: Span<UInt8>, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseIdentifier {
        makeIdentifier(characters, &facade)
    }

    @inline(always)
    static func makePatternIdentifier(
        _ characters: Span<UInt8>,
        _ orAllCharacters: UInt16,
        _ facade: inout JSC.JSParseFacade
    )
        -> JSC.JSParseIdentifier
    {
        makeIdentifier(characters, &facade)
    }

    static func makeBuiltinIdentifier(
        _ characters: Span<UInt8>,
        _ isWellKnownSymbol: Bool,
        _ facade: inout JSC.JSParseFacade
    )
        -> JSC.JSParseIdentifier
    {
        facade.makeBuiltinIdentifier8(characters, isWellKnownSymbol)
    }

    @inline(always)
    static func append(_ characters: Span<UInt8>, to buffer: inout UniqueArray<UInt16>) {
        buffer.append(addingCount: characters.count) { output in
            for i in characters.indices {
                output.append(UInt16(characters[i]))
            }
        }
    }

    @inline(always)
    static func appendLatin1(_ characters: Span<UInt8>, to buffer: inout UniqueArray<UInt8>) {
        buffer.append(copying: characters)
    }

    static func appendErrorCharacters(_ characters: Span<UInt8>, _ facade: inout JSC.JSParseFacade) {
        if !characters.isEmpty {
            facade.appendErrorCharacters8(characters)
        }
    }

    static func appendPrintedErrorCharacters(_ characters: Span<UInt8>, _ facade: inout JSC.JSParseFacade) {
        appendErrorCharacters(characters, &facade)
    }
}

extension UInt16: LexerCharacter {
    @inline(always)
    static func makeIdentifier(_ characters: Span<UInt16>, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseIdentifier {
        characters.isEmpty ? facade.makeEmptyIdentifier() : facade.makeIdentifier16(characters)
    }

    @inline(always)
    static func makeLatin1Identifier(_ characters: Span<UInt16>, _ facade: inout JSC.JSParseFacade) -> JSC.JSParseIdentifier {
        characters.isEmpty ? facade.makeEmptyIdentifier() : facade.makeLatin1Identifier(characters)
    }

    @inline(always)
    static func makePatternIdentifier(
        _ characters: Span<UInt16>,
        _ orAllCharacters: UInt16,
        _ facade: inout JSC.JSParseFacade
    )
        -> JSC.JSParseIdentifier
    {
        if orAllCharacters & ~0xFF == 0 {
            return makeLatin1Identifier(characters, &facade)
        }
        return makeIdentifier(characters, &facade)
    }

    static func makeBuiltinIdentifier(
        _ characters: Span<UInt16>,
        _ isWellKnownSymbol: Bool,
        _ facade: inout JSC.JSParseFacade
    )
        -> JSC.JSParseIdentifier
    {
        facade.makeBuiltinIdentifier16(characters, isWellKnownSymbol)
    }

    @inline(always)
    static func append(_ characters: Span<UInt16>, to buffer: inout UniqueArray<UInt16>) {
        buffer.append(copying: characters)
    }

    @inline(always)
    static func appendLatin1(_ characters: Span<UInt16>, to buffer: inout UniqueArray<UInt8>) {
        buffer.append(addingCount: characters.count) { output in
            for i in characters.indices {
                output.append(UInt8(truncatingIfNeeded: characters[i]))
            }
        }
    }

    static func appendErrorCharacters(_ characters: Span<UInt16>, _ facade: inout JSC.JSParseFacade) {
        if !characters.isEmpty {
            facade.appendErrorCharacters16(characters)
        }
    }

    static func appendPrintedErrorCharacters(_ characters: Span<UInt16>, _ facade: inout JSC.JSParseFacade) {
        if !characters.isEmpty {
            facade.appendPrintedErrorCharacters16(characters)
        }
    }
}

@inline(always)
func isLatin1<Unit: FixedWidthInteger>(_ character: Unit) -> Bool {
    character <= 0xFF
}

// JavaScript white space does not include the line terminators; those are isLineTerminator below.
@inline(always)
func isWhiteSpace<Unit: LexerCharacter>(_ character: Unit) -> Bool {
    if isLatin1(character) {
        let c = UInt8(truncatingIfNeeded: character)
        return c == 0x20 || c == 0x09 || c == 0x0B || c == 0x0C || c == 0xA0
    }
    // Non-Latin1 Zs category (Space_Separator) + BOM
    return JSC.JSParseFacade.isNonLatin1WhiteSpace(UInt16(truncatingIfNeeded: character))
}

// JavaScript has four line terminators, not two: ECMA-262 #11.3 adds LS and PS to LF and CR.
@inline(always)
func isLineTerminator<Unit: LexerCharacter>(_ character: Unit) -> Bool {
    // (c & ~1) == 0x2028 covers both LS (U+2028) and PS (U+2029).
    character == 0x0D || character == 0x0A || UInt32(character) & ~1 == 0x2028
}

// Equivalent to `character < 0xE` for an 8-bit source: for c >= 0xE the subtraction is at most
// 0xF1, and for c < 0xE it wraps to a value with bit 13 set, which no Latin-1 character reaches.
@inline(always)
func characterNeedsLiteralSpecialHandling<Unit: LexerCharacter>(_ character: Unit) -> Bool {
    (UInt32(character) &- 0xE) & 0x2000 != 0
}

@inline(always)
func isCRLFPair<Unit: LexerCharacter>(_ first: Unit, _ second: Unit) -> Bool {
    first == 0x0D && second == 0x0A
}

@inline(always)
func isNonLatin1IdentStart(_ c: UInt32) -> Bool {
    Unicode.Scalar(c).map { JSC.JSParseFacade.isNonLatin1IdentifierStart(CChar32($0)) } ?? false
}

@inline(always)
func isIdentStart(_ c: UInt32) -> Bool {
    if !isLatin1(c) {
        return isNonLatin1IdentStart(c)
    }
    return typeOfLatin1Character(UInt8(truncatingIfNeeded: c)) == .latin1IdentifierStart
}

@inline(always)
func cannotBeIdentStart<Unit: LexerCharacter>(_ c: Unit) -> Bool {
    if isLatin1(c) {
        return !isIdentStart(UInt32(c)) && c != 0x5C
    }
    return isWhiteSpace(c) || isLineTerminator(c)
}

@inline(never)
func isNonLatin1IdentPart(_ c: UInt32) -> Bool {
    Unicode.Scalar(c).map { JSC.JSParseFacade.isNonLatin1IdentifierPart(CChar32($0)) } ?? false
}

@inline(always)
func isIdentPart(_ c: UInt32) -> Bool {
    if !isLatin1(c) {
        return isNonLatin1IdentPart(c)
    }

    // Character types are divided into two groups depending on whether they can be part of an
    // identifier or not. Those whose type value is less or equal than CharacterOtherIdentifierPart can be
    // part of an identifier. (See the CharacterType definition for more details.)
    return typeOfLatin1Character(UInt8(truncatingIfNeeded: c)) <= .otherIdentifierPart
}

@inline(always)
func isSingleCharacterIdentPart<Unit: LexerCharacter>(_ c: Unit) -> Bool {
    if isLatin1(c) {
        return isIdentPart(UInt32(c))
    }
    return !isSurrogate(UInt32(c)) && isIdentPart(UInt32(c))
}

// NOTE: This may give give false negatives (for non-ascii) but won't give false posititves.
// This means it can be used to detect the end of a keyword (all keywords are ascii)
@inline(always)
func cannotBeIdentPartOrEscapeStart<Unit: LexerCharacter>(_ c: Unit) -> Bool {
    if isLatin1(c) {
        return !isIdentPart(UInt32(c)) && c != 0x5C
    }
    return isWhiteSpace(c) || isLineTerminator(c)
}

// ICU's U16_IS_SURROGATE, U16_IS_LEAD and U16_IS_TRAIL; U16_IS_SURROGATE_LEAD and U16_IS_SURROGATE_TRAIL test one bit,
// and are meaningful only for a surrogate.
@inline(always)
func isSurrogate(_ c: UInt32) -> Bool { c & 0xFFFF_F800 == 0xD800 }
@inline(always)
func lexerIsLeadSurrogate(_ c: UInt32) -> Bool { c & 0xFFFF_FC00 == 0xD800 }
@inline(always)
func lexerIsTrailSurrogate(_ c: UInt32) -> Bool { c & 0xFFFF_FC00 == 0xDC00 }
@inline(always)
func isSurrogateLead(_ c: UInt32) -> Bool { c & 0x400 == 0 }
@inline(always)
func isSurrogateTrail(_ c: UInt32) -> Bool { c & 0x400 != 0 }

/// ICU's U16_GET_SUPPLEMENTARY.
@inline(always)
func supplementaryCodePoint(_ lead: UInt32, _ trail: UInt32) -> UInt32 {
    (lead << 10) &+ trail &- ((0xD800 << 10) + 0xDC00 - 0x10000)
}

@inline(always)
func isASCIIDigit<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    c >= 0x30 && c <= 0x39
}

@inline(always)
func isASCIIHexDigit<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    isASCIIDigit(c) || (c | 0x20 >= 0x61 && c | 0x20 <= 0x66)
}

@inline(always)
func isASCIIBinaryDigit<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    c == 0x30 || c == 0x31
}

@inline(always)
func isASCIIOctalDigit<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    c >= 0x30 && c <= 0x37
}

@inline(always)
func isASCIIDigitOrSeparator<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    isASCIIDigit(c) || c == 0x5F
}

@inline(always)
func isASCIIHexDigitOrSeparator<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    isASCIIHexDigit(c) || c == 0x5F
}

@inline(always)
func isASCIIBinaryDigitOrSeparator<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    isASCIIBinaryDigit(c) || c == 0x5F
}

@inline(always)
func isASCIIOctalDigitOrSeparator<Unit: FixedWidthInteger>(_ c: Unit) -> Bool {
    isASCIIOctalDigit(c) || c == 0x5F
}

/// `expectedASCIILowercaseLetter` must be an ASCII lowercase letter.
@inline(always)
func isASCIIAlphaCaselessEqual<Unit: FixedWidthInteger>(_ c: Unit, _ expectedASCIILowercaseLetter: UInt8) -> Bool {
    UInt32(truncatingIfNeeded: c) | 0x20 == UInt32(expectedASCIILowercaseLetter)
}

/// `c` must be an ASCII hex digit.
@inline(always)
func toASCIIHexValue<Unit: FixedWidthInteger>(_ c: Unit) -> UInt8 {
    let value = UInt32(truncatingIfNeeded: c)
    return UInt8(truncatingIfNeeded: value < 0x41 ? value &- 0x30 : (value &- 0x41 &+ 10) & 0xF)
}

@inline(always)
func convertHex<Unit: FixedWidthInteger>(_ c1: Unit, _ c2: Unit) -> UInt8 {
    toASCIIHexValue(c1) << 4 | toASCIIHexValue(c2)
}

@inline(always)
func convertUnicode<Unit: FixedWidthInteger>(_ c1: Unit, _ c2: Unit, _ c3: Unit, _ c4: Unit) -> UInt32 {
    UInt32(convertHex(c1, c2)) << 8 | UInt32(convertHex(c3, c4))
}

@inline(always)
func singleEscape<Unit: FixedWidthInteger>(_ c: Unit) -> UInt8 {
    if c < 128 {
        return singleCharacterEscapeValuesForASCII[Int(c)]
    }
    return 0
}
