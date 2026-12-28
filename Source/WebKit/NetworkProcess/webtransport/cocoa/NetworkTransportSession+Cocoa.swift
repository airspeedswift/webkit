// Copyright (C) 2024-2026 Apple Inc. All rights reserved.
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

#if WTF_PLATFORM_COCOA && HAVE_WEBTRANSPORT

import CryptoKit
import Foundation
import Network
import Security

/// The value of the CONNECT request's `wt-available-protocols` header: each of the session's protocols in double quotes,
/// separated by `", "`.
///
/// The protocols are copied code unit for code unit, so a protocol that is not valid
/// UTF-16 reaches the header's UTF-8 conversion unchanged.
@_expose(Cxx)
func networkTransportSessionJoinProtocolStrings(_ protocols: WebKit.StringVector) -> WTF.String {
    let quote = UInt16(UInt8(ascii: "\""))
    var units: [UInt16] = []
    for index in 0..<protocols.size() {
        if index != 0 {
            units.append(contentsOf: ", ".utf16)
        }
        units.append(quote)
        units.append(contentsOf: protocols[index].utf16Units)
        units.append(quote)
    }
    return WTF.String(utf16Units: units)
}

/// Whether the server's leaf certificate has one of the session's SHA-256 hashes and a validity period of at most two
/// weeks that includes now.
@_expose(Cxx)
func networkTransportSessionLeafCertificateMatchesWebTransportHash(
    _ secTrust: SecTrust?,
    _ hashes: WebKit.WebTransportHashVector
) -> Bool {
    // https://www.w3.org/TR/webtransport/#verify-a-certificate-hash
    guard let secTrust else {
        return false
    }

    guard let chain = SecTrustCopyCertificateChain(secTrust) as NSArray?, let leaf = chain.firstObject as AnyObject? else {
        return false
    }
    precondition(CFGetTypeID(leaf) == SecCertificateGetTypeID())
    // swift-format-ignore: NeverForceUnwrap
    let leafCertificate = leaf as! SecCertificate

    let x509Data = SecCertificateCopyData(leafCertificate) as Data
    let sha2 = Array(SHA256.hash(data: x509Data))

    let sha256 = Array("sha-256".utf16)
    var hashMatches = false
    for index in 0..<hashes.size() {
        let hash = hashes[index]
        if hash.algorithm.utf16Units == sha256 && bufferSource(hash.value, equals: sha2) {
            hashMatches = true
            break
        }
    }
    if !hashMatches {
        return false
    }

    // https://www.w3.org/TR/webtransport/#custom-certificate-requirements
    guard let validityBegin = SecCertificateCopyNotValidBeforeDate(leafCertificate) else {
        return false
    }
    guard let validityEnd = SecCertificateCopyNotValidAfterDate(leafCertificate) else {
        return false
    }
    let currentTime = CFAbsoluteTimeGetCurrent()
    let beginTime = CFDateGetAbsoluteTime(validityBegin)
    let endTime = CFDateGetAbsoluteTime(validityEnd)
    if currentTime < beginTime || currentTime > endTime {
        return false
    }

    let validityPeriod = endTime - beginTime
    let twoWeeks: CFTimeInterval = 2 * 7 * 24 * 60 * 60
    if validityPeriod <= 0 || validityPeriod > twoWeeks {
        return false
    }

    return true
}

private func bufferSource(_ source: borrowing WebCore.BufferSource, equals bytes: [UInt8]) -> Bool {
    let span: Span<UInt8> = source.span()
    if span.count != bytes.count {
        return false
    }
    for index in 0..<span.count where span[index] != bytes[index] {
        return false
    }
    return true
}

