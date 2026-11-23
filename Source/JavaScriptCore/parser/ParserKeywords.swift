// Copyright (C) 2011-2019 Apple Inc. All rights reserved.
// Copyright (C) 2012 Sony Network Entertainment. All rights reserved.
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

// Keywords.table's keywords: a decision tree on the characters at the cursor, used while at least maxTokenLength
// characters remain, and a lookup of an identifier's characters, used near the end of the source.

/// One more than the longest keyword, so that the character after any keyword can be read.
let maxTokenLength = 11

extension Lexer {
    /// The keyword at the cursor and its length, if the character after it cannot continue an identifier.
    func keywordAtCursor() -> (type: TokenType, name: JSC.JSParseWellKnownName, length: Int)? {
        // One range check for the window; every read below is at a constant offset into it, which the optimizer then
        // proves in bounds. `&+`: the window's count folds to the constant only when the end is not an overflow-checked
        // sum, and a wrapped end is caught by the range's own check (upper bound below lower).
        let window = source.extracting(code..<code &+ maxTokenLength)
        switch window[0] {
        case 0x61: // a
            if window[1] == 0x77 && window[2] == 0x61 && window[3] == 0x69 && window[4] == 0x74 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.awaitKeyword, .awaitKeyword, 5)
            }
            return nil
        case 0x62: // b
            if window[1] == 0x72 && window[2] == 0x65 && window[3] == 0x61 && window[4] == 0x6B && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.breakKeyword, .breakKeyword, 5)
            }
            return nil
        case 0x63: // c
            if window[1] == 0x6F && window[2] == 0x6E && window[3] == 0x74 && window[4] == 0x69 && window[5] == 0x6E && window[6] == 0x75
                && window[7] == 0x65 && cannotBeIdentPartOrEscapeStart(window[8])
            {
                return (.continueKeyword, .continueKeyword, 8)
            }
            if window[1] == 0x61 && window[2] == 0x74 && window[3] == 0x63 && window[4] == 0x68 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.catchKeyword, .catchKeyword, 5)
            }
            if window[1] == 0x6C && window[2] == 0x61 && window[3] == 0x73 && window[4] == 0x73 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.classKeyword, .classKeyword, 5)
            }
            if window[1] == 0x6F && window[2] == 0x6E && window[3] == 0x73 && window[4] == 0x74 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.constKeyword, .constKeyword, 5)
            }
            if window[1] == 0x61 && window[2] == 0x73 && window[3] == 0x65 && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.caseKeyword, .caseKeyword, 4)
            }
            return nil
        case 0x64: // d
            if window[1] == 0x65 && window[2] == 0x62 && window[3] == 0x75 && window[4] == 0x67 && window[5] == 0x67 && window[6] == 0x65
                && window[7] == 0x72 && cannotBeIdentPartOrEscapeStart(window[8])
            {
                return (.debuggerKeyword, .debuggerKeyword, 8)
            }
            if window[1] == 0x65 && window[2] == 0x66 && window[3] == 0x61 && window[4] == 0x75 && window[5] == 0x6C && window[6] == 0x74
                && cannotBeIdentPartOrEscapeStart(window[7])
            {
                return (.defaultKeyword, .defaultKeyword, 7)
            }
            if window[1] == 0x65 && window[2] == 0x6C && window[3] == 0x65 && window[4] == 0x74 && window[5] == 0x65
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.deleteKeyword, .deleteKeyword, 6)
            }
            if window[1] == 0x6F && cannotBeIdentPartOrEscapeStart(window[2]) {
                return (.doKeyword, .doKeyword, 2)
            }
            return nil
        case 0x65: // e
            if window[1] == 0x78 && window[2] == 0x74 && window[3] == 0x65 && window[4] == 0x6E && window[5] == 0x64 && window[6] == 0x73
                && cannotBeIdentPartOrEscapeStart(window[7])
            {
                return (.extendsKeyword, .extendsKeyword, 7)
            }
            if window[1] == 0x78 && window[2] == 0x70 && window[3] == 0x6F && window[4] == 0x72 && window[5] == 0x74
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.exportKeyword, .exportKeyword, 6)
            }
            if window[1] == 0x6C && window[2] == 0x73 && window[3] == 0x65 && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.elseKeyword, .elseKeyword, 4)
            }
            if window[1] == 0x6E && window[2] == 0x75 && window[3] == 0x6D && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.reserved, .enumKeyword, 4)
            }
            return nil
        case 0x66: // f
            if window[1] == 0x75 && window[2] == 0x6E && window[3] == 0x63 && window[4] == 0x74 && window[5] == 0x69 && window[6] == 0x6F
                && window[7] == 0x6E && cannotBeIdentPartOrEscapeStart(window[8])
            {
                return (.functionKeyword, .functionKeyword, 8)
            }
            if window[1] == 0x69 && window[2] == 0x6E && window[3] == 0x61 && window[4] == 0x6C && window[5] == 0x6C && window[6] == 0x79
                && cannotBeIdentPartOrEscapeStart(window[7])
            {
                return (.finallyKeyword, .finallyKeyword, 7)
            }
            if window[1] == 0x61 && window[2] == 0x6C && window[3] == 0x73 && window[4] == 0x65 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.falseKeyword, .falseKeyword, 5)
            }
            if window[1] == 0x6F && window[2] == 0x72 && cannotBeIdentPartOrEscapeStart(window[3]) {
                return (.forKeyword, .forKeyword, 3)
            }
            return nil
        case 0x69: // i
            if window[1] == 0x6E && window[2] == 0x73 && window[3] == 0x74 && window[4] == 0x61 && window[5] == 0x6E && window[6] == 0x63
                && window[7] == 0x65 && window[8] == 0x6F && window[9] == 0x66 && cannotBeIdentPartOrEscapeStart(window[10])
            {
                return (.instanceofKeyword, .instanceofKeyword, 10)
            }
            if window[1] == 0x6D && window[2] == 0x70 && window[3] == 0x6C && window[4] == 0x65 && window[5] == 0x6D && window[6] == 0x65
                && window[7] == 0x6E && window[8] == 0x74 && window[9] == 0x73 && cannotBeIdentPartOrEscapeStart(window[10])
            {
                return (.reservedIfStrict, .implementsKeyword, 10)
            }
            if window[1] == 0x6E && window[2] == 0x74 && window[3] == 0x65 && window[4] == 0x72 && window[5] == 0x66 && window[6] == 0x61
                && window[7] == 0x63 && window[8] == 0x65 && cannotBeIdentPartOrEscapeStart(window[9])
            {
                return (.reservedIfStrict, .interfaceKeyword, 9)
            }
            if window[1] == 0x6D && window[2] == 0x70 && window[3] == 0x6F && window[4] == 0x72 && window[5] == 0x74
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.importKeyword, .importKeyword, 6)
            }
            if window[1] == 0x66 && cannotBeIdentPartOrEscapeStart(window[2]) {
                return (.ifKeyword, .ifKeyword, 2)
            }
            if window[1] == 0x6E && cannotBeIdentPartOrEscapeStart(window[2]) {
                return (.inKeyword, .inKeyword, 2)
            }
            return nil
        case 0x6C: // l
            if window[1] == 0x65 && window[2] == 0x74 && cannotBeIdentPartOrEscapeStart(window[3]) {
                return (.letKeyword, .letKeyword, 3)
            }
            return nil
        case 0x6E: // n
            if window[1] == 0x75 && window[2] == 0x6C && window[3] == 0x6C && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.nullKeyword, .nullKeyword, 4)
            }
            if window[1] == 0x65 && window[2] == 0x77 && cannotBeIdentPartOrEscapeStart(window[3]) {
                return (.newKeyword, .newKeyword, 3)
            }
            return nil
        case 0x70: // p
            if window[1] == 0x72 && window[2] == 0x6F && window[3] == 0x74 && window[4] == 0x65 && window[5] == 0x63 && window[6] == 0x74
                && window[7] == 0x65 && window[8] == 0x64 && cannotBeIdentPartOrEscapeStart(window[9])
            {
                return (.reservedIfStrict, .protectedKeyword, 9)
            }
            if window[1] == 0x61 && window[2] == 0x63 && window[3] == 0x6B && window[4] == 0x61 && window[5] == 0x67 && window[6] == 0x65
                && cannotBeIdentPartOrEscapeStart(window[7])
            {
                return (.reservedIfStrict, .packageKeyword, 7)
            }
            if window[1] == 0x72 && window[2] == 0x69 && window[3] == 0x76 && window[4] == 0x61 && window[5] == 0x74 && window[6] == 0x65
                && cannotBeIdentPartOrEscapeStart(window[7])
            {
                return (.reservedIfStrict, .privateKeyword, 7)
            }
            if window[1] == 0x75 && window[2] == 0x62 && window[3] == 0x6C && window[4] == 0x69 && window[5] == 0x63
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.reservedIfStrict, .publicKeyword, 6)
            }
            return nil
        case 0x72: // r
            if window[1] == 0x65 && window[2] == 0x74 && window[3] == 0x75 && window[4] == 0x72 && window[5] == 0x6E
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.returnKeyword, .returnKeyword, 6)
            }
            return nil
        case 0x73: // s
            if window[1] == 0x77 && window[2] == 0x69 && window[3] == 0x74 && window[4] == 0x63 && window[5] == 0x68
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.switchKeyword, .switchKeyword, 6)
            }
            if window[1] == 0x74 && window[2] == 0x61 && window[3] == 0x74 && window[4] == 0x69 && window[5] == 0x63
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.reservedIfStrict, .staticKeyword, 6)
            }
            if window[1] == 0x75 && window[2] == 0x70 && window[3] == 0x65 && window[4] == 0x72 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.superKeyword, .superKeyword, 5)
            }
            return nil
        case 0x74: // t
            if window[1] == 0x79 && window[2] == 0x70 && window[3] == 0x65 && window[4] == 0x6F && window[5] == 0x66
                && cannotBeIdentPartOrEscapeStart(window[6])
            {
                return (.typeofKeyword, .typeofKeyword, 6)
            }
            if window[1] == 0x68 && window[2] == 0x72 && window[3] == 0x6F && window[4] == 0x77 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.throwKeyword, .throwKeyword, 5)
            }
            if window[1] == 0x72 && window[2] == 0x75 && window[3] == 0x65 && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.trueKeyword, .trueKeyword, 4)
            }
            if window[1] == 0x68 && window[2] == 0x69 && window[3] == 0x73 && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.thisKeyword, .thisKeyword, 4)
            }
            if window[1] == 0x72 && window[2] == 0x79 && cannotBeIdentPartOrEscapeStart(window[3]) {
                return (.tryKeyword, .tryKeyword, 3)
            }
            return nil
        case 0x76: // v
            if window[1] == 0x6F && window[2] == 0x69 && window[3] == 0x64 && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.voidKeyword, .voidKeyword, 4)
            }
            if window[1] == 0x61 && window[2] == 0x72 && cannotBeIdentPartOrEscapeStart(window[3]) {
                return (.varKeyword, .varKeyword, 3)
            }
            return nil
        case 0x77: // w
            if window[1] == 0x68 && window[2] == 0x69 && window[3] == 0x6C && window[4] == 0x65 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.whileKeyword, .whileKeyword, 5)
            }
            if window[1] == 0x69 && window[2] == 0x74 && window[3] == 0x68 && cannotBeIdentPartOrEscapeStart(window[4]) {
                return (.withKeyword, .withKeyword, 4)
            }
            return nil
        case 0x79: // y
            if window[1] == 0x69 && window[2] == 0x65 && window[3] == 0x6C && window[4] == 0x64 && cannotBeIdentPartOrEscapeStart(window[5])
            {
                return (.yieldKeyword, .yieldKeyword, 5)
            }
            return nil
        default:
            return nil
        }
    }
}

