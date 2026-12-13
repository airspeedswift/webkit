/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

// Inline JSONParseState and hot JSONParseSink definitions shared between LiteralParserSwiftFacade.cpp and
// LiteralParserSwift.swift (via LiteralParserSwiftBoundary), so the Swift Clang importer inlines per-token sink
// operations directly into the specialized Swift parser loops.

#pragma once

#include "LiteralParser.h"
#include "JSArray.h"
#include "JSCInlines.h"
#include "JSONCacheInlines.h"
#include "ObjectConstructor.h"
#include <array>
#include <optional>
#include <type_traits>
#include <utility>
#include <wtf/ForbidHeapAllocation.h>
#include <wtf/Range.h>
#include <wtf/SIMDHelpers.h>

namespace JSC {

enum class JSONParseFrameKind : uint8_t { None, Array, Object };

// The sink's characters are Swift's: 8-bit characters are uint8_t there (LiteralParserSwiftTypes.h), and
// Latin1Character here, which is a struct of one byte.
template<typename CharType> using SinkCharacter = std::conditional_t<std::is_same_v<CharType, Latin1Character>, uint8_t, CharType>;
template<typename SinkCharType> using StateCharacter = std::conditional_t<std::is_same_v<SinkCharType, uint8_t>, Latin1Character, SinkCharType>;

template<typename CharType> ALWAYS_INLINE std::span<const SinkCharacter<CharType>> sinkCharacters(std::span<const CharType> characters LIFETIME_BOUND)
{
    if constexpr (std::is_same_v<CharType, Latin1Character>)
        return byteCast<uint8_t>(characters);
    else
        return characters;
}

template<typename SinkCharType> ALWAYS_INLINE std::span<const StateCharacter<SinkCharType>> stateCharacters(std::span<const SinkCharType> characters LIFETIME_BOUND)
{
    if constexpr (std::is_same_v<SinkCharType, uint8_t>)
        return byteCast<Latin1Character>(characters);
    else
        return characters;
}

// Every value the parse makes, on the stack of the entry point, so the collector finds each one. The innermost
// container is `top`, a member, so its Structures stay on the stack too. The 32 frames around it are in
// `savedFrames`, also a member; frames beyond those, and every frame of a parse that records source ranges, are in
// `frames`, with their cells in `frameCells`. A sink for one mode parses only that mode.
template<typename CharType, JSONParseSinkMode sinkMode>
struct JSONParseState final : public JSONParseSink<SinkCharacter<CharType>, sinkMode> {
    WTF_FORBID_HEAP_ALLOCATION;
public:
    struct Frame {
        JSONParseFrameKind kind;
        unsigned elementStackBase;
        JSObject* container;
        Structure* structure;
        uint8_t structureNameIndex;
        // The pending property: a transition to propertyStructure at propertyOffset, or else propertyName.
        Structure* originalStructure;
        Structure* propertyStructure;
        PropertyOffset propertyOffset;
        Identifier propertyName;
    };

    JSONParseState(JSGlobalObject*, CodeBlock* nullOrCodeBlock, ParserMode, bool iterative, std::span<const CharType> input, JSONRanges*, Vector<JSONPData>* jsonpResults);
    ~JSONParseState();

    ParserMode mode() const { return sinkMode == JSONParseSinkMode::Strict ? StrictJSON : sinkMode == JSONParseSinkMode::Sloppy ? SloppyJSON : parserMode; }
    bool iterative() const { return sinkMode == JSONParseSinkMode::Any && isIterative; }
    JSONRanges* ranges() const { return sinkMode == JSONParseSinkMode::Any ? sourceRanges : nullptr; }

    ALWAYS_INLINE bool beginContainer(Frame&& frame, size_t start)
    {
        if (!ranges() && savedFrameCount < savedFrames.size()) [[likely]] {
            std::construct_at(&savedFrames[savedFrameCount++].frame, WTF::move(top));
            // Field by field: assigning the whole frame stores it to the stack and reads it back with loads wider
            // than those stores, which x86-64 does not forward from them.
            top.kind = frame.kind;
            top.elementStackBase = frame.elementStackBase;
            top.container = frame.container;
            top.structure = frame.structure;
            top.structureNameIndex = frame.structureNameIndex;
            top.originalStructure = frame.originalStructure;
            top.propertyStructure = frame.propertyStructure;
            top.propertyOffset = frame.propertyOffset;
            return true;
        }
        return beginContainerSlow(WTF::move(frame), start);
    }

    ALWAYS_INLINE bool endContainer(JSValue value, size_t end)
    {
        if (frames.isEmpty()) [[likely]] {
            RELEASE_ASSERT(savedFrameCount);
            top = WTF::move(savedFrames[--savedFrameCount].frame);
            return storeValue(value);
        }
        return endContainerSlow(value, end);
    }