/// The Network framework parameters of a WebTransport session: its WebTransport, TLS, QUIC and TCP configuration, the
/// application identifiers when the UI process is Safari, the tracker options and the session's proxy configuration.
///
/// The configuration blocks capture only Swift and Objective-C values: each string is an `NSString` (which keeps its
/// UTF-16 code units) until the block that uses it builds its UTF-8 bytes, so a lone surrogate reaches
/// Network as the same lenient UTF-8. The server-trust block, whose captures are C++ values, is made in C++ and passed
/// in as an `NSObject`, as are the network process and the session looked up for the connection, and the C++ caller
/// installs it with `sec_protocol_options_set_verify_block`. Swift calls the Network framework's WebTransport
/// functions itself, soft linked before SDK 27. The result is returned +1.
///
/// C7: `url`, `options`, `additionalHeaders` and `clientOrigin` are borrowed from `NetworkTransportSession::create`,
/// which owns them (`url` and `clientOrigin` are its parameters, `options` is its rvalue parameter with the hashes
/// already moved out, `additionalHeaders` its rvalue parameter) and holds them, unchanged, until this call returns.
/// While they are live Swift calls `toString`, `createNSString`, `networkTransportSessionJoinProtocolStrings`,
/// `RegistrableDomain`, `isKnownTracker`, `setNWParametersTrackerOptions`, `setNWParametersApplicationIdentifiers`,
/// `applyProxyConfigurationToNWParametersForWebTransport` and `nw_parameters_create_webtransport_http`, which may run
/// the configuration blocks. None of them reaches those arguments by another path: they take copies or Swift's own
/// values, the blocks capture none of them, and `create` runs on one thread.
@_expose(Cxx)
func networkTransportSessionCreateParameters(
    _ networkProcess: WebKit.NetworkProcess,
    _ sessionCocoa: WebKit.NetworkSessionCocoa?,
    _ url: WTF.URL,
    _ options: WebCore.WebTransportOptions,
    _ additionalHeaders: WebKit.StringPairVector,
    _ clientOrigin: WebCore.ClientOrigin,
    _ verifyBlock: NSObject
) -> nw_parameters_t? {
    // https://www.w3.org/TR/webtransport/#web-transport-configuration
    let origin = clientOrigin.clientOrigin.toString().createNSString().get()
    let maxStreamsUni = UInt64(Optional(fromCxx: options.anticipatedConcurrentIncomingUnidirectionalStreams) ?? 100)
    let maxStreamsBidi = UInt64(Optional(fromCxx: options.anticipatedConcurrentIncomingBidirectionalStreams) ?? 100)
    let protocols = networkTransportSessionJoinProtocolStrings(options.protocols).createNSString().get()
    let headers = (0..<additionalHeaders.size())
        .map { index in
            let header = additionalHeaders[index]
            return (name: header.key.createNSString().get(), value: header.value.createNSString().get())
        }
    let configureWebTransport: nw_parameters_configure_protocol_block_t = { options in
        setDatagram(options)
        addConnectRequestHeader(options, WTF.String("origin"), WTF.String(origin))
        setStreams(options, maxStreamsUni, maxStreamsBidi)
        for header in headers {
            addConnectRequestHeader(options, WTF.String(header.name), WTF.String(header.value))
        }
        addConnectRequestHeader(options, WTF.String("wt-available-protocols"), WTF.String(protocols))
    }

    let configureTLS: nw_parameters_configure_protocol_block_t = { options in
        let securityOptions = nw_tls_copy_sec_protocol_options(options)
        sec_protocol_options_set_peer_authentication_required(securityOptions, true)
        WebKit.networkTransportSetVerifyBlock(securityOptions, verifyBlock)
        // FIXME: Pipe client cert auth into this too, probably.
    }

    let configureQUIC: nw_parameters_configure_protocol_block_t = { options in
        nw_quic_set_max_datagram_frame_size(options, UInt16.max)
    }

    let configureTCP =
        options.requireUnreliable ? _nw_parameters_configure_protocol_disable : _nw_parameters_configure_protocol_default_configuration

    #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
    let created = nw_parameters_create_webtransport_http(configureWebTransport, configureTLS, configureQUIC, configureTCP)
    #else
    let created = WebKit.softLink_Network_nw_parameters_create_webtransport_http(
        configureWebTransport,
        configureTLS,
        configureQUIC,
        configureTCP
    )
    #endif
    guard let parameters = created else {
        return nil
    }
    #if WTF_PLATFORM_IOS_FAMILY
    let isSafari = WTF.IOSApplication.isMobileSafari() || WTF.IOSApplication.isSafariViewService() || WTF.IOSApplication.isAppleWebApp()
    #elseif WTF_PLATFORM_MAC
    let isSafari = WTF.MacApplication.isSafari()
    #else
    let isSafari = false
    #endif
    if isSafari {
        WebKit.setNWParametersApplicationIdentifiers(
            parameters,
            WTF.makeUTF8CString(networkProcess.uiProcessBundleIdentifier()),
            networkProcess.sourceApplicationAuditToken(),
            WTF.String() // Only its emptiness is read, so the null string stands for an empty one.
        )
    }
    let isTracker = WebKit.isKnownTracker(WebCore.RegistrableDomain(url))
    let isFirstParty = WebCore.RegistrableDomain(clientOrigin.clientOrigin) == WebCore.RegistrableDomain(clientOrigin.topOrigin)
    WebKit.setNWParametersTrackerOptions(parameters, false, isFirstParty, isTracker, WebKit.IsRTC.No)

    sessionCocoa?.applyProxyConfigurationToNWParametersForWebTransport(parameters)

    return parameters
}

