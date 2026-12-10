// Copyright (C) 2012-2022 Apple Inc. All rights reserved.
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

// The members of AuxiliaryProcessProxy that are Swift. The class's SWIFT_PRIVATE_FILEID names this file, so its protected
// and private members are visible here and nowhere else in Swift.

#if WTF_PLATFORM_COCOA
import Foundation
#endif
import WebKit_Internal

extension WebKit.AuxiliaryProcessProxy {
    @cxx
    @implementation
    func stateString() -> WTF.String {
        switch state() {
        case .Launching:
            WTF.String(fromUTF8: "Launching")
        case .Running:
            WTF.String(fromUTF8: "Running")
        case .Terminated:
            WTF.String(fromUTF8: "Terminated")
        @unknown default:
            fatalError()
        }
    }

    @cxx
    @implementation
    func wasTerminated() -> Bool {
        switch state() {
        case .Launching:
            return false
        case .Terminated:
            return true
        case .Running:
            break
        @unknown default:
            fatalError()
        }

        let pid = processID()
        if pid == 0 {
            return true
        }

        #if WTF_PLATFORM_COCOA
        // Use kill() with a signal of 0 to make sure there is indeed still a process with the given PID.
        // This is needed because it sometimes takes a little bit of time for us to get notified that a process
        // was terminated.
        return kill(pid, 0) != 0 && errno == ESRCH
        #else
        return false
        #endif
    }

    @cxx
    @implementation
    func stopResponsivenessTimer() {
        responsivenessTimer().stop()
    }

    @cxx
    @implementation
    func mayBecomeUnresponsive() -> Bool {
        !(platformIsBeingDebugged() || throttler().isSuspended())
    }

    @cxx
    @implementation
    func requestRemoteProcessTermination() {
        // No invalid message name. Swift does not import the std::nullopt default argument (the FIXME at IPC::OptionalMessageName).
        // `self.`: on Windows an unqualified terminate names the C runtime's global terminate(), which takes no arguments.
        self.terminate(.init())
    }

    @cxx
    @implementation
    func connectionWillOpen(_ connection: IPC.Connection) {
    }

    @cxx
    @implementation
    func removeMessageReceiver(_ messageReceiverName: IPC.ReceiverName, _ destinationID: UInt64) {
        removeFromMessageReceiverMap(messageReceiverName, destinationID)
    }

    @cxx
    @implementation
    func removeMessageReceiver(_ messageReceiverName: IPC.ReceiverName) {
        removeFromMessageReceiverMap(messageReceiverName, nil)
    }

    private func removeFromMessageReceiverMap(_ messageReceiverName: IPC.ReceiverName, _ destinationID: UInt64?) {
        if let destinationID {
            // Safety: the map is this proxy's own member, and removing an entry reads no receiver.
            unsafe m_messageReceiverMap.removeMessageReceiver(messageReceiverName, destinationID)
        } else {
            // Safety: see above.
            unsafe m_messageReceiverMap.removeMessageReceiver(messageReceiverName)
        }
    }

    @cxx
    @implementation
    func outgoingMessageQueueIsGrowingLarge() {
        #if USE_RUNNINGBOARD
        wakeUpTemporarilyForIPC()
        #endif
    }

    @cxx
    @implementation
    func beginResponsivenessChecks() {
        m_didBeginResponsivenessChecks = true
        if let delayedResponsivenessCheck = m_delayedResponsivenessCheck.value {
            m_delayedResponsivenessCheck = .init()
            startResponsivenessTimer(delayedResponsivenessCheck)
        }
    }

    @cxx
    @implementation
    func startResponsivenessTimer(_ useLazyStop: WebKit.AuxiliaryProcessProxy.UseLazyStop) {
        if !m_didBeginResponsivenessChecks {
            if m_delayedResponsivenessCheck.value == nil {
                m_delayedResponsivenessCheck = .init(useLazyStop)
            }
            return
        }

        startResponsivenessTimerNow(useLazyStop)
    }

    private func startResponsivenessTimerNow(_ useLazyStop: WebKit.AuxiliaryProcessProxy.UseLazyStop) {
        useLazyStop == .Yes ? responsivenessTimer().startWithLazyStop() : responsivenessTimer().start()
    }

    @cxx
    @implementation
    func didBecomeUnresponsive() {
        let name = WTF.String(processName()).description
        let pid = processID()
        let log = WebKit.LogChannel.Process().releaseLog
        log.error("AuxiliaryProcessProxy::didBecomeUnresponsive: \(name, privacy: .public) process with PID \(pid) became unresponsive")
    }

    @cxx
    @implementation
    func environmentIdentifier() -> WTF.String {
        if m_environmentIdentifier.isEmpty() {
            m_environmentIdentifier = WTF.String(WTF.String(clientName()).description + Swift.String(processID()))
        }
        return m_environmentIdentifier
    }