    NEVER_INLINE bool beginContainerSlow(Frame&&, size_t start);
    NEVER_INLINE bool endContainerSlow(JSValue, size_t end);
    NEVER_INLINE bool deliver(JSValue);
    NEVER_INLINE bool storeProperty(Frame&, JSValue);
    NEVER_INLINE COLD bool throwOutOfMemory();
    NEVER_INLINE void recordValueRange(JSValue);
    NEVER_INLINE void growOutOfLineStorage(JSObject*, Structure* originalStructure, Structure* newStructure);
    template<typename KeyCharType> NEVER_INLINE void resolveKeySlow(std::span<const KeyCharType>, size_t charactersToEnd);
    NEVER_INLINE JSArray* materializeArray(unsigned stackBase);

    ALWAYS_INLINE bool storeTransition(Frame& frame, JSValue value)
    {
        JSObject* object = frame.container;
        Structure* newStructure = std::exchange(frame.propertyStructure, nullptr);
        Structure* originalStructure = frame.originalStructure;
        PropertyOffset offset = frame.propertyOffset;
        // Both capacities are zero while the properties still fit in inline storage, which
        // is the common case, and reading them means touching two Structures.
        if (offset >= firstOutOfLineOffset) [[unlikely]]
            growOutOfLineStorage(object, originalStructure, newStructure);

        validateOffset(offset);
        ASSERT(newStructure->isValidOffset(offset));
        // A property addition transition keeps the cell's type, inline flags, and indexing type,
        // so only the StructureID changes, and one barrier covers both stores.
        ASSERT(newStructure->typeInfo().type() == originalStructure->typeInfo().type());
        ASSERT(newStructure->indexingModeIncludingHistory() == originalStructure->indexingModeIncludingHistory());
        object->putDirectWithoutBarrier(offset, value);
        object->setStructureIDDirectly(newStructure->id());
        vm.writeBarrier(object);
        ASSERT(!newStructure->mayBePrototype());
        frame.structure = newStructure;
        return true;
    }

    // Same as deliver(), with the common cases of a parse without source ranges in line. A leaf value runs
    // no user code, so the object's structure is still the one its pending transition starts from, in any mode.
    template<bool isLeaf = false>
    ALWAYS_INLINE bool storeValue(JSValue value)
    {
        if (!iterative()) {
            if (top.kind == JSONParseFrameKind::Array) {
                elementStack.append(value);
                if (elementStack.hasOverflowed()) [[unlikely]]
                    return throwOutOfMemory();
                return true;
            }
            if (top.kind == JSONParseFrameKind::Object && (isLeaf || mode() == StrictJSON) && top.propertyStructure)
                return storeTransition(top, value);
        } else if (isLeaf && top.kind == JSONParseFrameKind::Object && top.propertyStructure)
            return storeTransition(top, value);
        return deliver(value);
    }

    ALWAYS_INLINE bool leafValue(JSValue value)
    {
        if (ranges())
            recordValueRange(value);
        return storeValue<true>(value);
    }

    JSGlobalObject* const globalObject;
    VM& vm;
    JSONCache& jsonCache;
    CodeBlock* const nullOrCodeBlock;
    static constexpr bool is8Bit = std::is_same_v<CharType, Latin1Character>;
    const ParserMode parserMode;
    const bool isIterative;
    const std::span<const CharType> input;
    JSONRanges* const sourceRanges;
    Vector<JSONPData>* const jsonpResults;
    Frame top { };
    // Slots [0, savedFrameCount) hold the saved frames. The rest were never constructed or hold a frame moved from by a
    // pop, which owns nothing, so a push constructs over them and only the saved ones are destroyed.
    union SavedFrame { SavedFrame() { } ~SavedFrame() { } Frame frame; };
    std::array<SavedFrame, 32> savedFrames;
    unsigned savedFrameCount { 0 };
    Vector<Frame, 16> frames;
    MarkedArgumentBuffer frameCells;
    MarkedArgumentBuffer elementStack;
    HashSet<JSObject*> visitedUnderscoreProto;
    Vector<JSONRanges::Entry, 8> rangesStack;
    JSONRanges::Entry lastValueRange;
    WTF::Range<unsigned> valueRange;
    std::optional<JSONCache::ParsingScope> parsingScope;
    Vector<JSONPPathEntry> jsonpPath;
    JSONPPathEntry jsonpEntry;
    JSValue result;
    ASCIILiteral errorMessage { };
    JSONParseFailure failure { };
};

// The state whose sink takes SinkCharType.
template<typename SinkCharType, JSONParseSinkMode sinkMode> using JSONParseStateFor = JSONParseState<StateCharacter<SinkCharType>, sinkMode>;

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::beginArray(size_t start)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    if (!state.iterative())
        return state.beginContainer({ .kind = JSONParseFrameKind::Array, .elementStackBase = static_cast<unsigned>(state.elementStack.size()) }, start);
    auto scope = DECLARE_THROW_SCOPE(state.vm);
    JSArray* array = constructEmptyArray(state.globalObject, nullptr);
    RETURN_IF_EXCEPTION(scope, false);
    return state.beginContainer({ .kind = JSONParseFrameKind::Array, .container = array }, start);
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::endArray(size_t end)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(state.top.kind == JSONParseFrameKind::Array);
    if (state.iterative())
        return state.endContainer(state.top.container, end);
    auto scope = DECLARE_THROW_SCOPE(state.vm);
    unsigned stackBase = state.top.elementStackBase;
    JSArray* array = state.elementStack.size() == stackBase ? constructEmptyArray(state.globalObject, nullptr) : state.materializeArray(stackBase);
    state.elementStack.shrink(stackBase);
    RETURN_IF_EXCEPTION(scope, false);
    return state.endContainer(array, end);
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::beginObject(size_t start)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    JSObject* object = constructEmptyObject(state.globalObject);
    Structure* structure = object->structure();
    uint8_t structureNameIndex = state.mode() == StrictJSON ? static_cast<uint8_t>(JSONCache::nameIndex(StructureID::encode(structure))) : 0;
    return state.beginContainer({ .kind = JSONParseFrameKind::Object, .container = object, .structure = structure, .structureNameIndex = structureNameIndex }, start);
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::endObject(size_t end)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(state.top.kind == JSONParseFrameKind::Object);
    return state.endContainer(state.top.container, end);
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE void JSONParseSink<CharType, sinkMode>::key(std::span<const CharType> characters NOESCAPE, size_t charactersToEnd)
{
    static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this).resolveKeySlow(stateCharacters(characters), charactersToEnd);
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE void JSONParseSink<CharType, sinkMode>::decodedKey(JSONParseInput8 characters8 NOESCAPE, JSONParseInput16 characters16 NOESCAPE)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    characters16.empty() ? state.resolveKeySlow(stateCharacters(characters8), 0) : state.resolveKeySlow(characters16, 0);
}

