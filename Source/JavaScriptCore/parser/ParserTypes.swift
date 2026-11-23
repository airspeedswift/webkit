// Copyright (C) 2026 Apple Inc. All rights reserved.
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

// The types Parser.h declares inside Parser that the grammar's signatures use. The grammar files (ParserStubs*.swift
// and their ports) share them.

enum ParsingContext {
    case normal
    case functionConstructor
}

enum ExportType {
    case exported
    case notExported
}

enum FunctionDeclarationType {
    case declaration
    case statement
}

enum BlockType {
    case normal
    case catchBlock
    case staticBlock
}

enum VarDeclarationListContext {
    case forLoopContext
    case varDeclarationContext
}

enum ImportSpecifierType {
    case namespaceImport
    case namedImport
    case defaultImport
}

enum FunctionDefinitionType {
    case expression
    case declaration
    case method
}

extension Parser {
    /// Parser.h's LexerState: where the token the parser stands at starts, and what restoreLexerState puts back.
    struct LexerState {
        var startOffset: Int32
        var lastTokenLocation: JSC.JSTokenLocation
        var hasLineTerminatorBeforeToken: Bool
        var lastTokenType: TokenType
    }

    /// Parser.h's SavePoint: the parser state and the lexer's, taken by createSavePoint and put back by restoreSavePoint.
    struct SavePoint {
        var parserState: ParserState
        var lexerState: LexerState
    }
}
