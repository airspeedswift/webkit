// Copyright (C) 2010, 2013 Apple Inc. All rights reserved.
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
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

internal import JSCSwiftBoundary

/// A token's type, with ParserTokens.h's values: the bit field is 0b000000000RTE00IIIIPPPPKUXXXXXXXX, where
/// R is right-associative, T the unterminated error flag, E the error flag, I the precedence of a binary operator that
/// allows 'in', P the binary operator precedence, K the keyword flag and U the unary operator flag.
struct TokenType: RawRepresentable, Hashable {
    var rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    init(_ type: JSC.JSTokenType) {
        rawValue = type.rawValue
    }

    var cxxValue: JSC.JSTokenType { JSC.JSTokenType(rawValue: rawValue) }

    static let unaryOpFlag: UInt32 = 0x100
    static let keywordFlag: UInt32 = 0x200
    static let binaryOpPrecedenceShift: UInt32 = 10
    static let binaryOpAllowsInPrecedenceAdditionalShift: UInt32 = 4
    static let binaryOpPrecedenceMask: UInt32 = 0x3C00
    static let canBeErrorFlag: UInt32 = 0x100000
    static let unterminatedCanBeErrorFlag: UInt32 = 0x200000
    static let rightAssociativeBinaryOpFlag: UInt32 = 0x400000

