/*
 * Copyright (C) 2018-2019 Apple Inc. All rights reserved.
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
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. ``AS IS'' AND ANY
 * EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
 * OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

#include "Options.h"
#include "PropertyOffset.h"
#include "Structure.h"

namespace JSC {

enum class GetByIdMode : uint8_t {
    ProtoLoad = 0, // This must be zero to reuse the higher bits of the pointer as this ProtoLoad mode.
    Default = 1,
    Unset = 2,
    ArrayLength = 3,
    // op_get_length on a non-resizable typed array whose `length` is %TypedArray%.prototype's intrinsic getter
    // (structureID in defaultMode.structureID). Set only by the Swift LLInt's slow path, with watchpoints on the
    // prototype chain and on the getter's value that clear it.
    TypedArrayLength = 4,
    // op_get_by_id whose property is a JS getter on a prototype (protoLoadMode layout: base structureID, offset of
    // the GetterSetter in the holder, holder in cachedSlot's low 48 bits). Set only by the Swift LLInt's slow path,
    // under the same prototype-chain watchpoints as ProtoLoad; the Swift LLInt then calls the getter itself.
    ProtoGetter = 5,
    // op_get_by_id whose property is the base's own JS getter (defaultMode layout: structureID, the GetterSetter's
    // offset). Set only by the Swift LLInt's slow path; the Swift LLInt calls the getter itself.
    OwnGetter = 6,
};

struct GetByIdModeMetadataDefault {
    StructureID structureID;
    PropertyOffset cachedOffset;
    unsigned padding1;
};
static_assert(sizeof(GetByIdModeMetadataDefault) == 12);

struct GetByIdModeMetadataUnset {
    StructureID structureID;
    unsigned padding1;
    unsigned padding2;
};
static_assert(sizeof(GetByIdModeMetadataUnset) == 12);

struct GetByIdModeMetadataArrayLength {
    unsigned padding1;
    unsigned padding2;
    unsigned padding3;
};
static_assert(sizeof(GetByIdModeMetadataArrayLength) == 12);

struct GetByIdModeMetadataProtoLoad {
    StructureID structureID;
    PropertyOffset cachedOffset;
    // Always 64 bits wide, so that the enclosing union has one layout on every target and
    // storing the slot always clears the bytes that overlap mode and hitCountForLLIntCaching.
    uint64_t cachedSlot;
};
static_assert(sizeof(GetByIdModeMetadataProtoLoad) == 16);

// This union shares ProtoLoad's cachedSlot with "hitCountForLLIntCaching" and "mode".
// This is possible because these values must be zero if we use ProtoLoad mode.
union GetByIdModeMetadata {
    GetByIdModeMetadata()
    {
        defaultMode.structureID = StructureID();
        defaultMode.cachedOffset = 0;
        defaultMode.padding1 = 0;
        mode = GetByIdMode::Default;
        hitCountForLLIntCaching = Options::prototypeHitCountForLLIntCaching();
    }

    void clearToDefaultModeWithoutCache();
    void setUnsetMode(Structure*);
    void setArrayLengthMode();
    void setTypedArrayLengthMode(Structure*);
    void setProtoLoadMode(Structure*, PropertyOffset, JSObject*);
    void setProtoGetterMode(Structure*, PropertyOffset, JSObject*);
    void setOwnGetterMode(Structure*, PropertyOffset);

    struct {
        uint32_t padding1;
        uint32_t padding2;
        uint32_t padding3;
        uint16_t padding4;
        GetByIdMode mode;
        uint8_t hitCountForLLIntCaching; // This must be zero when we use ProtoLoad mode.
    };
    static constexpr ptrdiff_t offsetOfMode() { return OBJECT_OFFSETOF(GetByIdModeMetadata, mode); }
    GetByIdModeMetadataDefault defaultMode;
    GetByIdModeMetadataUnset unsetMode;
    GetByIdModeMetadataArrayLength arrayLengthMode;
    GetByIdModeMetadataProtoLoad protoLoadMode;
};
static_assert(sizeof(GetByIdModeMetadata) == 16);

inline void GetByIdModeMetadata::clearToDefaultModeWithoutCache()
{
    mode = GetByIdMode::Default;
    defaultMode.structureID = StructureID();
    defaultMode.cachedOffset = 0;
}

inline void GetByIdModeMetadata::setUnsetMode(Structure* structure)
{
    mode = GetByIdMode::Unset;
    unsetMode.structureID = structure->id();
    defaultMode.cachedOffset = 0;
}

inline void GetByIdModeMetadata::setArrayLengthMode()
{
    mode = GetByIdMode::ArrayLength;
    // We should clear the structure ID to avoid the old structure ID being saved.
    defaultMode.structureID = StructureID();
    defaultMode.cachedOffset = 0;
    // Prevent the prototype cache from ever happening.
    hitCountForLLIntCaching = 0;
}

inline void GetByIdModeMetadata::setTypedArrayLengthMode(Structure* structure)
{
    mode = GetByIdMode::TypedArrayLength;
    defaultMode.structureID = structure->id();
    defaultMode.cachedOffset = 0;
    hitCountForLLIntCaching = 0;
}

inline void GetByIdModeMetadata::setOwnGetterMode(Structure* structure, PropertyOffset offset)
{
    defaultMode.structureID = structure->id();
    defaultMode.cachedOffset = offset;
    defaultMode.padding1 = 0;
    mode = GetByIdMode::OwnGetter;
    hitCountForLLIntCaching = 0;
}

inline void GetByIdModeMetadata::setProtoGetterMode(Structure* structure, PropertyOffset offset, JSObject* holder)
{
    // The holder pointer fits in 48 bits, so storing it clears the bytes of mode and hitCountForLLIntCaching; mode is
    // written after it, and the hit count stays 0 (as ProtoLoad's).
    ASSERT(!(std::bit_cast<uintptr_t>(holder) >> 48));
    protoLoadMode.structureID = structure->id();
    protoLoadMode.cachedOffset = offset;
    protoLoadMode.cachedSlot = std::bit_cast<uintptr_t>(holder);
    mode = GetByIdMode::ProtoGetter;
}

inline void GetByIdModeMetadata::setProtoLoadMode(Structure* structure, PropertyOffset offset, JSObject* cachedSlot)
{
    // We rely on ProtoLoad being 0, or else the high bits of cachedSlot would write the wrong mode and hit count.
    static_assert(!static_cast<std::underlying_type_t<GetByIdMode>>(GetByIdMode::ProtoLoad));

    protoLoadMode.structureID = structure->id();
    protoLoadMode.cachedOffset = offset;

    // We know that this pointer will remain valid because it will be cleared by either a watchpoint fire or
    // during GC when we clear the LLInt caches.

    // The write to cachedSlot also writes the mode, since they overlap in the struct layout. We know that
    // the mode ProtoLoad is 0 by the static assertion above.
    protoLoadMode.cachedSlot = static_cast<uint64_t>(std::bit_cast<uintptr_t>(cachedSlot));

    ASSERT(mode == GetByIdMode::ProtoLoad);
    ASSERT(!hitCountForLLIntCaching);
    ASSERT(protoLoadMode.structureID == structure->id());
    ASSERT(protoLoadMode.cachedOffset == offset);
    ASSERT(protoLoadMode.cachedSlot == static_cast<uint64_t>(std::bit_cast<uintptr_t>(cachedSlot)));
}

} // namespace JSC