extension WebKit.NetworkTransportSession {
    /// Whether Network has closed the session.
    ///
    /// Main thread only, which Swift does not check.
    @cxx
    @implementation
    func isSessionClosed() -> Bool {
        guard let metadata = m_sessionMetadata.get() else {
            return false
        }
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        return nw_webtransport_metadata_get_session_closed(metadata)
        #else
        return WebKit.softLink_Network_nw_webtransport_metadata_get_session_closed(metadata)
        #endif
    }
}

extension WebKit.NetworkTransportSession {
    /// Opens the datagram connection from the group, starts it on the main queue and receives its datagrams.
    ///
    /// The connection's state handler does nothing: nothing observes the connection's states here, and the
    /// handler stays installed.
    @cxx
    @implementation
    func setupDatagramConnection() {
        assert(m_datagramConnection.get() == nil)
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        let created = nw_webtransport_create_options()
        #else
        let created = WebKit.softLink_Network_nw_webtransport_create_options()
        #endif
        guard let options = created else {
            assertionFailure()
            return
        }
        setDatagram(options)
        allowJoiningBeforeReady(options)
        guard let connection = nw_connection_group_extract_connection(m_connectionGroup.get(), nil, options) else {
            assertionFailure()
            return
        }
        setDatagramConnection(connection)
        nw_connection_set_state_changed_handler(connection) { _, _ in }
        // Safety: the queue the datagram callbacks run on, which receiveDatagramLoop's `assumeIsolated` relies on.
        nw_connection_set_queue(connection, DispatchQueue.main)
        nw_connection_start(connection)
        receiveDatagramLoop()
    }

    /// Installs the group's handler for connections the server opens, each handed with the session's token to
    /// `addInboundStream`, which finds the session in the registry: a session that has been destroyed is not found, and
    /// the connection is cancelled.
    ///
    /// Network calls the handler on the group's queue, the main queue.
    @cxx
    @implementation
    func setupConnectionHandler() {
        let token = token()
        nw_connection_group_set_new_connection_handler(m_connectionGroup.get()) { connection in
            WebKit.NetworkTransportSession.addInboundStream(token, connection)
        }
    }

    /// Receives datagrams on the datagram connection until it completes or fails, each from Network's callback on the
    /// main queue, which `setupDatagramConnection` set on the connection before starting it.
    ///
    /// The callback captures the session's token, a scalar, and finds the session in the registry: a session that has
    /// been destroyed is not found, and the loop stops.
    @cxx
    @implementation
    func receiveDatagramLoop() {
        guard let connection = m_datagramConnection.get() else {
            return
        }
        let token = token()
        nw_connection_receive(connection, 1, UInt32.max) { content, _, isComplete, error in
            // The callback's Network objects stay outside the main-actor closure; it takes scalars and the copied bytes.
            let failed = error != nil
            let cancelled =
                error.map {
                    nw_error_get_error_domain($0) == nw_error_domain_posix && nw_error_get_error_code($0) == ECANCELED
                } ?? false
            let completed = content == nil && isComplete
            let bytes = content.map { Array($0 as DispatchData) } ?? []
            // Safety: Network calls this on the datagram connection's queue, the main queue.
            MainActor.assumeIsolated {
                guard let session = WebKit.NetworkTransportSession.sessionForToken(token) else {
                    return
                }
                if failed {
                    if !cancelled {
                        session.receiveDatagramError()
                    }
                    return
                }
                session.receiveDatagramBytes(bytes.span, completed)
                if !completed {
                    session.receiveDatagramLoop()
                }
            }
        }
    }