// The key and the colon after it at remaining, when JSONCache predicts them for the innermost object's Structure,
// which then becomes the pending property: their length, or 0.
template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE size_t JSONParseSink<CharType, sinkMode>::consumeCachedKey(std::span<const CharType> remaining NOESCAPE)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    auto& frame = state.top;
    RELEASE_ASSERT(frame.kind == JSONParseFrameKind::Object && state.mode() == StrictJSON && !state.iterative());
    Structure* structure = frame.structure;
    auto* entry = state.jsonCache.findName(StructureID::encode(structure), frame.structureNameIndex, stateCharacters(remaining));
    if (!entry)
        return 0;
    frame.originalStructure = structure;
    frame.structureNameIndex = static_cast<uint8_t>(entry->toNameIndex);
    frame.propertyStructure = entry->to.unvalidatedGet();
    frame.propertyOffset = entry->offset;
    return entry->textLength;
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::stringValue(size_t start, size_t length, bool cache)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(start <= state.input.size() && length <= state.input.size() - start);
    // These characters are the source text between the quotes, which is how LiteralParser's
    // currentStringIsSourceText() reads a string without escapes in strict JSON.
    JSString* string = state.jsonCache.makeJSString(state.vm, state.input.subspan(start, length), state.mode() == StrictJSON);
    if (cache) {
        // The source text from the opening quote to the closing one is exactly what a later match compares against.
        RELEASE_ASSERT(state.is8Bit && state.mode() == StrictJSON && start && length < state.input.size() - start);
        if constexpr (std::is_same_v<CharType, uint8_t>)
            state.jsonCache.addString(state.input.subspan(start - 1), length + 2, string);
    }
    return state.leafValue(string);
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::decodedStringValue(JSONParseInput8 characters8 NOESCAPE, JSONParseInput16 characters16 NOESCAPE)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    return state.leafValue(characters16.empty() ? state.jsonCache.makeJSString(state.vm, stateCharacters(characters8), false) : state.jsonCache.makeJSString(state.vm, characters16, false));
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::cachedStringValue(std::span<const CharType> remaining NOESCAPE, size_t& length)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    // JSONCache reads remaining as a string token from its opening quote.
    RELEASE_ASSERT(state.is8Bit && state.mode() == StrictJSON && !remaining.empty());
    if constexpr (std::is_same_v<CharType, uint8_t>) {
        StructureID keepAlive = state.top.propertyStructure ? StructureID::encode(state.top.propertyStructure) : StructureID();
        if (auto* entry = state.jsonCache.findOrCreateString(state.vm, stateCharacters(remaining), keepAlive)) {
            length = entry->textLength();
            return state.leafValue(entry->string());
        }
    }
    return true;
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::int32Value(int32_t value)
{
    return static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this).leafValue(jsNumber(value));
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::numberValue(double value)
{
    return static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this).leafValue(jsNumber(value));
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE bool JSONParseSink<CharType, sinkMode>::literalValue(JSONParseLiteral literal)
{
    return static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this).leafValue(literal == JSONParseLiteral::Null ? jsNull() : jsBoolean(literal == JSONParseLiteral::True));
}

template<typename CharType, JSONParseSinkMode sinkMode>
ALWAYS_INLINE double JSONParseSink<CharType, sinkMode>::parseNumber(std::span<const CharType> remaining NOESCAPE, size_t& length)
{
    auto result = WTF::parseJSONDouble(stateCharacters(remaining), length);
    if (!result)
        length = 0;
    return result.value_or(0);
}

} // namespace JSC