/// The keyword whose characters are `characters`, as Lexer.lut.h's mainTable finds it.
func keywordToken<Unit: LexerCharacter>(of characters: Span<Unit>) -> TokenType? {
    switch characters.count {
    case 2:
        if characters[0] == 0x69 && characters[1] == 0x66 {
            return .ifKeyword
        }
        if characters[0] == 0x64 && characters[1] == 0x6F {
            return .doKeyword
        }
        if characters[0] == 0x69 && characters[1] == 0x6E {
            return .inKeyword
        }
        return nil
    case 3:
        if characters[0] == 0x66 && characters[1] == 0x6F && characters[2] == 0x72 {
            return .forKeyword
        }
        if characters[0] == 0x6E && characters[1] == 0x65 && characters[2] == 0x77 {
            return .newKeyword
        }
        if characters[0] == 0x76 && characters[1] == 0x61 && characters[2] == 0x72 {
            return .varKeyword
        }
        if characters[0] == 0x6C && characters[1] == 0x65 && characters[2] == 0x74 {
            return .letKeyword
        }
        if characters[0] == 0x74 && characters[1] == 0x72 && characters[2] == 0x79 {
            return .tryKeyword
        }
        return nil
    case 4:
        if characters[0] == 0x6E && characters[1] == 0x75 && characters[2] == 0x6C && characters[3] == 0x6C {
            return .nullKeyword
        }
        if characters[0] == 0x74 && characters[1] == 0x72 && characters[2] == 0x75 && characters[3] == 0x65 {
            return .trueKeyword
        }
        if characters[0] == 0x63 && characters[1] == 0x61 && characters[2] == 0x73 && characters[3] == 0x65 {
            return .caseKeyword
        }
        if characters[0] == 0x76 && characters[1] == 0x6F && characters[2] == 0x69 && characters[3] == 0x64 {
            return .voidKeyword
        }
        if characters[0] == 0x74 && characters[1] == 0x68 && characters[2] == 0x69 && characters[3] == 0x73 {
            return .thisKeyword
        }
        if characters[0] == 0x65 && characters[1] == 0x6C && characters[2] == 0x73 && characters[3] == 0x65 {
            return .elseKeyword
        }
        if characters[0] == 0x77 && characters[1] == 0x69 && characters[2] == 0x74 && characters[3] == 0x68 {
            return .withKeyword
        }
        if characters[0] == 0x65 && characters[1] == 0x6E && characters[2] == 0x75 && characters[3] == 0x6D {
            return .reserved
        }
        return nil
    case 5:
        if characters[0] == 0x66 && characters[1] == 0x61 && characters[2] == 0x6C && characters[3] == 0x73 && characters[4] == 0x65 {
            return .falseKeyword
        }
        if characters[0] == 0x61 && characters[1] == 0x77 && characters[2] == 0x61 && characters[3] == 0x69 && characters[4] == 0x74 {
            return .awaitKeyword
        }
        if characters[0] == 0x62 && characters[1] == 0x72 && characters[2] == 0x65 && characters[3] == 0x61 && characters[4] == 0x6B {
            return .breakKeyword
        }
        if characters[0] == 0x63 && characters[1] == 0x61 && characters[2] == 0x74 && characters[3] == 0x63 && characters[4] == 0x68 {
            return .catchKeyword
        }
        if characters[0] == 0x63 && characters[1] == 0x6C && characters[2] == 0x61 && characters[3] == 0x73 && characters[4] == 0x73 {
            return .classKeyword
        }
        if characters[0] == 0x63 && characters[1] == 0x6F && characters[2] == 0x6E && characters[3] == 0x73 && characters[4] == 0x74 {
            return .constKeyword
        }
        if characters[0] == 0x77 && characters[1] == 0x68 && characters[2] == 0x69 && characters[3] == 0x6C && characters[4] == 0x65 {
            return .whileKeyword
        }
        if characters[0] == 0x73 && characters[1] == 0x75 && characters[2] == 0x70 && characters[3] == 0x65 && characters[4] == 0x72 {
            return .superKeyword
        }
        if characters[0] == 0x74 && characters[1] == 0x68 && characters[2] == 0x72 && characters[3] == 0x6F && characters[4] == 0x77 {
            return .throwKeyword
        }
        if characters[0] == 0x79 && characters[1] == 0x69 && characters[2] == 0x65 && characters[3] == 0x6C && characters[4] == 0x64 {
            return .yieldKeyword
        }
        return nil
    case 6:
        if characters[0] == 0x72 && characters[1] == 0x65 && characters[2] == 0x74 && characters[3] == 0x75 && characters[4] == 0x72
            && characters[5] == 0x6E
        {
            return .returnKeyword
        }
        if characters[0] == 0x64 && characters[1] == 0x65 && characters[2] == 0x6C && characters[3] == 0x65 && characters[4] == 0x74
            && characters[5] == 0x65
        {
            return .deleteKeyword
        }
        if characters[0] == 0x73 && characters[1] == 0x77 && characters[2] == 0x69 && characters[3] == 0x74 && characters[4] == 0x63
            && characters[5] == 0x68
        {
            return .switchKeyword
        }
        if characters[0] == 0x74 && characters[1] == 0x79 && characters[2] == 0x70 && characters[3] == 0x65 && characters[4] == 0x6F
            && characters[5] == 0x66
        {
            return .typeofKeyword
        }
        if characters[0] == 0x65 && characters[1] == 0x78 && characters[2] == 0x70 && characters[3] == 0x6F && characters[4] == 0x72
            && characters[5] == 0x74
        {
            return .exportKeyword
        }
        if characters[0] == 0x69 && characters[1] == 0x6D && characters[2] == 0x70 && characters[3] == 0x6F && characters[4] == 0x72
            && characters[5] == 0x74
        {
            return .importKeyword
        }
        if characters[0] == 0x70 && characters[1] == 0x75 && characters[2] == 0x62 && characters[3] == 0x6C && characters[4] == 0x69
            && characters[5] == 0x63
        {
            return .reservedIfStrict
        }
        if characters[0] == 0x73 && characters[1] == 0x74 && characters[2] == 0x61 && characters[3] == 0x74 && characters[4] == 0x69
            && characters[5] == 0x63
        {
            return .reservedIfStrict
        }
        return nil
    case 7:
        if characters[0] == 0x64 && characters[1] == 0x65 && characters[2] == 0x66 && characters[3] == 0x61 && characters[4] == 0x75
            && characters[5] == 0x6C && characters[6] == 0x74
        {
            return .defaultKeyword
        }
        if characters[0] == 0x65 && characters[1] == 0x78 && characters[2] == 0x74 && characters[3] == 0x65 && characters[4] == 0x6E
            && characters[5] == 0x64 && characters[6] == 0x73
        {
            return .extendsKeyword
        }
        if characters[0] == 0x66 && characters[1] == 0x69 && characters[2] == 0x6E && characters[3] == 0x61 && characters[4] == 0x6C
            && characters[5] == 0x6C && characters[6] == 0x79
        {
            return .finallyKeyword
        }
        if characters[0] == 0x70 && characters[1] == 0x61 && characters[2] == 0x63 && characters[3] == 0x6B && characters[4] == 0x61
            && characters[5] == 0x67 && characters[6] == 0x65
        {
            return .reservedIfStrict
        }
        if characters[0] == 0x70 && characters[1] == 0x72 && characters[2] == 0x69 && characters[3] == 0x76 && characters[4] == 0x61
            && characters[5] == 0x74 && characters[6] == 0x65
        {
            return .reservedIfStrict
        }
        return nil
    case 8:
        if characters[0] == 0x63 && characters[1] == 0x6F && characters[2] == 0x6E && characters[3] == 0x74 && characters[4] == 0x69
            && characters[5] == 0x6E && characters[6] == 0x75 && characters[7] == 0x65
        {
            return .continueKeyword
        }
        if characters[0] == 0x66 && characters[1] == 0x75 && characters[2] == 0x6E && characters[3] == 0x63 && characters[4] == 0x74
            && characters[5] == 0x69 && characters[6] == 0x6F && characters[7] == 0x6E
        {
            return .functionKeyword
        }
        if characters[0] == 0x64 && characters[1] == 0x65 && characters[2] == 0x62 && characters[3] == 0x75 && characters[4] == 0x67
            && characters[5] == 0x67 && characters[6] == 0x65 && characters[7] == 0x72
        {
            return .debuggerKeyword
        }
        return nil
    case 9:
        if characters[0] == 0x69 && characters[1] == 0x6E && characters[2] == 0x74 && characters[3] == 0x65 && characters[4] == 0x72
            && characters[5] == 0x66 && characters[6] == 0x61 && characters[7] == 0x63 && characters[8] == 0x65
        {
            return .reservedIfStrict
        }
        if characters[0] == 0x70 && characters[1] == 0x72 && characters[2] == 0x6F && characters[3] == 0x74 && characters[4] == 0x65
            && characters[5] == 0x63 && characters[6] == 0x74 && characters[7] == 0x65 && characters[8] == 0x64
        {
            return .reservedIfStrict
        }
        return nil
    case 10:
        if characters[0] == 0x69 && characters[1] == 0x6E && characters[2] == 0x73 && characters[3] == 0x74 && characters[4] == 0x61
            && characters[5] == 0x6E && characters[6] == 0x63 && characters[7] == 0x65 && characters[8] == 0x6F && characters[9] == 0x66
        {
            return .instanceofKeyword
        }
        if characters[0] == 0x69 && characters[1] == 0x6D && characters[2] == 0x70 && characters[3] == 0x6C && characters[4] == 0x65
            && characters[5] == 0x6D && characters[6] == 0x65 && characters[7] == 0x6E && characters[8] == 0x74 && characters[9] == 0x73
        {
            return .reservedIfStrict
        }
        return nil
    default:
        return nil
    }
}