    /// Sets the session's error code and message, then cancels the datagram connection, every stream and the group.
    ///
    /// The message is the UTF-8 the IPC message decoded, passed to Network unchanged. Main thread only, which Swift does
    /// not check.
    @cxx
    @implementation
    func terminate(_ code: UInt32, _ message: WTF.UTF8CString) {
        if let metadata = m_sessionMetadata.get() {
            #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
            nw_webtransport_metadata_set_session_error_code(metadata, code)
            #else
            WebKit.softLink_Network_nw_webtransport_metadata_set_session_error_code(metadata, code)
            #endif
            setSessionErrorMessage(metadata, message)
        }

        if let datagramConnection = m_datagramConnection.get() {
            nw_connection_cancel(datagramConnection)
        }

        cancelStreams(code)

        nw_connection_group_cancel(m_connectionGroup.get())
    }
}

extension WebKit.NetworkTransportStream {
    /// Main thread only, which Swift does not check.
    @cxx
    @implementation
    func cancel(_ errorCode: WebKit.OptionalWebTransportStreamErrorCode) {
        nw_connection_cancel(m_connection.get())
    }

    @cxx
    @implementation
    func cancelReceive(_ errorCode: WebKit.OptionalWebTransportStreamErrorCode) {
        switch m_streamState {
        case .Ready:
            m_streamState = .ReadClosed
            abortReads(Optional(fromCxx: errorCode) ?? 0)
        case .WriteClosed:
            m_streamState = .Complete
            abortReads(Optional(fromCxx: errorCode) ?? 0)
        case .ReadClosed, .Complete:
            break
        @unknown default:
            break
        }
    }

    @cxx
    @implementation
    func cancelSend(_ errorCode: WebKit.OptionalWebTransportStreamErrorCode) {
        switch m_streamState {
        case .Ready:
            m_streamState = .WriteClosed
            abortWrites(Optional(fromCxx: errorCode) ?? 0)
        case .ReadClosed:
            m_streamState = .Complete
            abortWrites(Optional(fromCxx: errorCode) ?? 0)
        case .WriteClosed, .Complete:
            break
        @unknown default:
            break
        }
    }

    // FIXME: Get better data from the stream.
    @cxx
    @implementation
    func getSendStreamStats() -> WebCore.WebTransportSendStreamStats {
        WebCore.WebTransportSendStreamStats(bytesWritten: m_bytesSent, bytesSent: m_bytesSent, bytesAcknowledged: m_bytesSent)
    }

    // FIXME: Get better data from the stream.
    @cxx
    @implementation
    func getReceiveStreamStats() -> WebCore.WebTransportReceiveStreamStats {
        WebCore.WebTransportReceiveStreamStats(bytesReceived: m_bytesReceived, bytesRead: m_bytesReceived)
    }

    private func abortReads(_ errorCode: UInt64) {
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        nw_connection_abort_reads(m_connection.get(), errorCode)
        #else
        WebKit.softLink_Network_nw_connection_abort_reads(m_connection.get(), errorCode)
        #endif
    }

    private func abortWrites(_ errorCode: UInt64) {
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        nw_connection_abort_writes(m_connection.get(), errorCode)
        #else
        WebKit.softLink_Network_nw_connection_abort_writes(m_connection.get(), errorCode)
        #endif
    }
}

