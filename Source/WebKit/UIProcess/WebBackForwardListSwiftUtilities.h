/*
 * Copyright (C) 2025-2026 Apple Inc. All rights reserved.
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

#pragma once

#include "BrowsingContextGroup.h"
#include "Logging.h"
#include "WebBackForwardListFrameItem.h"
#include "WebBackForwardListItem.h"
#include "WebBackForwardListMessages.h"
#include "WebFrameProxy.h"
#include "WebProcessProxy.h"
#include <cstdint>
#include <wtf/Function.h>
#include <wtf/Markable.h>
#include <wtf/Noncopyable.h>
#include <wtf/RefCounted.h>
#include <wtf/SwiftBridging.h>
#include <wtf/Vector.h>
#include <wtf/WeakPtr.h>

namespace WebKit {

// FIXME: (rdar://160710053) Reading a WeakPtr stored property of a class copies it; this move-only holder is borrowed in place.
class WebBackForwardListPageHolder {
    WTF_MAKE_NONCOPYABLE(WebBackForwardListPageHolder);
public:
    explicit WebBackForwardListPageHolder(const WeakPtr<WebPageProxy>& page)
        : m_page(page)
    {
    }
    WebBackForwardListPageHolder(WebBackForwardListPageHolder&&) = default;
    WebBackForwardListPageHolder& operator=(WebBackForwardListPageHolder&&) = default;

    bool hasPage() const { return static_cast<bool>(m_page); }
    WebPageProxy* get() const SWIFT_RETURNS_UNRETAINED { return m_page.get(); }
    void clear() { m_page.clear(); }

private:
    WeakPtr<WebPageProxy> m_page;
};

// The items that a change to the list removes, which newer Swift compilers can't hold as a Vector<Ref<WebBackForwardListItem>>
// without reading it as unsafe.
class SWIFT_SELF_CONTAINED WebBackForwardListRemovedItems {
    WTF_MAKE_NONCOPYABLE(WebBackForwardListRemovedItems);
public:
    WebBackForwardListRemovedItems() = default;
    WebBackForwardListRemovedItems(WebBackForwardListRemovedItems&&) = default;
    WebBackForwardListRemovedItems& operator=(WebBackForwardListRemovedItems&&) = default;

    void reserveCapacity(size_t capacity) { m_items.reserveCapacity(capacity); }
    void append(WebBackForwardListItem& item) { m_items.append(item); }
    size_t size() const { return m_items.size(); }

    Vector<Ref<WebBackForwardListItem>> takeItems() SWIFT_UNAVAILABLE_IN_SWIFT { return WTF::move(m_items); }

private:
    Vector<Ref<WebBackForwardListItem>> m_items;
};

void didChangeBackForwardList(WebPageProxy&, WebBackForwardListItem* addedItem, WebBackForwardListRemovedItems&&);

} // namespace WebKit

// Workaround for rdar://162358154.
using SpanConstChar = std::span<const char>;

// Workaround for rdar://162357139
template<typename T>
inline bool contentsMatch(const T& lhs, const T& rhs)
{
    return lhs == rhs;
}

// Workaround for rdar://162193891
WebCore::BackForwardFrameItemIdentifier generateBackForwardFrameItemIdentifier();

// Workaround for rdar://129159672
inline void setOptionalUInt32Value(std::optional<uint32_t>& optional, uint32_t value)
{
    optional = value;
}

// Assigning nil from Swift goes through CxxOptional, which the MSVC STL breaks for std::optional<uint32_t> (WebKit::optionalScalarValue, WebKitInternalCxx.h).
inline void clearOptionalUInt32Value(std::optional<uint32_t>& optional)
{
    optional = std::nullopt;
}

// WebFrameProxy::webFrame() takes a std::optional, which Swift cannot construct.
inline WebKit::WebFrameProxy* webFrameForFrameID(WebCore::FrameIdentifier frameID)
{
    return WebKit::WebFrameProxy::webFrame(frameID);
}

using WebBackForwardListItemFilter = WTF::Function<bool(WebKit::WebBackForwardListItem&)>;

// Workaround for rdar://168057355
inline WebKit::FrameState* getFrameState(WebKit::WebBackForwardListFrameItem& item)
{
    return &item.frameState();
}

// Swift cannot call WebFrameProxy::process() because it returns a reference to a foreign reference type (rdar://168057355).
inline WebKit::EnhancedSecurity frameProcessEnhancedSecurity(const WebKit::WebFrameProxy& frame)
{
    return frame.process().enhancedSecurity();
}

void setFrameStateBackForwardItemIdentifier(WebKit::FrameState&, const WebCore::BackForwardItemIdentifier&);

// Workarounds for rdar://171011011
void appendToBackForwardStateItems(Vector<WebKit::BackForwardListItemState>& items, const WebKit::WebBackForwardListItem& entry);
Ref<WebKit::WebBackForwardListItem> createItemFromStateAtIndex(const WebKit::BackForwardListState&, size_t index, WebKit::WebPageProxyIdentifier pageIdentifier);
size_t frameStateChildCount(const WebKit::FrameState&);
WebKit::FrameState* frameStateChildAtIndex(const WebKit::FrameState&, size_t index);

// WebCore::Page is not visible to Swift.
unsigned maxFrameStateDepthForMessageCheck();

// Message types are not visible to Swift.
void sendDidAddHistoryItemToBackForwardItem(WebKit::WebProcessProxy&, WebCore::FrameIdentifier, const WebKit::FrameState&, const WebCore::BackForwardItemIdentifier&);

