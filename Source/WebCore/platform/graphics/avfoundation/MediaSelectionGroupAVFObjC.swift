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

internal import AVFoundation
import WebCore_Private.Core.MediaSelectionGroupAVFObjC
internal import wtf.Core.Language

extension WebCore.MediaSelectionOptionAVFObjC {
    func setSelected(_ isSelected: Bool) {
        guard let group = m_group.get().get() else {
            return
        }

        if isSelected == selected() {
            return
        }

        group.setSelectedOption(isSelected ? self : nil)
    }

    func index() -> Int32 {
        guard let group = m_group.get().get(), let avGroup = group.avMediaSelectionGroup(),
            let options = AVFoundationMember.options(of: avGroup)?.options
        else {
            return 0
        }

        return Int32(truncatingIfNeeded: options.index(of: avMediaSelectionOption().get() as Any))
    }
}

// The key MediaSelectionGroupAVFObjC::m_options holds an option under: its AVMediaSelectionOption's address.
private func optionKey(_ option: AVMediaSelectionOption) -> UInt {
    UInt(bitPattern: ObjectIdentifier(option))
}

// The array of the strings the way createNSArray(const Vector<String>&) made it.
private func nsArray(_ strings: borrowing WebCore.MediaSelectionGroupAVFObjC.StringVector) -> NSArray {
    let array = NSMutableArray()
    for index in 0..<strings.size() {
        if let string = strings[index].createNSString().get() {
            array.add(string)
        }
    }
    return array
}

// Each of the three soft-linked AVMediaSelectionGroup class methods below is an unsafe protocol method.
private func playableMediaSelectionOptions(from options: NSArray) -> NSArray? {
    guard let member = AVFoundationMember.playableMediaSelectionOptions(of: AVFoundationClass.AVMediaSelectionGroup) else {
        return nil
    }
    // Safe: it takes and returns only NSArrays of AVFoundation's own objects, which this function holds for the call.
    return unsafe member.playableMediaSelectionOptions(from: options)
}

private func mediaSelectionOptionsForPreferredLanguages(from options: NSArray, languages: NSArray) -> NSArray? {
    guard let member = AVFoundationMember.mediaSelectionOptionsForPreferredLanguages(of: AVFoundationClass.AVMediaSelectionGroup) else {
        return nil
    }
    // Safe: it takes and returns only NSArrays of AVFoundation's own objects, which this function holds for the call.
    return unsafe member.mediaSelectionOptionsForPreferredLanguages(
        from: options,
        filteredAndSortedAccordingToPreferredLanguages: languages
    )
}

private func mediaSelectionOptionsWithMediaCharacteristics(from options: NSArray, characteristics: NSArray) -> NSArray? {
    guard let member = AVFoundationMember.mediaSelectionOptionsWithMediaCharacteristics(of: AVFoundationClass.AVMediaSelectionGroup) else {
        return nil
    }
    // Safe: it takes and returns only NSArrays of AVFoundation's own objects, which this function holds for the call.
    return unsafe member.mediaSelectionOptionsWithMediaCharacteristics(from: options, withMediaCharacteristics: characteristics)
}

extension WebCore.MediaSelectionGroupAVFObjC {
    // The AVMediaSelectionOption of each option in m_options, which the walk does not change. The walk goes through
    // options(), a range over m_options itself: m_options.values() ranges over a copy freed before the loop runs.
    private func heldAVOptions() -> NSMutableSet {
        let held = NSMutableSet(capacity: Int(m_options.size()))
        // Safety: options() ranges over m_options itself, which self holds and the loop does not change.
        for unsafe option in unsafe options() {
            if let avOption = option.ptr().avMediaSelectionOption().get() {
                held.add(avOption)
            }
        }
        return held
    }

    @cxx
    @implementation
    func updateOptions(_ characteristics: WebCore.MediaSelectionGroupAVFObjC.StringVector) {
        assert(WTF.isMainThread())

        let selectedIn: (any AVFoundationMember_AVPlayerItem_selectedMediaOptionInMediaSelectionGroup)?
        if let item = playerItem() {
            guard let member = AVFoundationMember.selectedMediaOptionInMediaSelectionGroup(of: item) else {
                return
            }
            selectedIn = member
        } else {
            selectedIn = nil
        }
        guard let avGroup = avMediaSelectionGroup(),
            let groupOptions = AVFoundationMember.options(of: avGroup)?.options,
            let playable = playableMediaSelectionOptions(from: groupOptions)
        else {
            return
        }

        let newAVOptions = NSSet(array: playable as [AnyObject])
        let oldAVOptions = heldAVOptions()
        let unchanged = newAVOptions.count == oldAVOptions.count && newAVOptions.isEqual(oldAVOptions)
        let addedAVOptions = unchanged ? NSMutableSet() : NSMutableSet(array: playable as [AnyObject])
        let removedAVOptions = unchanged ? NSMutableSet() : oldAVOptions
        if !unchanged {
            for element in oldAVOptions {
                addedAVOptions.remove(element)
            }
            for element in playable {
                removedAVOptions.remove(element)
            }
        }

        if removedAVOptions.count > 0 {
            for element in removedAVOptions {
                guard let removed = AVFoundationClass.cast(element as AnyObject, to: AVFoundationClass.AVMediaSelectionOption) else {
                    continue
                }
                if let selected = selectedOption().get(), selected.avMediaSelectionOption().get() === removed {
                    setSelectedOptionWithoutTimer(nil)
                }
                m_options.remove(optionKey(removed))
            }
        }

        let selectedAVOption = selectedIn?.selectedMediaOptionInMediaSelectionGroup(avGroup)
        if addedAVOptions.count > 0 {
            for element in addedAVOptions {
                guard let added = AVFoundationClass.cast(element as AnyObject, to: AVFoundationClass.AVMediaSelectionOption) else {
                    continue
                }
                let addedOption = WebCore.MediaSelectionOptionAVFObjC.create(self, added)
                if added === selectedAVOption {
                    setSelectedOptionWithoutTimer(addedOption.ptr())
                }
                m_options.setValue(optionKey(added), addedOption)
            }
        }

        if !m_shouldSelectOptionAutomatically {
            return
        }

        var filteredOptions =
            mediaSelectionOptionsForPreferredLanguages(from: groupOptions, languages: nsArray(WTF.userPreferredLanguages(.No))) ?? NSArray()

        if filteredOptions.count == 0 && characteristics.isEmpty() {
            return
        }

        // If no options match our language selection, search for matching characteristics across all the group's options
        if filteredOptions.count == 0 {
            filteredOptions = groupOptions
        }

        let optionsWithCharacteristics = mediaSelectionOptionsWithMediaCharacteristics(
            from: filteredOptions,
            characteristics: nsArray(characteristics)
        )
        if let optionsWithCharacteristics, optionsWithCharacteristics.count > 0 {
            filteredOptions = optionsWithCharacteristics
        }

        if filteredOptions.count == 0 {
            return
        }

        guard
            let preferredOption = AVFoundationClass.cast(
                filteredOptions.object(at: 0) as AnyObject,
                to: AVFoundationClass.AVMediaSelectionOption
            )
        else {
            return
        }
        if let selected = selectedOption().get(), selected.avMediaSelectionOption().get() === preferredOption {
            return
        }

        assert(m_options.contains(optionKey(preferredOption)))
        setSelectedOptionWithoutTimer(m_options.get(optionKey(preferredOption)))
        startSelectionTimer()
    }
}