extension WebKit.NetworkTransportStream {
    /// Reads the stream's type and state from the ready connection's WebTransport metadata and installs the handlers for
    /// the peer's STOP_SENDING and RESET_STREAM, each on the main queue.
    ///
    /// A handler captures the session's token and the stream's identifier, scalars, and finds both: a destroyed session
    /// or stream is not found and the handler returns.
    @cxx
    @implementation
    func initializeReadyConnection() {
        let metadata = copyWebTransportMetadata(m_connection.get())
        let isPeerInitiated = Self.webTransportMetadataIsPeerInitiated(metadata)
        let isUnidirectional = Self.webTransportMetadataIsUnidirectional(metadata)

        if !isUnidirectional {
            m_streamType = .Bidirectional
            m_streamState = .Ready
        } else if isPeerInitiated {
            m_streamType = .IncomingUnidirectional
            m_streamState = .WriteClosed
        } else {
            m_streamType = .OutgoingUnidirectional
            m_streamState = .ReadClosed
        }

        let token = m_session.get()?.token() ?? 0
        let rawIdentifier = identifier().toUInt64()
        if m_streamType != .IncomingUnidirectional {
            Self.setWebTransportReceiveErrorHandler(metadata) { errorCode in
                // Safety: Network calls this on the main queue, which the helper passes.
                MainActor.assumeIsolated {
                    guard let (session, stream) = streamAndSession(token, rawIdentifier) else {
                        return
                    }
                    switch stream.m_streamState {
                    case .Ready:
                        stream.m_streamState = .ReadClosed
                    case .WriteClosed:
                        stream.m_streamState = .Complete
                    case .ReadClosed, .Complete:
                        break
                    @unknown default:
                        break
                    }
                    if errorCode == WebKit.webTransportSessionGoneErrorCode || session.isSessionClosed() {
                        return
                    }
                    session.streamReceiveError(stream.identifier(), errorCode)
                }
            }
        }
        if m_streamType != .OutgoingUnidirectional {
            Self.setWebTransportSendErrorHandler(metadata) { errorCode in
                // Safety: Network calls this on the main queue, which the helper passes.
                MainActor.assumeIsolated {
                    guard let (session, stream) = streamAndSession(token, rawIdentifier) else {
                        return
                    }
                    switch stream.m_streamState {
                    case .Ready:
                        stream.m_streamState = .WriteClosed
                    case .ReadClosed:
                        stream.m_streamState = .Complete
                    case .WriteClosed, .Complete:
                        break
                    @unknown default:
                        break
                    }
                    if errorCode == WebKit.webTransportSessionGoneErrorCode || session.isSessionClosed() {
                        return
                    }
                    session.streamSendError(stream.identifier(), errorCode)
                }
            }
        }
    }

    /// Receives from the stream's connection until it completes or fails, each callback on the main queue, which `start`
    /// set on the connection before starting it.
    ///
    /// The callback captures the session's token and the stream's identifier, scalars, and finds both in the registry
    /// and the session's streams: a destroyed session or stream is not found, and the loop stops.
    /// A session already gone here gets token 0, which no session has, so the callback finds nothing.
    @cxx
    @implementation
    func receiveLoop() {
        if m_streamState == .ReadClosed || m_streamState == .Complete {
            return
        }
        let token = m_session.get()?.token() ?? 0
        let rawIdentifier = identifier().toUInt64()
        nw_connection_receive(m_connection.get(), 0, UInt32.max) { content, _, withFin, error in
            // The callback's Network objects stay outside the main-actor closure; it takes scalars and the copied bytes.
            let failed = error != nil
            let bytes = content.map { Array($0 as DispatchData) } ?? []
            // Safety: Network calls this on the stream connection's queue, the main queue.
            MainActor.assumeIsolated {
                guard let session = WebKit.NetworkTransportSession.sessionForToken(token),
                    let stream = session.streamForIdentifier(WebCore.WebTransportStreamIdentifier(rawIdentifier))
                else {
                    return
                }
                if failed {
                    // Receive stream is errored only on incoming RESET_STREAM_AT or session error.
                    return
                }
                // Safety: wraps at 2^64, as the uint64_t counter does in C++.
                stream.m_bytesReceived = stream.m_bytesReceived &+ UInt64(bytes.count)
                session.streamReceiveData(stream.identifier(), bytes.span, withFin)
                if !withFin {
                    stream.receiveLoop()
                    return
                }
                switch stream.m_streamState {
                case .Ready:
                    stream.m_streamState = .ReadClosed
                case .WriteClosed:
                    stream.m_streamState = .Complete
                case .ReadClosed, .Complete:
                    break
                @unknown default:
                    break
                }
            }
        }
    }
}

@MainActor
private func streamAndSession(
    _ token: UInt64,
    _ rawIdentifier: UInt64
) -> (WebKit.NetworkTransportSession, WebKit.NetworkTransportStream)? {
    guard let session = WebKit.NetworkTransportSession.sessionForToken(token),
        let stream = session.streamForIdentifier(WebCore.WebTransportStreamIdentifier(rawIdentifier))
    else {
        return nil
    }
    return (session, stream)
}

