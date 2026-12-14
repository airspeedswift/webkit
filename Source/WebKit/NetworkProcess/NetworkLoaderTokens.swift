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

import WebKit_Internal

// Swift objects that C++ names by a token instead of holding the Swift class: a connection's state, a load's
// completion. A token is a number from a counter that only increases, so a token is never given to a second object and
// a stale one finds nothing. The table holds references to objects allocated one by one. Its objects are the main thread's.
struct NetworkLoaderTokenTable<Object: AnyObject> {
    private var objects: [UInt64: Object] = [:]
    private var lastToken: UInt64 = 0

    // The objects the table holds, which every test ends with at 0.
    var count: Int { objects.count }

    mutating func insert(_ object: Object) -> UInt64 {
        // A UInt64 incremented once per object does not wrap; the overflow check traps if it did.
        lastToken += 1
        objects[lastToken] = object
        return lastToken
    }

    // The object, which the table keeps.
    func object(_ token: UInt64) -> Object? {
        objects[token]
    }

    // The object, which the table gives up: a token is taken once, and a second take traps.
    mutating func take(_ token: UInt64) -> Object {
        guard let object = objects.removeValue(forKey: token) else {
            preconditionFailure("Token \(token) was taken already or never given")
        }
        return object
    }
}

// Every connection's Swift state, by the token its C++ holds.
@MainActor
var networkConnectionStates = NetworkLoaderTokenTable<NetworkConnectionState>()

/// For the tests, on the main thread: the objects the loader's token tables hold, 0 at each test's end.
///
/// C++ cannot call an actor-isolated function, so this one checks it is on the main actor.
@_expose(Cxx)
public func networkLoaderTokenCountForTesting() -> Int {
    MainActor.assumeIsolated {
        networkConnectionStates.count
    }
}
