/*
 *  Copyright (C) 1999-2001 Harri Porten (porten@kde.org)
 *  Copyright (C) 2001 Peter Kelly (pmk@post.com)
 *  Copyright (C) 2003-2024 Apple Inc. All rights reserved.
 *
 *  This library is free software; you can redistribute it and/or
 *  modify it under the terms of the GNU Library General Public
 *  License as published by the Free Software Foundation; either
 *  version 2 of the License, or (at your option) any later version.
 *
 *  This library is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 *  Library General Public License for more details.
 *
 *  You should have received a copy of the GNU Library General Public License
 *  along with this library; see the file COPYING.LIB.  If not, write to
 *  the Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 *  Boston, MA 02110-1301, USA.
 *
 */

#pragma once

#include "ExecutableInfo.h"
#include "ModuleScopeData.h"
#include "Nodes.h"
#include "ParserArena.h"
#include "ParserError.h"
#include "ParserFunctionInfo.h"
#include "ParserModes.h"
#include "ParserTokens.h"
#include "SourceCode.h"
#include "SourceProvider.h"
#include "VariableEnvironment.h"
#include <optional>
#include <wtf/FixedVector.h>
#include <wtf/Forward.h>

namespace JSC {

class Identifier;
class VM;
struct DebuggerParseData;

// ASTBuilder's createProperty argument; the Swift parser passes it through the facade.
enum class InferName {
    Allowed,
    Disallowed,
};

// Counted by every parse when Options::countParseTimes() is set; $vm.parseCount() reads it.
extern std::atomic<unsigned> globalParseCount;

// The arguments of one parse, which the Swift parser (parser/ParserEntry.swift) receives as JSParseModes: what the
// C++ Parser's constructor and its parse() took. Each entry below sets the ones it does not leave at their defaults.
struct SwiftParseArguments {
    const Identifier* calleeName { nullptr };
    ImplementationVisibility implementationVisibility { ImplementationVisibility::Public };
    JSParserBuiltinMode builtinMode { JSParserBuiltinMode::NotBuiltin };
    LexicallyScopedFeatures lexicallyScopedFeatures { NoLexicallyScopedFeatures };
    JSParserScriptMode scriptMode { JSParserScriptMode::Classic };
    SourceParseMode parseMode { SourceParseMode::ProgramMode };
    FunctionMode functionMode { FunctionMode::None };
    SuperBinding superBinding { SuperBinding::NotNeeded };
    ConstructorKind constructorKind { ConstructorKind::None };
    ConstructorKind constructorKindForTopLevelFunctionExpressions { ConstructorKind::None };
    DerivedContextType derivedContextType { DerivedContextType::None };
    EvalContextType evalContextType { EvalContextType::None };
    bool isInsideOrdinaryFunction { false };
    bool isFunctionConstructor { false };
    bool logsBuiltinErrors { false }; // parse<>'s dataLog of a builtin that fails to parse.
    std::optional<int> functionConstructorParametersEndPosition;
    const PrivateNameEnvironment* parentScopePrivateNames { nullptr };
    const FixedVector<UnlinkedFunctionExecutable::ClassElementDefinition>* classElementDefinitions { nullptr };
    DebuggerParseData* debuggerParseData { nullptr };
};

// Parses source with the Swift parser and makes the ParsedNode, whose nodes the ParserArena it owns holds, or the
// ParserError (ParserSwiftFacade.cpp). ParsedNode is ProgramNode, ModuleProgramNode, EvalNode or FunctionNode.
template<class ParsedNode>
std::unique_ptr<ParsedNode> parseWithSwift(VM&, const SourceCode&, const SwiftParseArguments&, ParserError&);

template <class ParsedNode>
std::unique_ptr<ParsedNode> parse(
    VM& vm, const SourceCode& source,
    const Identifier& name, ImplementationVisibility implementationVisibility, JSParserBuiltinMode builtinMode,
    LexicallyScopedFeatures lexicallyScopedFeatures, JSParserScriptMode scriptMode, SourceParseMode parseMode, FunctionMode functionMode, SuperBinding superBinding,
    ParserError& error,
    ConstructorKind constructorKind = ConstructorKind::None,
    DerivedContextType derivedContextType = DerivedContextType::None,
    EvalContextType evalContextType = EvalContextType::None,
    const PrivateNameEnvironment* parentScopePrivateNames = nullptr,
    const FixedVector<UnlinkedFunctionExecutable::ClassElementDefinition>* classElementDefinitions = nullptr,
    bool isInsideOrdinaryFunction = false)
{
    SwiftParseArguments arguments;
    arguments.calleeName = &name;
    arguments.implementationVisibility = implementationVisibility;
    arguments.builtinMode = builtinMode;
    arguments.lexicallyScopedFeatures = lexicallyScopedFeatures;
    arguments.scriptMode = scriptMode;
    arguments.parseMode = parseMode;
    arguments.functionMode = functionMode;
    arguments.superBinding = superBinding;
    arguments.constructorKind = constructorKind;
    arguments.derivedContextType = derivedContextType;
    arguments.evalContextType = evalContextType;
    arguments.isInsideOrdinaryFunction = isInsideOrdinaryFunction;
    arguments.logsBuiltinErrors = true;
    arguments.parentScopePrivateNames = parentScopePrivateNames;
    arguments.classElementDefinitions = classElementDefinitions;
    return parseWithSwift<ParsedNode>(vm, source, arguments, error);
}

template <class ParsedNode>
std::unique_ptr<ParsedNode> parseRootNode(
    VM& vm, const SourceCode& source,
    ImplementationVisibility implementationVisibility, JSParserBuiltinMode builtinMode,
    LexicallyScopedFeatures lexicallyScopedFeatures, JSParserScriptMode scriptMode, SourceParseMode parseMode,
    ParserError& error,
    ConstructorKind constructorKindForTopLevelFunctionExpressions = ConstructorKind::None,
    DebuggerParseData* debuggerParseData = nullptr)
{
    static_assert(std::is_same_v<ParsedNode, ProgramNode> || std::is_same_v<ParsedNode, ModuleProgramNode>);
    ASSERT_WITH_MESSAGE(source.provider()->source().is8Bit() || constructorKindForTopLevelFunctionExpressions == ConstructorKind::None, "BuiltinExecutables' special constructors should always use a 8-bit string");

    SwiftParseArguments arguments;
    arguments.implementationVisibility = implementationVisibility;
    arguments.builtinMode = builtinMode;
    arguments.lexicallyScopedFeatures = lexicallyScopedFeatures;
    arguments.scriptMode = scriptMode;
    arguments.parseMode = parseMode;
    arguments.constructorKindForTopLevelFunctionExpressions = constructorKindForTopLevelFunctionExpressions;
    arguments.debuggerParseData = debuggerParseData;
    return parseWithSwift<ParsedNode>(vm, source, arguments, error);
}

inline std::unique_ptr<ProgramNode> parseFunctionForFunctionConstructor(VM& vm, const SourceCode& source, LexicallyScopedFeatures lexicallyScopedFeatures, ParserError& error, std::optional<int> functionConstructorParametersEndPosition)
{
    SwiftParseArguments arguments;
    arguments.lexicallyScopedFeatures = lexicallyScopedFeatures;
    arguments.isFunctionConstructor = true;
    arguments.functionConstructorParametersEndPosition = functionConstructorParametersEndPosition;
    return parseWithSwift<ProgramNode>(vm, source, arguments, error);
}

} // namespace JSC