private func copyWebTransportMetadata(_ connection: nw_connection_t) -> nw_protocol_metadata_t? {
    #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
    return nw_connection_copy_protocol_metadata(connection, nw_protocol_copy_webtransport_definition())
    #else
    return nw_connection_copy_protocol_metadata(connection, WebKit.softLink_Network_nw_protocol_copy_webtransport_definition())
    #endif
}

// A connection without WebTransport metadata reaches Network with NULL, through the C++ shells. They are
// private members of the class, which its file ID reaches from an extension only, so the four helpers are static members.
extension WebKit.NetworkTransportStream {
    fileprivate static func webTransportMetadataIsPeerInitiated(_ metadata: nw_protocol_metadata_t?) -> Bool {
        guard let metadata else {
            return Self.isPeerInitiatedWithoutMetadata()
        }
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        return nw_webtransport_metadata_get_is_peer_initiated(metadata)
        #else
        return WebKit.softLink_Network_nw_webtransport_metadata_get_is_peer_initiated(metadata)
        #endif
    }

    fileprivate static func webTransportMetadataIsUnidirectional(_ metadata: nw_protocol_metadata_t?) -> Bool {
        guard let metadata else {
            return Self.isUnidirectionalWithoutMetadata()
        }
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        return nw_webtransport_metadata_get_is_unidirectional(metadata)
        #else
        return WebKit.softLink_Network_nw_webtransport_metadata_get_is_unidirectional(metadata)
        #endif
    }

    // Safety: the handler runs on the main queue, which the callers' `assumeIsolated` relies on.
    fileprivate static func setWebTransportReceiveErrorHandler(
        _ metadata: nw_protocol_metadata_t?,
        _ handler: @escaping nw_webtransport_receive_error_handler_t
    ) {
        guard let metadata else {
            Self.setRemoteReceiveErrorHandlerWithoutMetadata(handler)
            return
        }
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        nw_webtransport_metadata_set_remote_receive_error_handler(metadata, handler, DispatchQueue.main)
        #else
        WebKit.softLink_Network_nw_webtransport_metadata_set_remote_receive_error_handler(metadata, handler, DispatchQueue.main)
        #endif
    }

    // Safety: the handler runs on the main queue, which the callers' `assumeIsolated` relies on.
    fileprivate static func setWebTransportSendErrorHandler(
        _ metadata: nw_protocol_metadata_t?,
        _ handler: @escaping nw_webtransport_send_error_handler_t
    ) {
        guard let metadata else {
            Self.setRemoteSendErrorHandlerWithoutMetadata(handler)
            return
        }
        #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
        nw_webtransport_metadata_set_remote_send_error_handler(metadata, handler, DispatchQueue.main)
        #else
        WebKit.softLink_Network_nw_webtransport_metadata_set_remote_send_error_handler(metadata, handler, DispatchQueue.main)
        #endif
    }
}

private func setDatagram(_ options: nw_protocol_options_t) {
    #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
    nw_webtransport_options_set_is_unidirectional(options, false)
    nw_webtransport_options_set_is_datagram(options, true)
    #else
    WebKit.softLink_Network_nw_webtransport_options_set_is_unidirectional(options, false)
    WebKit.softLink_Network_nw_webtransport_options_set_is_datagram(options, true)
    #endif
}

private func allowJoiningBeforeReady(_ options: nw_protocol_options_t) {
    #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
    nw_webtransport_options_set_allow_joining_before_ready(options, true)
    #else
    WebKit.softLink_Network_nw_webtransport_options_set_allow_joining_before_ready(options, true)
    #endif
}

private func setStreams(_ options: nw_protocol_options_t, _ uni: UInt64, _ bidi: UInt64) {
    #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
    nw_webtransport_options_set_allow_joining_before_ready(options, true)
    nw_webtransport_options_set_initial_max_streams_uni(options, uni)
    nw_webtransport_options_set_initial_max_streams_bidi(options, bidi)
    #else
    WebKit.softLink_Network_nw_webtransport_options_set_allow_joining_before_ready(options, true)
    WebKit.softLink_Network_nw_webtransport_options_set_initial_max_streams_uni(options, uni)
    WebKit.softLink_Network_nw_webtransport_options_set_initial_max_streams_bidi(options, bidi)
    #endif
}