    #if WTF_PLATFORM_COCOA
    @cxx
    @implementation
    func taskInfo() -> WebKit.AuxiliaryProcessProxy.OptionalTaskInfo {
        let pid = processID()
        if pid == 0 {
            return .init()
        }

        return withTaskNamePort(pid) { task in readTaskInfo(pid, task) } ?? .init()
    }

    private func readTaskInfo(_ pid: ProcessID, _ task: mach_port_t) -> WebKit.AuxiliaryProcessProxy.OptionalTaskInfo {
        guard let basicInfo = taskInfoWords(task, MACH_TASK_BASIC_INFO, TaskInfoWords.basicInfoCount),
            let timeInfo = taskInfoWords(task, TASK_ABSOLUTETIME_INFO, TaskInfoWords.absoluteTimeInfoCount),
            let vmInfo = taskInfoWords(task, TASK_VM_INFO, TaskInfoWords.vmInfoRev1Count)
        else {
            return .init()
        }

        // ProcessThrottler's "suspend" state is a bit of a misnomer, because it could mean that the
        // process either is holding the "Suspended" assertion (in which case it's actually still not
        // task_suspended), or it is holding no assertions (in which case it's actually suspended).
        // Also, other processes (like NetworkProcess) can acquire assertions on the process that
        // UIProcess doesn't know about and which prevent the process from suspending.
        //
        // So we only tell the client that the task is suspended if we're sure that the task is actually
        // suspended (by consulting suspend_count).
        var state = currentThrottleState()
        if state == .Suspended && basicInfo[TaskInfoWords.suspendCount] == 0 {
            state = .Background
        }

        let totalUser = TaskInfoWords.unsigned64(timeInfo, TaskInfoWords.totalUser)
        let totalSystem = TaskInfoWords.unsigned64(timeInfo, TaskInfoWords.totalSystem)
        let physicalFootprint = TaskInfoWords.unsigned64(vmInfo, TaskInfoWords.physicalFootprint)
        return .init(
            WebKit.AuxiliaryProcessProxy.TaskInfo(
                pid: pid,
                state: state,
                totalUserCPUTime: WTF.MonotonicTime.fromMachAbsoluteTime(totalUser).secondsSinceEpoch(),
                totalSystemCPUTime: WTF.MonotonicTime.fromMachAbsoluteTime(totalSystem).secondsSinceEpoch(),
                physicalFootprint: Int(truncatingIfNeeded: physicalFootprint)
            )
        )
    }

    private func currentThrottleState() -> WebKit.ProcessThrottleState {
        throttler().currentState()
    }

    private func withTaskNamePort<T>(_ pid: ProcessID, _ body: (mach_port_t) -> T) -> T? {
        var task = mach_port_t(MACH_PORT_NULL)
        // Safety: mach_task_self_ never changes, and task_name_for_pid() writes only the local `task`.
        guard unsafe task_name_for_pid(mach_task_self_, pid, &task) == KERN_SUCCESS else {
            return nil
        }
        // Safety: the port is this function's own, released once after `body` returns.
        defer { _ = unsafe mach_port_deallocate(mach_task_self_, task) }
        return body(task)
    }

    private func taskInfoWords(_ task: mach_port_t, _ flavor: Int32, _ wordCount: Int) -> [integer_t]? {
        var words = [integer_t](repeating: 0, count: wordCount)
        var count = mach_msg_type_number_t(wordCount)
        // Safety: task_info() writes at most `count` words into `words`, which holds `wordCount`.
        guard unsafe task_info(task, task_flavor_t(flavor), &words, &count) == KERN_SUCCESS else {
            return nil
        }
        return words
    }
    #endif
}

#if WTF_PLATFORM_COCOA
/// Where the fields taskInfo() reads sit in the words task_info() fills.
///
/// <mach/task_info.h> lays out mach_task_basic_info, task_absolutetime_info and task_vm_info; the kernel only appends
/// fields, so a field keeps its place. A 64-bit field is two words, the low one first, on every host the Mac port runs on.
/// AuxiliaryProcessProxyTaskInfo.WordIndicesMatchTheMachStructs in TestIPC pins these.
private enum TaskInfoWords {
    /// MACH_TASK_BASIC_INFO_COUNT: three 64-bit sizes, two time_value_t and two integers.
    static let basicInfoCount = 12
    /// mach_task_basic_info.suspend_count.
    static let suspendCount = 11
    /// TASK_ABSOLUTETIME_INFO_COUNT: four 64-bit times.
    static let absoluteTimeInfoCount = 8
    /// task_absolutetime_info.total_user and total_system.
    static let totalUser = 0
    static let totalSystem = 2
    /// TASK_VM_INFO_REV1_COUNT: task_vm_info up to phys_footprint, and its (two-word) successor, min_address, is not asked for.
    static let vmInfoRev1Count = 38
    /// task_vm_info.phys_footprint.
    static let physicalFootprint = 36

    static func unsigned64(_ words: [integer_t], _ index: Int) -> UInt64 {
        UInt64(UInt32(bitPattern: words[index])) | UInt64(UInt32(bitPattern: words[index + 1])) << 32
    }
}
#endif
