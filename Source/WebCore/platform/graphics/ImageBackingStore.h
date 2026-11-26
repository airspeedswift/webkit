/*
 * Copyright (C) 2016 Apple Inc. All rights reserved.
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

#include "Color.h"
#include "IntRect.h"
#include "IntSize.h"
#include "NativeImage.h"
#include "SharedBuffer.h"
#include <wtf/RefPtr.h>
#include <wtf/StdLibExtras.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMallocInlines.h>
#include <wtf/ThreadSafeRefCounted.h>

namespace WebCore {

#if USE(CAIRO)
// Due to the pixman 16.16 floating point representation, cairo is not able to handle
// images whose size is bigger than 32768.
static const int cairoMaxImageSize = 32768;
#endif

class ImageBackingStorePixelOwner;

inline std::span<uint32_t> imageBackingStorePixels(ImageBackingStorePixelOwner& owner LIFETIME_BOUND);

class ImageBackingStore : public ThreadSafeRefCounted<ImageBackingStore> {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(ImageBackingStore);
public:
    static RefPtr<ImageBackingStore> create(const IntSize& size, bool premultiplyAlpha = true)
    {
        Ref backingStore = adoptRef(*new ImageBackingStore(size, premultiplyAlpha));
        if (!backingStore->m_pixels)
            return nullptr;
        return backingStore;
    }

    ~ImageBackingStore();

    PlatformImagePtr image() const;

    const IntSize& size() const LIFETIME_BOUND { return m_size; }

private:
    friend class ImageBackingStorePixelOwner;
    friend std::span<uint32_t> imageBackingStorePixels(ImageBackingStorePixelOwner&);

    // A store of other's size and alpha mode holding a copy of its pixels, made without the zero fill of
    // create(size): every pixel is written by the copy.
    static Ref<ImageBackingStore> createCopy(const ImageBackingStore& other)
    {
        return adoptRef(*new ImageBackingStore(other));
    }

    // Only the constructor calls these: Swift sees the store through a view of its pixels, so nothing it can call may
    // replace or write them.
    bool setSize(const IntSize& size)
    {
        if (size.isEmpty())
            return false;

        Vector<uint8_t> buffer;
        size_t bufferSize = size.area() * sizeof(uint32_t);

        if (!buffer.tryReserveCapacity(bufferSize))
            return false;

        buffer.grow(bufferSize);
        m_pixels = FragmentedSharedBuffer::DataSegment::create(WTF::move(buffer));
        m_pixelsSpan = spanReinterpretCast<uint32_t>(spanConstCast<uint8_t>(protect(m_pixels)->span()));
        m_size = size;
        clear();
        return true;
    }

    void clear()
    {
        zeroSpan(m_pixelsSpan);
    }

    ImageBackingStore(const IntSize& size, bool premultiplyAlpha = true)
        : m_premultiplyAlpha(premultiplyAlpha)
    {
        ASSERT(!size.isEmpty());
        RELEASE_ASSERT(setSize(size));
    }

    explicit ImageBackingStore(const ImageBackingStore& other)
        : m_premultiplyAlpha(other.m_premultiplyAlpha)
    {
        auto bytes = asBytes(other.m_pixelsSpan);
        Vector<uint8_t> buffer;
        RELEASE_ASSERT(buffer.tryReserveCapacity(bytes.size()));
        buffer.append(bytes);
        m_pixels = FragmentedSharedBuffer::DataSegment::create(WTF::move(buffer));
        m_pixelsSpan = spanReinterpretCast<uint32_t>(spanConstCast<uint8_t>(protect(m_pixels)->span()));
        m_size = other.m_size;
    }

    // m_pixels type should be identical to the one set in ImageBackingStoreCairo.cpp
    RefPtr<FragmentedSharedBuffer::DataSegment> m_pixels;
    std::span<uint32_t> m_pixelsSpan;
    IntSize m_size;
    bool m_premultiplyAlpha { true };
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(.ref, .deref) SWIFT_UNCHECKED_SENDABLE;

inline ImageBackingStore::~ImageBackingStore() = default;

// A backing store together with the only writable view of its pixels, for decoders written in Swift.
// The view is reachable only through the owner, which is made with its store and cannot be copied, so
// no two views of one store's pixels exist at once.
class ImageBackingStorePixelOwner {
    WTF_MAKE_NONCOPYABLE(ImageBackingStorePixelOwner);
public:
    static ImageBackingStorePixelOwner create(const IntSize& size, bool premultiplyAlpha)
    {
        return ImageBackingStorePixelOwner { ImageBackingStore::create(size, premultiplyAlpha) };
    }

    ImageBackingStorePixelOwner(ImageBackingStorePixelOwner&&);
    ~ImageBackingStorePixelOwner();

    ImageBackingStore* store() const { return m_store.get(); }

    // An owner of a new store with a copy of this one's size, alpha mode and pixels, or of no store if this has none.
    ImageBackingStorePixelOwner copy() const
    {
        if (!m_store)
            return ImageBackingStorePixelOwner { nullptr };
        return ImageBackingStorePixelOwner { ImageBackingStore::createCopy(*m_store) };
    }

private:
    friend std::span<uint32_t> imageBackingStorePixels(ImageBackingStorePixelOwner&);

    explicit ImageBackingStorePixelOwner(RefPtr<ImageBackingStore>&& store)
        : m_store(WTF::move(store))
    {
    }

    RefPtr<ImageBackingStore> m_store;
};

inline ImageBackingStorePixelOwner::ImageBackingStorePixelOwner(ImageBackingStorePixelOwner&&) = default;
inline ImageBackingStorePixelOwner::~ImageBackingStorePixelOwner() = default;

inline std::span<uint32_t> imageBackingStorePixels(ImageBackingStorePixelOwner& owner)
{
    if (!owner.m_store)
        return { };
    return owner.m_store->m_pixelsSpan;
}

}