// Safe: the pointer it passes addresses the buffer of `message`, a parameter that lives until after the call, which copies it.
private func setSessionErrorMessage(_ metadata: nw_protocol_metadata_t, _ message: borrowing WTF.UTF8CString) {
    #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
    // Safe: the pointer addresses the buffer of `message`, which the parameter owns until after the call.
    unsafe nw_webtransport_metadata_set_session_error_message(metadata, message.legacyCStringPointer())
    #else
    // Safe: the pointer addresses the buffer of `message`, which the parameter owns until after the call.
    unsafe WebKit.softLink_Network_nw_webtransport_metadata_set_session_error_message(metadata, message.legacyCStringPointer())
    #endif
}

// Safe: the C strings it passes address NUL-terminated buffers that CString lets own until after the call, which copies them.
private func addConnectRequestHeader(_ options: nw_protocol_options_t, _ name: WTF.String, _ value: WTF.String) {
    let nameBytes = WTF.makeUTF8CString(name)
    let valueBytes = WTF.makeUTF8CString(value)
    #if HAVE_WEBTRANSPORT_WITHOUT_SOFT_LINKING
    // Safe: both pointers address buffers that the lets above own until after the call.
    unsafe nw_webtransport_options_add_connect_request_header(options, nameBytes.legacyCStringPointer(), valueBytes.legacyCStringPointer())
    #else
    // Safe: both pointers address buffers that the lets above own until after the call.
    unsafe WebKit.softLink_Network_nw_webtransport_options_add_connect_request_header(
        options,
        nameBytes.legacyCStringPointer(),
        valueBytes.legacyCStringPointer()
    )
    #endif
    withExtendedLifetime((nameBytes, valueBytes)) {}
}

#endif // WTF_PLATFORM_COCOA && HAVE_WEBTRANSPORT

// The members below build on every port, as NetworkTransportSession.cpp does.

extension WebKit.NetworkTransportSession {
    @cxx
    @implementation
    func messageSenderDestinationID() -> UInt64 {
        m_identifier.toUInt64()
    }

    @cxx
    @implementation
    func datagramIncomingMaxAgeUpdated(_: WebKit.OptionalDouble) {
        // FIXME: Use this value.
    }

    @cxx
    @implementation
    func datagramOutgoingMaxAgeUpdated(_: WebKit.OptionalDouble) {
        // FIXME: Use this value.
    }

    @cxx
    @implementation
    func incomingMaxBufferedDatagramsUpdated(_: UInt32) {
        // FIXME: Use this value.
    }

    @cxx
    @implementation
    func outgoingMaxBufferedDatagramsUpdated(_: UInt32) {
        // FIXME: Use this value.
    }

    /// Cancels the receiving side of the stream with this identifier, if the session has it.
    @cxx
    @implementation
    @MainActor
    func cancelReceiveStream(
        _ identifier: WebCore.WebTransportStreamIdentifier,
        _ errorCode: WebKit.OptionalWebTransportStreamErrorCode
    ) {
        streamForIdentifier(identifier)?.cancelReceive(errorCode)
    }

    /// Cancels the sending side of the stream with this identifier, if the session has it.
    @cxx
    @implementation
    @MainActor
    func cancelSendStream(
        _ identifier: WebCore.WebTransportStreamIdentifier,
        _ errorCode: WebKit.OptionalWebTransportStreamErrorCode
    ) {
        streamForIdentifier(identifier)?.cancelSend(errorCode)
    }

    /// Removes the stream with this identifier, cancelling it and counting its bytes into the closed streams' totals.
    @cxx
    @implementation
    func destroyStream(
        _ identifier: WebCore.WebTransportStreamIdentifier,
        _ errorCode: WebKit.OptionalWebTransportStreamErrorCode
    ) {
        // The taken reference is the stream's last owner: it outlives the retain of the stream returned.
        if let stream = withExtendedLifetime(takeStream(identifier), { $0.get() }) {
            stream.cancel(errorCode)
            // Cannot overflow: a session cannot send or receive 2^64 bytes; the uint64_t sums wrap in C++ too.
            m_bytesSentOnClosedStreams = m_bytesSentOnClosedStreams &+ stream.bytesSent()
            // Safety: wraps in C++ too, as the line above.
            m_bytesReceivedOnClosedStreams = m_bytesReceivedOnClosedStreams &+ stream.bytesReceived()
        }
    }
}
