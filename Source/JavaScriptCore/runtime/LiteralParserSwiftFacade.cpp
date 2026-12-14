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

// LiteralParser's entry points, which parse in Swift (LiteralParserSwift.swift), and the out-of-line slow paths of
// JSONParseState and JSONParseSink (LiteralParserSwiftInlines.h). This file is in the framework target, the one that
// compiles the Swift and so has its generated header.

#include "config.h"
#include "LiteralParser.h"

#include "ButterflyInlines.h"
#include "CodeBlock.h"
#include "DecimalNumberScanner.h"
#include "LiteralParserSwiftInlines.h"
#include "Lookup.h"

#include "JavaScriptCore-Swift.h"

#include "Lexer.lut.h"

namespace JSC {

// Whether a JSONP path entry's name is one of Keywords.table's, which a JSONP statement cannot name.
static bool isLexerKeyword(const Identifier& identifier)
{
    return JSC::mainTable.entry(identifier);
}

namespace {

constexpr unsigned maximumRangesStackRecursion = 4500;

struct JSONParseErrorMessageBuilder final : public JSONParseErrorMessage {
    StringBuilder builder { OverflowPolicy::RecordOverflow };
};

} // namespace

template<typename CharType, JSONParseSinkMode sinkMode>
JSONParseState<CharType, sinkMode>::JSONParseState(JSGlobalObject* globalObject, CodeBlock* nullOrCodeBlock, ParserMode mode, bool iterative, std::span<const CharType> input, JSONRanges* ranges, Vector<JSONPData>* jsonpResults)
    : globalObject(globalObject)
    , vm(globalObject->vm())
    , jsonCache(vm.jsonCache())
    , m_emptyObjectStructure(globalObject->objectStructureForObjectConstructor())
    , m_emptyObjectStructureID(globalObject->objectStructureIDForObjectConstructor())
    , m_emptyObjectNameIndex(static_cast<uint8_t>(JSONCache::nameIndex(m_emptyObjectStructureID)))
    , m_defaultObjectAllocator(vm.cellSpace().allocatorFor(JSFinalObject::allocationSize(JSFinalObject::defaultInlineCapacity), AllocatorForMode::EnsureAllocator).localAllocator())
    , m_emptyArrayStructure(globalObject->arrayStructureForIndexingTypeDuringAllocation(ArrayWithUndecided))
    , nullOrCodeBlock(nullOrCodeBlock)
    , parserMode(mode)
    , isIterative(iterative)
    , input(input)
    , sourceRanges(ranges)
    , jsonpResults(jsonpResults)
{
    ASSERT(m_emptyObjectStructure->id() == m_emptyObjectStructureID);
    RELEASE_ASSERT(m_defaultObjectAllocator);
    // Source ranges are recorded only by the iterative parse, which keeps every frame in frames.
    RELEASE_ASSERT(!ranges || iterative);
    RELEASE_ASSERT(sinkMode == JSONParseSinkMode::Any || (!iterative && mode == this->mode()));
}

template<typename CharType, JSONParseSinkMode sinkMode>
JSONParseState<CharType, sinkMode>::~JSONParseState()
{
    static_assert(sizeof(Frame) == 32 && sizeof(SavedFrame) == 32);
    static_assert(std::is_trivially_copyable_v<Frame> && std::is_trivially_destructible_v<Frame> && std::is_trivially_destructible_v<SavedFrame>);
    static_assert(!std::is_copy_constructible_v<JSONParseState> && !std::is_move_constructible_v<JSONParseState>);
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE COLD bool JSONParseState<CharType, sinkMode>::throwOutOfMemory()
{
    auto scope = DECLARE_THROW_SCOPE(vm);
    throwOutOfMemoryError(globalObject, scope);
    return false;
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE COLD JSArray* JSONParseState<CharType, sinkMode>::createEmptyArraySlow()
{
    auto scope = DECLARE_THROW_SCOPE(vm);
    throwOutOfMemoryError(globalObject, scope);
    return nullptr;
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE JSObject* JSONParseState<CharType, sinkMode>::createDefaultEmptyObjectSlow()
{
    return JSFinalObject::createDefaultEmptyObject(globalObject);
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE void JSONParseState<CharType, sinkMode>::recordValueRange(JSValue value)
{
    lastValueRange = { ranges()->record(value), valueRange, { } };
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE void JSONParseState<CharType, sinkMode>::growOutOfLineStorage(JSObject* object, StructureID originalStructureID, StructureID newStructureID)
{
    Structure* originalStructure = originalStructureID.decode();
    Structure* newStructure = newStructureID.decode();
    if (originalStructure->outOfLineCapacity() == newStructure->outOfLineCapacity())
        return;
    ASSERT(newStructure != originalStructure);
    EnsureStillAliveScope keepAlive(newStructure);
    Butterfly* newButterfly = object->allocateMoreOutOfLineStorage(vm, originalStructure->outOfLineCapacity(), newStructure->outOfLineCapacity());
    object->nukeStructureAndSetButterfly(vm, originalStructureID, newButterfly);
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE bool JSONParseState<CharType, sinkMode>::beginContainerSlow(Frame&& frame, size_t start)
{
    if (ranges()) {
        if (rangesStack.size() >= maximumRangesStackRecursion) [[unlikely]] {
            auto scope = DECLARE_THROW_SCOPE(vm);
            throwStackOverflowError(globalObject, scope);
            return false;
        }
        RELEASE_ASSERT(start <= input.size());
        WTF::Range<unsigned> range { static_cast<unsigned>(start) };
        if (frame.kind == JSONParseFrameKind::Array)
            rangesStack.append({ ranges()->record(frame.container), range, JSONRanges::Array { } });
        else
            rangesStack.append({ ranges()->record(frame.container), range, JSONRanges::Object { } });
    }
    frameCells.append(top.container ? JSValue(top.container) : jsNull());
    frameCells.append(top.structureID ? JSValue(top.structureID.decode()) : jsNull());
    frameCells.append(top.propertyStructureID ? JSValue(top.propertyStructureID.decode()) : jsNull());
    if (frameCells.hasOverflowed()) [[unlikely]]
        return throwOutOfMemory();
    frames.append(std::exchange(top, WTF::move(frame)));
    return true;
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE bool JSONParseState<CharType, sinkMode>::endContainerSlow(JSValue value, size_t end)
{
    RELEASE_ASSERT(!frames.isEmpty() && frameCells.size() >= 3);
    if (ranges()) {
        auto entry = rangesStack.takeLast();
        RELEASE_ASSERT(entry.range.begin() <= end && end <= input.size());
        entry.range = { entry.range.begin(), static_cast<unsigned>(end) };
        lastValueRange = WTF::move(entry);
    }
    top = frames.takeLast();
    frameCells.shrink(frameCells.size() - 3);
    return storeValue(value);
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE bool JSONParseState<CharType, sinkMode>::deliver(JSValue value)
{
    switch (top.kind) {
    case JSONParseFrameKind::None:
        result = value;
        if (ranges())
            ranges()->setRoot(WTF::move(lastValueRange));
        return true;
    case JSONParseFrameKind::Array: {
        auto scope = DECLARE_THROW_SCOPE(vm);
        JSArray* array = asArray(top.container);
        array->putDirectIndex(globalObject, array->length(), value);
        RETURN_IF_EXCEPTION(scope, false);
        if (ranges())
            std::get<JSONRanges::Array>(rangesStack.last().properties).append(WTF::move(lastValueRange));
        return true;
    }
    case JSONParseFrameKind::Object:
    case JSONParseFrameKind::ObjectWithName:
        return storeProperty(top, value);
    }
    RELEASE_ASSERT_NOT_REACHED();
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE bool JSONParseState<CharType, sinkMode>::storeProperty(Frame& frame, JSValue value)
{
    JSObject* object = frame.container;
    Identifier ident;

    if (frame.kind == JSONParseFrameKind::ObjectWithName) {
        RELEASE_ASSERT(!pendingPropertyNames.isEmpty());
        ident = pendingPropertyNames.takeLast();
        frame.kind = JSONParseFrameKind::Object;
    } else if (mode() != StrictJSON && frame.propertyStructureID && object->structureID() != frame.structureID) [[unlikely]] {
        // After a nested value, user code may have run (e.g. due to a __proto__ setter in a nested object), which may
        // have changed the structure of the object. This invalidates any cached transition, so reset it to Identifier
        // to take the slow path. StrictJSON runs no user code.
        ident = Identifier::fromUid(vm, frame.propertyStructureID.decode()->transitionPropertyName());
        frame.propertyStructureID = { };
    } else if (frame.propertyStructureID)
        return storeTransition(frame, value);

    auto scope = DECLARE_THROW_SCOPE(vm);
    RELEASE_ASSERT(!ident.isNull());
    if (mode() != StrictJSON && ident == vm.propertyNames->underscoreProto) [[unlikely]] {
        if (!visitedUnderscoreProto.add(object).isNewEntry) [[unlikely]] {
            errorMessage = "Attempted to redefine __proto__ property"_s;
            return false;
        }
        PutPropertySlot slot(object, nullOrCodeBlock && nullOrCodeBlock->ownerExecutable()->isInStrictContext());
        JSValue(object).put(globalObject, ident, value, slot);
        RETURN_IF_EXCEPTION(scope, false);
        m_emptyArrayStructure = globalObject->arrayStructureForIndexingTypeDuringAllocation(ArrayWithUndecided);
    } else {
        if (std::optional<uint32_t> index = parseIndex(ident)) {
            object->putDirectIndex(globalObject, index.value(), value);
            RETURN_IF_EXCEPTION(scope, false);
        } else
            object->putDirect(vm, ident, value);
        if (ranges())
            std::get<JSONRanges::Object>(rangesStack.last().properties).set(ident.impl(), WTF::move(lastValueRange));
    }
    if (!ranges()) {
        frame.structureID = object->structureID();
        if (mode() == StrictJSON)
            frame.structureNameIndex = static_cast<uint8_t>(JSONCache::nameIndex(frame.structureID));
    }
    return true;
}

template<typename CharType, JSONParseSinkMode sinkMode> template<typename KeyCharType>
NEVER_INLINE void JSONParseState<CharType, sinkMode>::resolveKeySlow(std::span<const KeyCharType> key, size_t charactersToEnd)
{
    Frame& frame = top;
    RELEASE_ASSERT(frame.kind == JSONParseFrameKind::Object);
    auto existingProperty = [&](Structure* structure, PropertyOffset offset) ALWAYS_INLINE_LAMBDA {
        StructureID structureID = StructureID::encode(structure);
        if (mode() == StrictJSON)
            frame.structureNameIndex = static_cast<uint8_t>(JSONCache::nameIndex(structureID));
        frame.propertyStructureID = structureID;
        frame.propertyOffset = offset;
    };
    auto uncachedProperty = [&](Identifier&& ident) ALWAYS_INLINE_LAMBDA {
        frame.propertyStructureID = { };
        pendingPropertyNames.append(WTF::move(ident));
        frame.kind = JSONParseFrameKind::ObjectWithName;
    };

    // LiteralParser.cpp's iterative parse() makes an Identifier for every key and caches no transitions, so the
    // JSONCache sees the same calls here. Without source ranges, the property addition putDirect would make is taken
    // directly.
    if (iterative()) {
        Ref<AtomStringImpl> ident = jsonCache.makeIdentifier(vm, key);
        if (!ranges()) {
            Structure* originalStructure = frame.container->structure();
            ASSERT(originalStructure->id() == frame.structureID);
            if (!originalStructure->isDictionary()) {
                PropertyOffset offset = 0;
                if (Structure* newStructure = Structure::addPropertyTransitionToExistingStructure(originalStructure, ident.ptr(), 0, offset)) {
                    if (mode() == StrictJSON || (newStructure->transitionPropertyName() != vm.propertyNames->underscoreProto && visitedUnderscoreProto.isEmpty()))
                        return existingProperty(newStructure, offset);
                }
            }
        }
        return uncachedProperty(Identifier::fromString(vm, WTF::move(ident)));
    }

    Structure* originalStructure = frame.container->structure();
    ASSERT(originalStructure->id() == frame.structureID);

    if (Structure* transition = originalStructure->trySingleTransition()) {
        // This check avoids hash lookup and refcount churn in the common case of a matching single transition.
        // We don't want to follow property addition transitions if the property name is a symbol.
        SUPPRESS_UNCOUNTED_ARG if (transition->transitionKind() == TransitionKind::PropertyAddition
            && !transition->transitionPropertyAttributes()
            && !transition->transitionPropertyName()->isSymbol() && WTF::equal(transition->transitionPropertyName(), key)) {
            if (mode() == StrictJSON) {
                // JSONCache records a Latin1 name read from the source without escapes (charactersToEnd counts from
                // its first character to the end of the source, or is 0) when a name shorter than a stride of 8-bit
                // source has a whole stride after its opening quote.
                SUPPRESS_UNCOUNTED_LOCAL UniquedStringImpl* name = transition->transitionPropertyName();
                constexpr size_t stride8 = SIMD::stride<uint8_t>;
                if (charactersToEnd && name->is8Bit() && (sizeof(KeyCharType) == 2 || name->length() >= stride8 || charactersToEnd >= stride8))
                    jsonCache.addName(originalStructure, transition, transition->transitionOffset());
                return existingProperty(transition, transition->transitionOffset());
            }
            if (transition->transitionPropertyName() != vm.propertyNames->underscoreProto && visitedUnderscoreProto.isEmpty())
                return existingProperty(transition, transition->transitionOffset());
        }
    } else if (!originalStructure->isDictionary()) {
        // A decoded key is cached only at the width of the source.
        bool isCacheable = mode() == StrictJSON && (sizeof(KeyCharType) == 1 || !is8Bit);
        if (isCacheable) {
            if (Structure* transition = jsonCache.getTransition(originalStructure, key)) {
                PropertyOffset offset = transition->transitionOffset();
                jsonCache.addPrefixedName(originalStructure, transition, offset);
                return existingProperty(transition, offset);
            }
        }
        // This check avoids refcount churn in the common case of a cached Identifier.
        if (SUPPRESS_UNCOUNTED_LOCAL AtomStringImpl* ident = jsonCache.existingIdentifier(vm, key)) {
            PropertyOffset offset = 0;
            Structure* newStructure = Structure::addPropertyTransitionToExistingStructure(originalStructure, ident, 0, offset);
            if (newStructure) [[likely]] {
                if (mode() == StrictJSON) {
                    if (isCacheable) {
                        jsonCache.addTransition(originalStructure, newStructure, key);
                        jsonCache.addPrefixedName(originalStructure, newStructure, offset);
                    }
                    return existingProperty(newStructure, offset);
                }
                if (newStructure->transitionPropertyName() != vm.propertyNames->underscoreProto && visitedUnderscoreProto.isEmpty())
                    return existingProperty(newStructure, offset);
            }
            return uncachedProperty(Identifier::fromString(vm, ident));
        }
    }
    uncachedProperty(Identifier::fromString(vm, jsonCache.makeIdentifier(vm, key)));
}

template<typename CharType, JSONParseSinkMode sinkMode>
NEVER_INLINE JSArray* JSONParseState<CharType, sinkMode>::materializeArray(unsigned stackBase)
{
    auto scope = DECLARE_THROW_SCOPE(vm);

    RELEASE_ASSERT(stackBase < elementStack.size());
    unsigned length = elementStack.size() - stackBase;
    std::span<const JSValue> values = elementStack.span().subspan(stackBase);

    // putDirectIndex would have discovered this while growing the butterfly one element at a time.
    IndexingType indexingType = ArrayWithInt32;
    for (JSValue value : values) {
        if (value.isInt32())
            continue;
        if (value.isDouble()) {
            indexingType = ArrayWithDouble;
            continue;
        }
        indexingType = ArrayWithContiguous;
        break;
    }

    Structure* structure = globalObject->arrayStructureForIndexingTypeDuringAllocation(indexingType);
    IndexingType actualIndexingType = structure->indexingType();
    if (!hasAnyArrayStorage(actualIndexingType) && length <= MAX_STORAGE_VECTOR_LENGTH) [[likely]] {
        ASSERT(!structure->outOfLineCapacity());
        unsigned vectorLength = Butterfly::optimalContiguousVectorLength(static_cast<size_t>(0), length);
        void* memory = vm.auxiliarySpace().allocate(
            vm,
            Butterfly::totalSize(0, 0, true, vectorLength * sizeof(EncodedJSValue)),
            nullptr, AllocationFailureMode::ReturnNull);
        if (memory) [[likely]] {
            Butterfly* butterfly = Butterfly::fromBase(memory, 0, 0);
            butterfly->setVectorLength(vectorLength);
            butterfly->setPublicLength(length);
            WTF_ALLOW_UNSAFE_BUFFER_USAGE_BEGIN
            if (hasDouble(actualIndexingType)) {
                // JSON has no NaN, so every element can be stored as a double.
                auto data = unsafeMakeSpan(butterfly->contiguousDouble().data(), length);
                for (unsigned i = 0; i < length; ++i)
                    data[i] = values[i].asNumber();
            } else {
                auto dst = unsafeMakeSpan(std::bit_cast<JSValue*>(butterfly->contiguous().data()), length);
                WTF::copyElements(dst, values);
            }
            WTF_ALLOW_UNSAFE_BUFFER_USAGE_END
            Butterfly::clearRange(actualIndexingType, butterfly, length, vectorLength);
            return JSArray::createWithButterfly(vm, nullptr, structure, butterfly);
        }
    }

    // Array storage shapes take the general path, and so do lengths beyond what a contiguous vector
    // can hold and allocation failures, which have to report out of memory rather than crash.
    JSArray* array = constructEmptyArray(globalObject, nullptr);
    RETURN_IF_EXCEPTION(scope, nullptr);
    for (unsigned i = 0; i < length; ++i) {
        array->putDirectIndex(globalObject, i, values[i]);
        RETURN_IF_EXCEPTION(scope, nullptr);
    }
    return array;
}

template<typename CharType, JSONParseSinkMode sinkMode>
void JSONParseSink<CharType, sinkMode>::beginCacheScope()
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(!state.parsingScope);
    state.parsingScope.emplace(state.jsonCache);
}

template<typename CharType, JSONParseSinkMode sinkMode>
void JSONParseSink<CharType, sinkMode>::setValueRange(size_t start, size_t end)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(start <= end && end <= state.input.size());
    state.valueRange = { static_cast<unsigned>(start), static_cast<unsigned>(end) };
}

template<typename CharType, JSONParseSinkMode sinkMode>
void JSONParseSink<CharType, sinkMode>::fail(JSONParseFailure failure)
{
    static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this).failure = failure;
}

static_assert(maxMantissaDigitsForDecimalNumber == 19);
static_assert(JSONPPathEntryTypeDeclareVar == 0 && JSONPPathEntryTypeDot == 1 && JSONPPathEntryTypeLookup == 2 && JSONPPathEntryTypeCall == 3);

template<typename CharType, JSONParseSinkMode sinkMode>
bool JSONParseSink<CharType, sinkMode>::appendJSONPPathEntry(uint8_t type, size_t start, size_t length, int32_t index)
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(state.jsonpResults && type <= JSONPPathEntryTypeCall && index >= 0 && start <= state.input.size() && length <= state.input.size() - start);
    if (type == JSONPPathEntryTypeCall) {
        state.jsonpPath.last().m_type = JSONPPathEntryTypeCall;
        state.jsonpEntry = state.jsonpPath.last();
        return true;
    }
    // A statement's path starts empty: endJSONPValue() moves the last one into its JSONPData.
    if (state.jsonpPath.isEmpty())
        state.jsonpEntry = { };
    state.jsonpEntry.m_type = static_cast<JSONPPathEntryType>(type);
    if (type == JSONPPathEntryTypeLookup)
        state.jsonpEntry.m_pathIndex = index;
    else
        state.jsonpEntry.m_pathEntryName = Identifier::fromString(state.vm, state.input.subspan(start, length));
    state.jsonpPath.append(state.jsonpEntry);
    return !isLexerKeyword(state.jsonpEntry.m_pathEntryName);
}

template<typename CharType, JSONParseSinkMode sinkMode>
void JSONParseSink<CharType, sinkMode>::beginJSONPValue()
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(state.jsonpResults);
    state.jsonpResults->append(JSONPData());
    state.result = { };
}

template<typename CharType, JSONParseSinkMode sinkMode>
void JSONParseSink<CharType, sinkMode>::endJSONPValue()
{
    auto& state = static_cast<JSONParseStateFor<CharType, sinkMode>&>(*this);
    RELEASE_ASSERT(state.jsonpResults && !state.jsonpResults->isEmpty() && state.result);
    state.jsonpResults->last().m_value.set(state.vm, state.result);
    state.jsonpResults->last().m_path.swap(state.jsonpPath);
}

// The parser's frames leave copies of the values they made in stack slots that a later call may reserve without
// writing, where the conservative scan would keep the previous result alive. Clear the stack they used.
template<size_t size>
NEVER_INLINE static void clearParserStack()
{
    std::array<uintptr_t, size / sizeof(uintptr_t)> stack { };
    asm volatile("" : : "r"(stack.data()) : "memory");
}

template<JSONParseSinkMode sinkMode, typename CharType>
NEVER_INLINE static JSValue parseWithSink(JSGlobalObject* globalObject, CodeBlock* nullOrCodeBlock, std::span<const CharType> characters, ParserMode mode, JSONParseEntry entry, bool iterative, String& errorMessage, JSONParseFailure& failure, JSONRanges* ranges, Vector<JSONPData>* jsonpResults, bool needsFullSourceInfo)
{
    auto scope = DECLARE_THROW_SCOPE(globalObject->vm());
    JSONParseState<CharType, sinkMode> state(globalObject, nullOrCodeBlock, mode, iterative, characters, ranges, jsonpResults);
    bool succeeded;
    if constexpr (sinkMode == JSONParseSinkMode::Strict && std::is_same_v<CharType, Latin1Character>)
        succeeded = JavaScriptCore::jsonParseStrict8(sinkCharacters(characters), static_cast<uint8_t>(entry), state);
    else if constexpr (sinkMode == JSONParseSinkMode::Strict)
        succeeded = JavaScriptCore::jsonParseStrict16(sinkCharacters(characters), static_cast<uint8_t>(entry), state);
    else if constexpr (sinkMode == JSONParseSinkMode::Sloppy && std::is_same_v<CharType, Latin1Character>)
        succeeded = JavaScriptCore::jsonParseSloppy8(sinkCharacters(characters), state);
    else if constexpr (sinkMode == JSONParseSinkMode::Sloppy)
        succeeded = JavaScriptCore::jsonParseSloppy16(sinkCharacters(characters), state);
    else if constexpr (std::is_same_v<CharType, Latin1Character>)
        succeeded = JavaScriptCore::jsonParse8(sinkCharacters(characters), static_cast<uint8_t>(entry), iterative, !!ranges, needsFullSourceInfo, state);
    else
        succeeded = JavaScriptCore::jsonParse16(sinkCharacters(characters), static_cast<uint8_t>(entry), iterative, !!ranges, needsFullSourceInfo, state);
    clearParserStack<1024>();
    if (succeeded) {
        RELEASE_ASSERT(!scope.exception());
        RELEASE_ASSERT(state.top.kind == JSONParseFrameKind::None && !state.savedFrameCount && state.frames.isEmpty() && state.pendingPropertyNames.isEmpty() && state.rangesStack.isEmpty() && state.elementStack.isEmpty());
        RELEASE_ASSERT(state.result);
        RELEASE_ASSERT(entry != JSONParseEntry::PrimitiveValue || state.result.isPrimitive());
        RELEASE_ASSERT(entry != JSONParseEntry::Program || !jsonpResults->isEmpty());
        return state.result;
    }
    errorMessage = state.errorMessage;
    failure = state.failure;
    return { };
}

template<typename CharType, JSONReviverMode reviverMode>
JSValue LiteralParser<CharType, reviverMode>::parse(JSONParseEntry entry, JSONRanges* ranges, Vector<JSONPData>* jsonpResults, bool needsFullSourceInfo)
{
    // A reviver and a program parse iteratively, and so do JSON.parse and eval when the recursive parse is turned off.
    bool iterative = reviverMode == JSONReviverMode::Enabled || entry == JSONParseEntry::Program || (entry != JSONParseEntry::PrimitiveValue && !Options::useRecursiveJSONParse());
    // JSON.parse and eval parse with a sink for their one mode.
    if (!iterative && m_mode == StrictJSON && (entry == JSONParseEntry::Value || entry == JSONParseEntry::PrimitiveValue))
        return parseWithSink<JSONParseSinkMode::Strict>(m_globalObject, m_nullOrCodeBlock, m_characters, m_mode, entry, iterative, m_errorMessage, m_failure, ranges, jsonpResults, needsFullSourceInfo);
    if (!iterative && m_mode == SloppyJSON && entry == JSONParseEntry::Eval)
        return parseWithSink<JSONParseSinkMode::Sloppy>(m_globalObject, m_nullOrCodeBlock, m_characters, m_mode, entry, iterative, m_errorMessage, m_failure, ranges, jsonpResults, needsFullSourceInfo);
    // A reviver or a program runs over the stack the dead state used, where a stale copy of a cell pointer would be
    // found by the conservative scan and keep the previous result alive. Clear it too.
    JSValue result = parseWithSink<JSONParseSinkMode::Any>(m_globalObject, m_nullOrCodeBlock, m_characters, m_mode, entry, iterative, m_errorMessage, m_failure, ranges, jsonpResults, needsFullSourceInfo);
    clearParserStack<sizeof(JSONParseState<CharType, JSONParseSinkMode::Any>) + 1024>();
    return result;
}

bool JSONParseErrorMessage::append(JSONParseInput8 characters8 NOESCAPE, JSONParseInput16 characters16 NOESCAPE)
{
    auto& builder = static_cast<JSONParseErrorMessageBuilder&>(*this).builder;
    builder.append(characters8);
    builder.append(characters16);
    return !builder.hasOverflowed();
}

void JSONParseErrorMessage::clear()
{
    static_cast<JSONParseErrorMessageBuilder&>(*this).builder.clear();
}

// The message is made from the characters only when it is asked for: every caller asks while the parser, and the
// characters its caller keeps alive for it, are unchanged.
template<typename CharType, JSONReviverMode reviverMode>
String LiteralParser<CharType, reviverMode>::getErrorMessage() const
{
    if (!m_errorMessage.isEmpty())
        return makeString("JSON Parse error: "_s, m_errorMessage);
    JSONParseErrorMessageBuilder message;
    if constexpr (std::is_same_v<CharType, Latin1Character>)
        JavaScriptCore::jsonParseErrorMessage8(sinkCharacters(m_characters), m_failure, message);
    else
        JavaScriptCore::jsonParseErrorMessage16(sinkCharacters(m_characters), m_failure, message);
    return message.builder.toString();
}

template class LiteralParser<Latin1Character, JSONReviverMode::Enabled>;
template class LiteralParser<char16_t, JSONReviverMode::Enabled>;
template class LiteralParser<Latin1Character, JSONReviverMode::Disabled>;
template class LiteralParser<char16_t, JSONReviverMode::Disabled>;

template struct JSONParseState<Latin1Character, JSONParseSinkMode::Strict>;
template struct JSONParseState<char16_t, JSONParseSinkMode::Strict>;
template struct JSONParseState<Latin1Character, JSONParseSinkMode::Sloppy>;
template struct JSONParseState<char16_t, JSONParseSinkMode::Sloppy>;
template struct JSONParseState<Latin1Character, JSONParseSinkMode::Any>;
template struct JSONParseState<char16_t, JSONParseSinkMode::Any>;

#define INSTANTIATE_JSON_PARSE_RESOLVE_KEY(CharType, sinkMode) \
    template void JSONParseState<CharType, sinkMode>::resolveKeySlow<Latin1Character>(std::span<const Latin1Character>, size_t); \
    template void JSONParseState<CharType, sinkMode>::resolveKeySlow<char16_t>(std::span<const char16_t>, size_t);

INSTANTIATE_JSON_PARSE_RESOLVE_KEY(Latin1Character, JSONParseSinkMode::Strict)
INSTANTIATE_JSON_PARSE_RESOLVE_KEY(char16_t, JSONParseSinkMode::Strict)
INSTANTIATE_JSON_PARSE_RESOLVE_KEY(Latin1Character, JSONParseSinkMode::Sloppy)
INSTANTIATE_JSON_PARSE_RESOLVE_KEY(char16_t, JSONParseSinkMode::Sloppy)
INSTANTIATE_JSON_PARSE_RESOLVE_KEY(Latin1Character, JSONParseSinkMode::Any)
INSTANTIATE_JSON_PARSE_RESOLVE_KEY(char16_t, JSONParseSinkMode::Any)
#undef INSTANTIATE_JSON_PARSE_RESOLVE_KEY

template class JSONParseSink<uint8_t, JSONParseSinkMode::Strict>;
template class JSONParseSink<char16_t, JSONParseSinkMode::Strict>;
template class JSONParseSink<uint8_t, JSONParseSinkMode::Sloppy>;
template class JSONParseSink<char16_t, JSONParseSinkMode::Sloppy>;
template class JSONParseSink<uint8_t, JSONParseSinkMode::Any>;
template class JSONParseSink<char16_t, JSONParseSinkMode::Any>;

// Swift moves a noncopyable C++ type that is trivially destructible by copying its bytes, without the move constructor.
static_assert(!std::is_trivially_destructible_v<JSONParseSink8> && !std::is_trivially_destructible_v<JSONParseSink16> && !std::is_trivially_destructible_v<JSONParseErrorMessage>);

} // namespace JSC
