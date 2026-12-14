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

internal import WebCore
internal import WebCore_Private.CurlContext
import WebKit_Internal
internal import wtf.Core.FileSystem

#if os(Windows)
import ucrt
#endif

/// Deletes the Alt-Svc cache file the curl context names, if any (NetworkStorageSession::clearAlternativeServices).
@_expose(Cxx)
func curlStorageSessionClearAlternativeServices() {
    curlContextDeleteAlternativeServicesStorageFile(WebCore.curlContextAlternativeServicesStorageFile())
}

// The curl network process's members that are Swift's.
extension WebKit.NetworkProcess {
    /// Nothing of curl's needs tearing down when the process ends.
    @cxx
    @implementation
    func platformTerminate() {
    }
}

/// The cookie database's file: CURL_COOKIE_JAR_PATH when it is set, else cookie.jar.db in the user's local storage
/// directory on Windows, or in the working directory elsewhere.
@_expose(Cxx)
func curlDefaultCookieJarPath() -> WTF.String {
    if let cookieJarPath = curlCookieJarPathFromEnvironment() {
        return cookieJarPath
    }
    let defaultFileName = WTF.String("cookie.jar.db")
    #if os(Windows)
    return curlPathByAppendingComponent(WTF.FileSystemImpl.localUserSpecificStorageDirectory(), defaultFileName)
    #else
    // FIXME: https://bugs.webkit.org/show_bug.cgi?id=192417
    return defaultFileName
    #endif
}

/// The Alt-Svc cache file in the session's alternative services directory.
@_expose(Cxx)
func curlAlternativeServicesStorageFile(_ alternativeServicesDirectory: borrowing WTF.String) -> WTF.String {
    curlPathByAppendingComponent(alternativeServicesDirectory, WTF.String("altsvc-cache.txt"))
}

// getenv's string is the environment's, which nothing in the network process changes after it starts; it is copied
// here.
private func curlCookieJarPathFromEnvironment() -> WTF.String? {
    guard let cookieJarPath = unsafe getenv("CURL_COOKIE_JAR_PATH") else {
        return nil
    }
    return unsafe WTF.String.fromUTF8(cookieJarPath) // Copied while the environment holds it.
}

// The views are of the two strings, which the caller holds for the call, and the result is a new string.
private func curlPathByAppendingComponent(_ path: borrowing WTF.String, _ component: borrowing WTF.String) -> WTF.String {
    unsafe WTF.FileSystemImpl.pathByAppendingComponent(WTF.StringView(path), WTF.StringView(component))
}
