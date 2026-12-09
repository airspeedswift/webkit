/*
 * Copyright (C) 2025 Apple Inc. All rights reserved.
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

// Add project-level C++ header files here to be able to access them from within Swift sources.

#if defined(_MSVC_STL_VERSION) || defined(_WIN32)
// With the MSVC STL, a header below compares iterators that involve coroutine_handle<> before any header includes
// <coroutine>, and the importer then finds its specialization unreachable ("must be imported from module
// 'std.coroutine' before it is required"). Import it first.
#include <coroutine>
#endif

#include "IPCSwiftStreamTesterCount.h"
#include "IPCSwiftStreamTesterMessages.h"
#include "IPCSwiftWorkQueueTesterMessages.h"
#include "IPCSwiftWorkQueueTesterSupport.h"
#include "IPCTesterReceiverMessages.h"
#include "Logging.h"
#include "SecurityFlags.h"

// ResourceLoadStatisticsStore.swift calls SQLite's C API, which off Apple has no SQLite3 module to come from.
#if !PLATFORM(COCOA)
#include <sqlite3.h>
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(MEDIA_STREAM) && PLATFORM(COCOA)
#include "RemoteSampleBufferDisplayLayerManagerMessages.h"
#include "RemoteSampleBufferDisplayLayerMessages.h"
#include "SampleBufferDisplayLayerHost.h"
#endif

#if ENABLE(GPU_PROCESS_CORE_SWIFT)
#include <WebCore/CommonAtomStrings.h>
#include <WebCore/DeprecatedGlobalSettings.h>
#include <WebCore/MemoryRelease.h>
#if PLATFORM(COCOA)
#include "RemoteSnapshotPDFDrawingTask.h"
#include <WebCore/AV1UtilitiesCocoa.h>
#include <WebCore/IOSurface.h>
#include <WebCore/VP9UtilitiesCocoa.h>
#endif
#include <wtf/Language.h>
#include <wtf/MemoryPressureHandler.h>
#if ENABLE(MEDIA_STREAM)
#include <WebCore/MockRealtimeMediaSourceCenter.h>
#endif
#endif

#if ENABLE(GPU_PROCESS)
#include "GPUConnectionToWebProcess.h"
#include "GPUConnectionToWebProcessMessages.h"
#include "GPUProcess.h"
#include "GPUProcessMessages.h"
#include "RemoteSharedResourceCache.h"
#include "RemoteSnapshotSink.h"
#include "SwiftReceiverRegistration.h"
#endif

#if ENABLE(GPU_PROCESS_CORE_SWIFT)
#include "LogInitialization.h"
#include <WebCore/LogInitialization.h>
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(VIDEO)
#include "RemoteVideoFrameObjectHeap.h"
#include "RemoteVideoFrameObjectHeapMessages.h"
#endif

#if ENABLE(GPU_PROCESS_MEDIA_SWIFT) && ENABLE(VIDEO)
#include "MediaPlayerPrivateRemoteMessages.h"
#include "RemoteMediaPlayerProxy.h"
#if ENABLE(WEB_AUDIO)
#include "RemoteAudioSourceProviderProxy.h"
#endif
#endif

#if USE(LIBWEBRTC) && PLATFORM(COCOA) && ENABLE(GPU_PROCESS)
#include "LibWebRTCCodecsProxyMessages.h"
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(MEDIA_STREAM) && PLATFORM(COCOA)
#include "UserMediaCaptureManagerProxy.h"
#include "UserMediaCaptureManagerProxyMessages.h"
#endif

#if ENABLE(GPU_PROCESS_CDM_SWIFT)
#include "RemoteCDMFactoryProxyMessages.h"
#include "RemoteCDMInstanceMessages.h"
#include "RemoteCDMInstanceProxyMessages.h"
#include "RemoteCDMInstanceSessionProxyMessages.h"
#include "RemoteCDMProxyMessages.h"
#endif

#if ENABLE(GPU_PROCESS) && PLATFORM(COCOA)
#include "RemoteImageDecoderAVFProxyMessages.h"
#include "RemoteLegacyCDMFactoryProxyMessages.h"
#include "RemoteLegacyCDMProxyMessages.h"
#include "RemoteLegacyCDMSessionMessages.h"
#include "RemoteLegacyCDMSessionProxyMessages.h"
#endif

#if ENABLE(GPU_PROCESS)
#include "RemoteMediaEngineConfigurationFactoryProxyMessages.h"
#include "RemoteMediaSwiftSupport.h"
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(WEB_AUDIO) && PLATFORM(COCOA)
#include "RemoteAudioDestinationManagerMessages.h"
#endif

#if ENABLE(GPU_PROCESS_CORE_SWIFT)
#include <WebCore/AudioHardwareListener.h>
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(ROUTING_ARBITRATION) && HAVE(AVAUDIO_ROUTING_ARBITER)
#include "LocalAudioSessionRoutingArbitrator.h"
#endif

#if ENABLE(GPU_PROCESS) && USE(AUDIO_SESSION)
#include <WebCore/AudioSession.h>
#if PLATFORM(IOS_FAMILY)
#include "RemoteAudioSessionIOS.h"
#endif
#include "RemoteAudioSessionProxyMessages.h"
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(VIDEO) && PLATFORM(COCOA)
#include "RemoteAudioVideoRendererProxyManager.h"
#include "RemoteAudioVideoRendererProxyManagerMessages.h"
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(VIDEO) && ENABLE(GPU_PROCESS_MEDIA_SWIFT)
#include "AudioTrackPrivateRemoteConfiguration.h"
#include "MediaPlayerPrivateRemoteMessages.h"
#include "RemoteMediaPlayerManagerProxy.h"
#include "RemoteMediaPlayerManagerProxyMessages.h"
#include "RemoteMediaPlayerProxyMessages.h"
#include "RemoteMediaPlayerProxy.h"
#include "RemoteMediaResource.h"
#include "RemoteMediaResourceLoader.h"
#include "RemoteMediaResourceLoaderMessages.h"
#include "ScopedRenderingResourcesRequest.h"
#include "TextTrackPrivateRemoteConfiguration.h"
#include "VideoTrackPrivateRemoteConfiguration.h"
#include <WebCore/AudioTrackPrivate.h>
#include <WebCore/InbandTextTrackPrivate.h>
#include <WebCore/VideoTrackPrivate.h>
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(MEDIA_STREAM) && PLATFORM(COCOA)
#include "RemoteAudioMediaStreamTrackRendererInternalUnitManagerMessages.h"
#endif

#if ENABLE(GPU_PROCESS)
// GPUConnectionToWebProcess.swift holds the connection's rendering backends on every port with the GPU process.
#include "RemoteRenderingBackend.h"
#endif

// The headers both renderers' Swift uses.
#if ENABLE(GPU_PROCESS_CG_RENDERER_SWIFT) || ENABLE(GPU_PROCESS_RENDERING_BACKEND_SWIFT)
#include "RemoteImageBufferSet.h"
#include "RemoteRenderingBackendMessages.h"
#include "SharedFont.h"
#include <WebCore/Filter.h>
#include <WebCore/FontCustomPlatformData.h>
#include <WebCore/FreeformGradient.h>
#include <WebCore/MeshGradient.h>
#endif

#if ENABLE(GPU_PROCESS) && HAVE(SHAPE_DETECTION_API_IMPLEMENTATION)
#include "RemoteBarcodeDetectorMessages.h"
#include "RemoteFaceDetectorMessages.h"
#include "RemoteRenderingBackend.h"
#include "RemoteRenderingBackendMessages.h"
#include "RemoteTextDetectorMessages.h"
#endif
#if ENABLE(GPU_PROCESS) && ENABLE(WEBGL)
#include "RemoteGraphicsContextGLMessages.h"
#include "RemoteGraphicsContextGLResources.h"
#include "RemoteGraphicsContextGLShims.h"
#endif

#if ENABLE(GPU_PROCESS_CG_RENDERER_SWIFT)
#include "RemoteSnapshotPrintData.h"
#include <WebCore/FloatSegment.h>
#include <WebCore/PathSegmentData.h>
#include "RemoteCGRendererMessages.h"
#include "RemoteImageBufferGraphicsContext.h"
#include "RemoteImageBufferMessages.h"
#include "RemoteImageBufferSetMessages.h"
#endif

#if ENABLE(GPU_PROCESS_RENDERING_BACKEND_SWIFT) && !ENABLE(GPU_PROCESS_CG_RENDERER_SWIFT)
#include "RemoteDisplayListRecorder.h"
#include "RemoteImageBuffer.h"
#include "RemoteSnapshotRecorder.h"
#include <WebCore/DisplayList.h>
#include <WebCore/Gradient.h>
#include <WebCore/GraphicsContextSwiftBridge.h>
#include <WebCore/NullImageBufferBackend.h>
#include <WebCore/PathImpl.h>
#endif

#if ENABLE(GPU_PROCESS_WEBGPU_SWIFT)
#include "RemoteAdapterMessages.h"
#include "RemoteBindGroupLayoutMessages.h"
#include "RemoteBindGroupMessages.h"
#include "RemoteBufferMessages.h"
#include "RemoteCommandBufferMessages.h"
#include "RemoteCommandEncoderMessages.h"
#include "RemoteCompositorIntegrationMessages.h"
#include "RemoteComputePassEncoderMessages.h"
#include "RemoteComputePipelineMessages.h"
#include "RemoteDeviceMessages.h"
#include "RemoteExternalTextureMessages.h"
#include "RemoteGPUMessages.h"
#include "RemotePipelineLayoutMessages.h"
#include "RemotePresentationContextMessages.h"
#include "RemoteQuerySetMessages.h"
#include "RemoteQueueMessages.h"
#include "RemoteRenderBundleEncoderMessages.h"
#include "RemoteRenderBundleMessages.h"
#include "RemoteRenderPassEncoderMessages.h"
#include "RemoteRenderPipelineMessages.h"
#include "RemoteSamplerMessages.h"
#include "RemoteShaderModuleMessages.h"
#include "RemoteTextureMessages.h"
#include "RemoteTextureViewMessages.h"
#include "RemoteXRBindingMessages.h"
#include "RemoteXRProjectionLayerMessages.h"
#include "RemoteXRSubImageMessages.h"
#include "RemoteXRViewMessages.h"
#endif

// The storage classes Swift implements or calls.
#include "BackgroundFetchStoreManager.h"
#include "CacheStorageCache.h"
#include "CacheStorageDiskStore.h"
#include "CacheStorageRegistry.h"
#include "FileSystemStorageHandle.h"
#include "FileSystemStorageHandleRegistry.h"
#include "NetworkStorageManager.h"
#include "NetworkStorageManagerMessages.h"
#include "NetworkStorageSwiftTypes.h"

// SuspendableWorkQueue is a foreign reference type, so Swift needs its definition before ResourceLoadStatisticsStore.h names it.
#include <wtf/SuspendableWorkQueue.h>
#include "ResourceLoadStatisticsStore.h"

// The storage classes whose CompletionHandlers Swift keeps.
#include "CacheStorageManager.h"
#include "CacheStorageRecord.h"
#include "CacheStorageStore.h"
#include "OriginQuotaManager.h"
// The network process's service worker classes whose members are Swift, and their generated messages.
// NetworkSession is not among them: no Swift names it; the classes reach it through C++ members.
// NetworkConnectionToWebProcess.h, which the block below reaches, holds m_deferredFetches of
// NetworkResourceLoadParameters, and NetworkProcess.h a HashMap of unique_ptr<NetworkProcessSupplement>: Swift needs
// both definitions first. NetworkConnectionToWebProcess, NetworkResourceLoader and NetworkProcess are named in Swift.
#include "NetworkResourceLoadParameters.h"
#include "NetworkProcessSupplement.h"
#include "NetworkProcess.h"
#include "NetworkResourceLoader.h"
#include "ServiceWorkerFetchTask.h"
#include "ServiceWorkerFetchTaskMessages.h"
#include "ServiceWorkerNavigationPreloader.h"
#include "ServiceWorkerSoftUpdateLoader.h"
// ServiceWorkerFetchTask.swift names IPC.SharedBufferReference and WebKit.OptionalSharedPreferencesForWebProcess,
// which the Cocoa media headers include.
#include "SharedBufferReference.h"
#include "SharedPreferencesForWebProcess.h"
#include "WebSWOriginStore.h"
#include "WebSWRegistrationStore.h"
#include "WebSWServerConnection.h"
#include "WebSWServerConnectionMessages.h"
#include "WebSWServerToContextConnection.h"
#include "WebSWServerToContextConnectionMessages.h"
#include "WebSWContextManagerConnectionMessages.h"

// The receivers hold std::unique_ptr maps of SWServerJobQueue and of NetworkProcessSupplement (above), whose destructors Swift instantiates on import; C++ includes them only where used.
#include <WebCore/SWServerJobQueue.h>
#include "NetworkConnectionToWebProcess.h"
#include "NetworkConnectionToWebProcessMessages.h"
#include "NetworkProcessMessages.h"
#include "WebResourceLoadStatisticsStore.h"
#include "SQLiteStorageArea.h"
#include "WebExtensionDeclarativeNetRequestSQLiteStore.h"
#include "WebExtensionRegisteredScriptsSQLiteStore.h"
#include "WebExtensionSQLiteStore.h"
#include "WebExtensionStorageSQLiteStore.h"

namespace WebKit {
// FIXME: Emit OptionalSharedPreferencesForWebProcess in messages.py for SwiftImplementation receivers that implement sharedPreferencesForWebProcess().
using OptionalSharedPreferencesForWebProcess = std::optional<SharedPreferencesForWebProcess>;
} // namespace WebKit
