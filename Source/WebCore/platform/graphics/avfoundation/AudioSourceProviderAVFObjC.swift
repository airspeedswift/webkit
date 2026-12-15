// Copyright (C) 2014-2026 Apple Inc. All rights reserved.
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

// The render thread reads m_playbackRate and m_volume without a lock, so each is one plain store.

#if ENABLE_WEB_AUDIO && USE_MEDIATOOLBOX

internal import AVFoundation
import WebCore_Private.Core.AudioSourceProviderAVFObjC

extension WebCore.AudioSourceProviderAVFObjC {
    func setPlayerItem(_ avPlayerItem: AVPlayerItem?) {
        if m_avPlayerItem.get() === avPlayerItem {
            return
        }
        destroyMixIfNeeded()
        m_avPlayerItem = .init(avPlayerItem)
        createMixIfNeeded()
    }

    func setPlaybackRate(_ rate: Double) {
        let rate = abs(rate)
        if m_playbackRate == rate {
            return
        }

        destroyMixIfNeeded()
        m_playbackRate = rate
        createMixIfNeeded()
    }

    func setPreservesPitch(_ preservesPitch: Bool) {
        if m_preservesPitch == preservesPitch {
            return
        }

        m_preservesPitch = preservesPitch
    }

    func setVolume(_ volume: Double) {
        if m_volume == volume {
            return
        }

        m_volume = volume
    }

    @cxx
    @implementation
    func recreateAudioMixIfNeeded() {
        if m_avAudioMix.get() === nil {
            return
        }

        destroyMixIfNeeded()
        createMixIfNeeded()
    }
}

#endif