    static let nullKeyword = TokenType(rawValue: 0x200)
    static let trueKeyword = TokenType(rawValue: 0x201)
    static let falseKeyword = TokenType(rawValue: 0x202)
    static let breakKeyword = TokenType(rawValue: 0x203)
    static let caseKeyword = TokenType(rawValue: 0x204)
    static let defaultKeyword = TokenType(rawValue: 0x205)
    static let forKeyword = TokenType(rawValue: 0x206)
    static let newKeyword = TokenType(rawValue: 0x207)
    static let varKeyword = TokenType(rawValue: 0x208)
    static let constKeyword = TokenType(rawValue: 0x209)
    static let continueKeyword = TokenType(rawValue: 0x20A)
    static let functionKeyword = TokenType(rawValue: 0x20B)
    static let returnKeyword = TokenType(rawValue: 0x20C)
    static let ifKeyword = TokenType(rawValue: 0x20D)
    static let thisKeyword = TokenType(rawValue: 0x20E)
    static let doKeyword = TokenType(rawValue: 0x20F)
    static let whileKeyword = TokenType(rawValue: 0x210)
    static let switchKeyword = TokenType(rawValue: 0x211)
    static let withKeyword = TokenType(rawValue: 0x212)
    static let reserved = TokenType(rawValue: 0x213)
    static let reservedIfStrict = TokenType(rawValue: 0x214)
    static let throwKeyword = TokenType(rawValue: 0x215)
    static let tryKeyword = TokenType(rawValue: 0x216)
    static let catchKeyword = TokenType(rawValue: 0x217)
    static let finallyKeyword = TokenType(rawValue: 0x218)
    static let debuggerKeyword = TokenType(rawValue: 0x219)
    static let elseKeyword = TokenType(rawValue: 0x21A)
    static let importKeyword = TokenType(rawValue: 0x21B)
    static let exportKeyword = TokenType(rawValue: 0x21C)
    static let classKeyword = TokenType(rawValue: 0x21D)
    static let extendsKeyword = TokenType(rawValue: 0x21E)
    static let superKeyword = TokenType(rawValue: 0x21F)
    static let letKeyword = TokenType(rawValue: 0x220)
    static let yieldKeyword = TokenType(rawValue: 0x221)
    static let awaitKeyword = TokenType(rawValue: 0x222)
    static let firstContextualKeyword = TokenType(rawValue: 0x220)
    static let lastContextualKeyword = TokenType(rawValue: 0x222)
    static let openBrace = TokenType(rawValue: 0x0)
    static let closeBrace = TokenType(rawValue: 0x1)
    static let openParen = TokenType(rawValue: 0x2)
    static let closeParen = TokenType(rawValue: 0x3)
    static let openBracket = TokenType(rawValue: 0x4)
    static let closeBracket = TokenType(rawValue: 0x5)
    static let comma = TokenType(rawValue: 0x6)
    static let question = TokenType(rawValue: 0x7)
    static let backQuote = TokenType(rawValue: 0x8)
    static let integer = TokenType(rawValue: 0x9)
    static let double = TokenType(rawValue: 0xA)
    static let bigInt = TokenType(rawValue: 0xB)
    static let identifier = TokenType(rawValue: 0xC)
    static let privateName = TokenType(rawValue: 0xD)
    static let string = TokenType(rawValue: 0xE)
    static let template = TokenType(rawValue: 0xF)
    static let regExp = TokenType(rawValue: 0x10)
    static let semicolon = TokenType(rawValue: 0x11)
    static let colon = TokenType(rawValue: 0x12)
    static let dot = TokenType(rawValue: 0x13)
    static let eof = TokenType(rawValue: 0x14)
    static let equal = TokenType(rawValue: 0x15)
    static let plusEqual = TokenType(rawValue: 0x16)
    static let minusEqual = TokenType(rawValue: 0x17)
    static let multEqual = TokenType(rawValue: 0x18)
    static let divEqual = TokenType(rawValue: 0x19)
    static let lShiftEqual = TokenType(rawValue: 0x1A)
    static let rShiftEqual = TokenType(rawValue: 0x1B)
    static let urShiftEqual = TokenType(rawValue: 0x1C)
    static let modEqual = TokenType(rawValue: 0x1D)
    static let powEqual = TokenType(rawValue: 0x1E)
    static let bitAndEqual = TokenType(rawValue: 0x1F)
    static let bitXorEqual = TokenType(rawValue: 0x20)
    static let bitOrEqual = TokenType(rawValue: 0x21)
    static let coalesceEqual = TokenType(rawValue: 0x22)
    static let orEqual = TokenType(rawValue: 0x23)
    static let andEqual = TokenType(rawValue: 0x24)
    static let dotDotDot = TokenType(rawValue: 0x25)
    static let arrowFunction = TokenType(rawValue: 0x26)
    static let questionDot = TokenType(rawValue: 0x27)
    static let lastUntaggedToken = TokenType(rawValue: 0x28)
    static let plusPlus = TokenType(rawValue: 0x100)
    static let minusMinus = TokenType(rawValue: 0x101)
    static let autoPlusPlus = TokenType(rawValue: 0x102)
    static let autoMinusMinus = TokenType(rawValue: 0x103)
    static let exclamation = TokenType(rawValue: 0x104)
    static let tilde = TokenType(rawValue: 0x105)
    static let typeofKeyword = TokenType(rawValue: 0x306)
    static let voidKeyword = TokenType(rawValue: 0x307)
    static let deleteKeyword = TokenType(rawValue: 0x308)
    static let coalesce = TokenType(rawValue: 0x4400)
    static let or = TokenType(rawValue: 0x8800)
    static let and = TokenType(rawValue: 0xCC00)
    static let bitOr = TokenType(rawValue: 0x11000)
    static let bitXor = TokenType(rawValue: 0x15400)
    static let bitAnd = TokenType(rawValue: 0x19800)
    static let eqEq = TokenType(rawValue: 0x1DC00)
    static let ne = TokenType(rawValue: 0x1DC01)
    static let strEq = TokenType(rawValue: 0x1DC02)
    static let strNEq = TokenType(rawValue: 0x1DC03)
    static let lt = TokenType(rawValue: 0x22000)
    static let gt = TokenType(rawValue: 0x22001)
    static let le = TokenType(rawValue: 0x22002)
    static let ge = TokenType(rawValue: 0x22003)
    static let instanceofKeyword = TokenType(rawValue: 0x22204)
    static let inKeyword = TokenType(rawValue: 0x20205)
    static let lShift = TokenType(rawValue: 0x26400)
    static let rShift = TokenType(rawValue: 0x26401)
    static let urShift = TokenType(rawValue: 0x26402)
    static let plus = TokenType(rawValue: 0x2A900)
    static let minus = TokenType(rawValue: 0x2A901)
    static let times = TokenType(rawValue: 0x2EC00)
    static let divide = TokenType(rawValue: 0x2EC01)
    static let mod = TokenType(rawValue: 0x2EC02)
    static let pow = TokenType(rawValue: 0x433000)
    static let error = TokenType(rawValue: 0x100000)
    static let unterminatedIdentifierEscapeError = TokenType(rawValue: 0x300000)
    static let invalidIdentifierEscapeError = TokenType(rawValue: 0x100001)
    static let unterminatedIdentifierUnicodeEscapeError = TokenType(rawValue: 0x300002)
    static let invalidIdentifierUnicodeEscapeError = TokenType(rawValue: 0x100003)
    static let unterminatedMultilineCommentError = TokenType(rawValue: 0x300004)
    static let unterminatedNumericLiteralError = TokenType(rawValue: 0x300005)
    static let unterminatedOctalNumberError = TokenType(rawValue: 0x300006)
    static let invalidNumericLiteralError = TokenType(rawValue: 0x100007)
    static let unterminatedStringLiteralError = TokenType(rawValue: 0x300008)
    static let invalidStringLiteralError = TokenType(rawValue: 0x100009)
    static let invalidPrivateNameError = TokenType(rawValue: 0x10000A)
    static let unterminatedHexNumberError = TokenType(rawValue: 0x30000B)
    static let unterminatedBinaryNumberError = TokenType(rawValue: 0x30000C)
    static let unterminatedTemplateLiteralError = TokenType(rawValue: 0x30000D)
    static let unterminatedRegexpLiteralError = TokenType(rawValue: 0x30000E)
    static let invalidTemplateLiteralError = TokenType(rawValue: 0x10000F)
    static let escapedKeyword = TokenType(rawValue: 0x100010)
    static let invalidUnicodeEncodingError = TokenType(rawValue: 0x100011)
    static let invalidIdentifierUnicodeError = TokenType(rawValue: 0x100012)

    var isUpdateOp: Bool { rawValue >= TokenType.plusPlus.rawValue && rawValue <= TokenType.autoMinusMinus.rawValue }
    var isUnaryOp: Bool { rawValue & TokenType.unaryOpFlag != 0 }
    var canBeError: Bool { rawValue & TokenType.canBeErrorFlag != 0 }
    var isUnterminatedError: Bool { rawValue & TokenType.unterminatedCanBeErrorFlag != 0 }
}

// A token's value. The identifier fields hold what the C++ union JSTokenData holds in the same position for each token
// type: an identifier's or a string's name, a template's cooked string, a BigInt's digits, a regular expression's
// pattern; and a template's raw string or a regular expression's flags.
struct TokenData {
    var ident = JSC.JSParseIdentifier()
    var secondIdent = JSC.JSParseIdentifier()
    var doubleValue = 0.0
    var escaped = false
    var isTail = false
    var radix: UInt8 = 0

    var cooked: JSC.JSParseIdentifier {
        get { ident }
        set { ident = newValue }
    }
    var raw: JSC.JSParseIdentifier {
        get { secondIdent }
        set { secondIdent = newValue }
    }
    var bigIntString: JSC.JSParseIdentifier {
        get { ident }
        set { ident = newValue }
    }
    var pattern: JSC.JSParseIdentifier {
        get { ident }
        set { ident = newValue }
    }
    var flags: JSC.JSParseIdentifier {
        get { secondIdent }
        set { secondIdent = newValue }
    }
}

struct Token {
    var type = TokenType.error
    var data = TokenData()
    var startPosition = JSC.JSTextPosition()
    var endPosition = JSC.JSTextPosition()

    var location: JSC.JSTokenLocation {
        var result = JSC.JSTokenLocation()
        result.startOffset = UInt32(truncatingIfNeeded: startPosition.offset)
        result.endOffset = UInt32(truncatingIfNeeded: endPosition.offset)
        return result
    }
}
