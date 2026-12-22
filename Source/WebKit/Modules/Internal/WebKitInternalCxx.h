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

#include "APIClient.h"
#include "APIHTTPCookieStore.h"
#include "APILegacyContextHistoryClient.h"
#include "APINavigationAction.h"
#include "APINavigationResponse.h"
#include "APIWebsiteDataRecord.h"
#include "AuxiliaryProcess.h"
#include "DeviceIdHashSaltStorage.h"
#include "IPCConnectionTester.h"
#include "IPCConnectionTesterMessages.h"
#include "IPCStreamTester.h"
#include "IPCStreamTesterMessages.h"
#include "IPCSwiftStreamTesterCount.h"
#include "IPCSwiftStreamTesterMessages.h"
#include "IPCSwiftWorkQueueTesterMessages.h"
#include "IPCSwiftWorkQueueTesterSupport.h"
#include "IPCTesterMessages.h"
#include "IPCTesterReceiverMessages.h"
#include "IsolatedSiteStore.h"
#include "LegacyGlobalSettings.h"
#include "LegacySessionStateCoding.h"
#include "LogInitialization.h"
#include "Logging.h"
#include "NetworkConnectionToWebProcess.h"
#include "PageScaleFactor.h"
#include "ProcessThrottler.h"
#include "SecurityFlags.h"
#include "StreamClientConnection.h"
#include "StreamConnectionWorkQueue.h"
#include "TestParameter.h"
#include "UnifiedOriginStorageLevel.h"
#include "WebCookieJar.h"
#include "WebIDBConnectionToServer.h"
#include "WebPreferencesKeys.h"
#include "WebProcess.h"
// WebProcess.h only forward-declares WebProcessCreationParameters, which Swift needs complete to read its fields.
#include "WebProcessCreationParameters.h"
#include "WebProcessMessages.h"
#include "WebProcessProxy.h"
#include "WebProcessSupplement.h"
#include "WebResourceLoader.h"
#include "WebSWClientConnection.h"
// NetworkConnectionToWebProcess.h holds a RefPtr<WebSharedWorkerServerToContextConnection>, whose reset in Swift needs
// the complete type.
#include "WebSharedWorkerServerToContextConnection.h"
#include "WebsiteDataStoreParameters.h"
#include <WebCore/PermissionController.h>
#include <WebCore/StorageUtilities.h>

#if PLATFORM(COCOA)
#include "APISecurityOrigin.h"
#include "DefaultWebBrowserChecks.h"
#include "SandboxUtilities.h"
#include "ScreenTimeWebsiteDataSupport.h"
#include "WebsiteDataStoreClientCocoa.h"
#include "XPCEndpointMessages.h"
#include "XPCUtilities.h"
#endif

// ResourceLoadStatisticsStore.swift calls SQLite's C API, which off Apple has no SQLite3 module to come from.
#if !PLATFORM(COCOA)
#include <sqlite3.h>
#endif

// WebPageProxy's spelling message handlers in Swift ask the platform text checker.
#include "TextChecker.h"

// WebPageProxy::changeFontAttributes() takes one by value; WebPageProxy.h only forward-declares it.
#include <WebCore/FontAttributeChanges.h>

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
#if PLATFORM(COCOA)
#include <WebCore/CoreAudioCaptureUnit.h>
#endif
#endif
#if ENABLE(VIDEO)
#include <WebCore/MediaPlayer.h>
#endif
#endif

#if ENABLE(GPU_PROCESS)
#include "GPUConnectionToWebProcess.h"
#include "GPUConnectionToWebProcessMessages.h"
#include "GPUProcess.h"
#include "GPUProcessConnection.h"
#include "GPUProcessMessages.h"
#include "RemoteSharedResourceCache.h"
#include "RemoteSnapshotSink.h"
#include "SwiftReceiverRegistration.h"
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(GPU_PROCESS_MODEL)
#include "ModelBoundaryTypes.h"
#include "RemoteGPUModelMessages.h"
#endif

#if ENABLE(GPU_PROCESS_CORE_SWIFT)
#include <WebCore/LogInitialization.h>
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(VIDEO)
#include "RemoteMediaPlayerManager.h"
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

#if PLATFORM(COCOA) && ENABLE(MEDIA_STREAM)
#include "UserMediaCaptureManager.h"
#endif

#if ENABLE(GPU_PROCESS) && ENABLE(MEDIA_STREAM) && PLATFORM(COCOA)
#include "UserMediaCaptureManagerProxy.h"
#include "UserMediaCaptureManagerProxyMessages.h"
#endif

#if ENABLE(GPU_PROCESS_CDM_SWIFT)
// RemoteCDMFactory holds RemoteCDM in a HashMap of unique_ptr, which needs the complete type.
#include "RemoteCDM.h"
#include "RemoteCDMFactory.h"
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
#include "RemoteAudioSession.h"
#include "RemoteAudioSessionMessages.h"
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
#include "AudioMediaStreamTrackRendererInternalUnitManager.h"
#include "RemoteAudioMediaStreamTrackRendererInternalUnitManagerMessages.h"
#endif

#if ENABLE(GPU_PROCESS)
// The web process's image buffer backends, whose members ImageBufferBackends.swift implements.
#include "ImageBufferShareableBitmapBackend.h"
// GPUConnectionToWebProcess.swift holds the connection's rendering backends on every port with the GPU process.
#include "RemoteRenderingBackend.h"
// The web process's proxies of the GPU process's image buffers and rendering backend, for Swift that holds them.
#include "RemoteImageBufferProxy.h"
#include "RemoteImageBufferSetProxy.h"
#include "RemoteNativeImageProxy.h"
#include "RemoteRenderingBackendProxy.h"
#if HAVE(IOSURFACE)
#include "ImageBufferRemoteIOSurfaceBackend.h"
#include "ImageBufferShareableMappedIOSurfaceBitmapBackend.h"
#endif
#endif

// The API image, whose members WebImage.swift implements.
#include "WebImage.h"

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
#include "RemoteGraphicsContextGLProxy.h"
#include "RemoteGraphicsContextGLResources.h"
#include "RemoteGraphicsContextGLShims.h"
#endif
#if ENABLE(GPU_PROCESS) && ENABLE(WEBGL) && PLATFORM(COCOA)
#include "RemoteGraphicsContextGLProxyCocoa.h"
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
#include "RemoteMeshMessages.h"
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

// The web process's WebGPU proxies, which Swift implements.
#if ENABLE(GPU_PROCESS_WEBGPU_SWIFT)
#include "ModelDowncastConvertToBackingContext.h"
#include "RemoteAdapterProxy.h"
#include "RemoteBindGroupLayoutProxy.h"
#include "RemoteBindGroupProxy.h"
#include "RemoteBufferProxy.h"
#include "RemoteCommandBufferProxy.h"
#include "RemoteCommandEncoderProxy.h"
#include "RemoteCompositorIntegrationProxy.h"
#include "RemoteComputePassEncoderProxy.h"
#include "RemoteComputePipelineProxy.h"
#include "RemoteDeviceProxy.h"
#include "RemoteExternalTextureProxy.h"
#include "RemoteGPUProxy.h"
#include "RemoteMeshProxy.h"
#include "RemotePipelineLayoutProxy.h"
#include "RemotePresentationContextProxy.h"
#include "RemoteQuerySetProxy.h"
#include "RemoteQueueProxy.h"
#include "RemoteRenderBundleEncoderProxy.h"
#include "RemoteRenderBundleProxy.h"
#include "RemoteRenderPassEncoderProxy.h"
#include "RemoteRenderPipelineProxy.h"
#include "RemoteSamplerProxy.h"
#include "RemoteShaderModuleProxy.h"
#include "RemoteTextureProxy.h"
#include "RemoteTextureViewProxy.h"
#include "RemoteXRBindingProxy.h"
#include "RemoteXRProjectionLayerProxy.h"
#include "RemoteXRSubImageProxy.h"
#include "RemoteXRViewProxy.h"
#include "WebGPUDescriptorSerializers.h"
#include "WebGPUProxyIdentifiers.h"
#include "WebModelPlayer.h"
#endif

// The storage classes Swift implements or calls.
#include "BackgroundFetchStoreImpl.h"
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
#include "EnhancedSecuritySwiftTypes.h"
#include "FormDataReference.h"
#include "OriginQuotaManager.h"
// The network process's service worker classes and their messages, which the Swift service worker server calls.
#include "AuthenticationManager.h" // NOLINT
#include "BackgroundFetchLoad.h"
#include "Download.h"
#include "DownloadManager.h"
#include "NetworkLoad.h"
#include "NetworkProcess.h"
#include "NetworkProcessSupplement.h"
#include "NetworkResourceLoadParameters.h"
#include "NetworkResourceLoader.h"
#include "ServiceWorkerDownloadTask.h"
#include "ServiceWorkerDownloadTaskMessages.h"
#include "ServiceWorkerFetchTask.h"
#include "ServiceWorkerFetchTaskMessages.h"
#include "ServiceWorkerNavigationPreloader.h"
#include "ServiceWorkerSoftUpdateLoader.h"
// ServiceWorkerFetchTask.swift names IPC.SharedBufferReference, which the Cocoa media headers include.
#include "SharedBufferReference.h"
#include "WebFrameProxyFromNetworkProcessMessages.h"
#include "WebMessagePortChannelProvider.h"
#include "WebPage.h"
#include "WebResourceLoaderMessages.h"
#include "WebSWClientConnectionMessages.h"
#include "WebSWContextManagerConnection.h"
#include "WebSWContextManagerConnectionMessages.h"
#include "WebSWOriginStore.h"
#include "WebSWOriginTable.h"
#include "WebSWServerConnection.h"
#include "WebSWServerConnectionMessages.h"
#include "WebSWServerToContextConnection.h"
#include "WebSWServerToContextConnectionMessages.h"
#include "WebServiceWorkerFetchTaskClient.h"
#include "WebServiceWorkerProvider.h"
#include <WebCore/DocumentLoader.h>
#include <WebCore/SWContextManager.h>
#include <WebCore/ServiceWorkerThreadProxy.h>
#include <WebCore/WorkerScriptLoader.h>

// NetworkProcess holds a std::unique_ptr map of NetworkProcessSupplement (above), whose destructor Swift instantiates on import; C++ includes it only where used.
#include "NetworkConnectionToWebProcess.h"
#include "NetworkConnectionToWebProcessMessages.h"
#include "NetworkProcessMessages.h"

// The network process proxy and the C API's data store handles, which Swift implements or calls.
// NetworkProcessProxyMessages.h needs RemoteWorkerType.h and ResourceLoadInfo.h for the types of its decoded arguments.
#include "NetworkProcessProxy.h"
#include "NetworkProcessProxyMessages.h"
#include "NetworkProcessProxySwiftTypes.h"
#include "RemoteWorkerType.h"
#include "ResourceLoadInfo.h"
#include "WKAPICast.h"

// The C API's handle types and the legacy history client, which Swift implements or calls.
#include "WKArray.h"
#include "WKAuthenticationChallenge.h"
#include "WKAuthenticationDecisionListener.h"
#include "WKBackForwardListItemRef.h"
#include "WKBackForwardListRef.h"
#include "WKBundleFileHandleRef.h"
#include "WKBundleFrame.h"
#include "WKCertificateInfo.h"
#include "WKContext.h"
#include "WKContextConfigurationRef.h"
#include "WKContextHistoryClientImpl.h"
#include "WKCookieManager.h"
#include "WKCredential.h"
#include "WKData.h"
#include "WKDictionary.h"
#include "WKDownloadRef.h"
#include "WKErrorRef.h"
#include "WKFeature.h"
#include "WKFormSubmissionListener.h"
#include "WKFrame.h"
#include "WKFrameHandleRef.h"
#include "WKFrameInfoRef.h"
#include "WKFramePolicyListener.h"
#include "WKGeolocationManager.h"
#include "WKGeolocationPermissionRequest.h"
#include "WKGeolocationPosition.h"
#include "WKGeometry.h"
#include "WKHTTPCookieStoreRef.h"
#include "WKHitTestResultRef.h"
#include "WKIconDatabase.h"
#include "WKImage.h"
#include "WKInspector.h"
#include "WKJSHandleRef.h"
#include "WKKeyValueStorageManager.h"
#include "WKMediaKeySystemPermissionCallback.h"
#include "WKMessageListener.h"
#include "WKMockMediaDevice.h"
#include "WKMutableArray.h"
#include "WKMutableDictionary.h"
#include "WKNavigationActionRef.h"
#include "WKNavigationDataRef.h"
#include "WKNavigationRef.h"
#include "WKNavigationResponseRef.h"
#include "WKNotification.h"
#include "WKNotificationManager.h"
#include "WKNotificationPermissionRequest.h"
#include "WKNumber.h"
#include "WKOpenPanelParametersRef.h"
#include "WKOpenPanelResultListener.h"
#include "WKPageConfigurationRef.h"
#include "WKPageGroup.h"
#include "WKPluginInformation.h"
#include "WKProtectionSpace.h"
#include "WKQueryPermissionResultCallback.h"
#include "WKRenderLayer.h"
#include "WKRenderObject.h"
#include "WKResourceCacheManager.h"
#include "WKScriptMessageRef.h"
#include "WKSecurityOriginRef.h"
#include "WKSessionStateRef.h"
#include "WKString.h"
#include "WKTestingSupport.h"
#include "WKTextChecker.h"
#include "WKURL.h"
#include "WKURLRequest.h"
#include "WKURLResponse.h"
#include "WKUserContentControllerRef.h"
#include "WKUserContentURLPattern.h"
#include "WKUserMediaPermissionRequest.h"
#include "WKUserScriptRef.h"
#include "WKWebsiteDataStoreConfigurationRef.h"
#include "WKWebsiteDataStoreRef.h"
#include "WKWebsitePolicies.h"
#include "WKWindowFeaturesRef.h"

#include "WebResourceLoadStatisticsStore.h"
#include "SQLiteStorageArea.h"
#include "WebExtensionDeclarativeNetRequestSQLiteStore.h"
#include "WebExtensionRegisteredScriptsSQLiteStore.h"
#include "WebExtensionSQLiteStore.h"
#include "WebExtensionStorageSQLiteStore.h"
#include "NotificationPermissionRequestManager.h" // NOLINT
#include "WebNotificationManager.h"
#include "WebNotificationManagerMessages.h"
#include "WebNotificationManagerProxy.h"
#if ENABLE(WEB_PUSH_NOTIFICATIONS)
#include "NetworkNotificationManager.h"
#endif
#include "WebPageProxyTesting.h"

#if ENABLE(CONTENT_EXTENSIONS)
// The content rule list store, its API objects and the network process's rule list manager, whose members are Swift.
#include "APIContentRuleList.h"
#include "APIContentRuleListAction.h"
#include "APIContentRuleListStore.h"
#include "NetworkContentRuleListManager.h"
#include "WebCompiledContentRuleList.h"
#include "WebCompiledContentRuleListData.h"
#endif

// The C API's private declarations, which Swift implements with `@c @implementation` like the public ones, and its content
// rule list store, whose type ID is Swift. WKPreferencesRefPrivate.h is also included by WKAPICast.h.
#include "WKContextPrivate.h"
#include "WKPreferencesRefPrivate.h"
#include "WKStringPrivate.h"
#include "WKUserContentExtensionStoreRef.h"
#if PLATFORM(COCOA)
#include "WKCertificateInfoMac.h"
#include "WKContextPrivateMac.h"
#include "WKErrorCF.h"
#include "WKPagePrivateMac.h"
#include "WKWebArchiveRef.h"
#include "WKWebArchiveResource.h"
#endif

// UIProcess Automation & Inspector Swift headers.
#include <WebCore/Cookie.h>
#include <wtf/JSONValues.h>

#if ENABLE(WEBDRIVER_BIDI)
#include "BidiSessionAgent.h"
#include "BidiUserContext.h"
#include "WebDriverBidiProcessor.h"
#endif

#if ENABLE(REMOTE_INSPECTOR)
#include "InspectorPassthroughChannel.h"
#endif

#include "BrowsingContextGroup.h"
#include "DebuggerPauseCoordinator.h"
#include "FrameInspectorTarget.h"
#include "InspectorBackendSyncState.h"
#include "InspectorBrowserAgent.h"
#include "InspectorCookieStoreHelpers.h"
#include "ProvisionalPageProxy.h"
#include "WebAutomationSession.h"
#include "WebInspectorBackendMessages.h"
#include "WebInspectorBackendProxy.h"
#include "WebInspectorUIProxy.h"
#include "WebInspectorUtilities.h"
#include "WebPageInspectorController.h"

#if ENABLE(WEBDRIVER_ACTIONS_API)
#include "SimulatedInputDispatcher.h"
#endif

#if ENABLE(WEBDRIVER_BIDI)
#include "BidiBrowserAgent.h"
#include "BidiBrowsingContextAgent.h"
#include "BidiDigitalCredentialsAgent.h"
#include "BidiEmulationAgent.h"
#include "BidiInputAgent.h"
#include "BidiPermissionsAgent.h"
#include "BidiScriptAgent.h"
#include "BidiStorageAgent.h"
#endif

#include "FrameInspectorTargetProxy.h"
#include "InspectorStorageAgent.h"
#include "InspectorTargetProxy.h"
#include "PageInspectorTarget.h"
#include "PageInspectorTargetProxy.h"
#include "ProxyingNetworkAgent.h"
#include "ProxyingPageAgent.h"
#include "RemoteWebInspectorUIProxy.h"

#if ENABLE(INSPECTOR_EXTENSIONS)
#include "WebInspectorUIExtensionControllerProxy.h"
#endif

#if ENABLE(REMOTE_INSPECTOR)
#include "WebPageDebuggable.h"
#endif

#if ENABLE(WEBASSEMBLY_DEBUGGER) && ENABLE(REMOTE_INSPECTOR)
#include "WasmDebuggerDebuggable.h"
#endif

#if ENABLE(ATTACHMENT_ELEMENT)
#include "APIAttachment.h"
#endif
#include "APIContentWorld.h"
#include "APIContentWorldConfiguration.h"
#include "APIData.h"
#include "APIDataTask.h"
#include "APIDownloadClient.h"
#include "APIFormInfo.h"
#include "APIFrameHandle.h"
#include "APIFrameInfo.h"
#include "APIGeometry.h"
#include "APIInspectorConfiguration.h"
#include "APINavigation.h"
#include "APIOpenPanelParameters.h"
#include "APIPageConfiguration.h"
#include "APIProcessPoolConfiguration.h"
#include "APITargetedElementInfo.h"
#include "APIUserScript.h"
#include "APIUserStyleSheet.h"
#include "APIWebsitePolicies.h"
// APIPageConfiguration.h only forward-declares the classes its Data struct holds in RefPtrs, which Swift needs complete to copy it.
#if ENABLE(APPLICATION_MANIFEST)
#include "APIApplicationManifest.h"
#endif
#include "AgentClusterKeyingReservation.h"
#include "BrowsingWarning.h"
#include "DownloadProxy.h"
#include "DownloadProxyMap.h"
#include "InjectUserScriptImmediately.h"
#include "ProcessLauncher.h"
#include "ServiceWorkerNotificationHandler.h"
#include "UserContentControllerParameters.h"
#include "WebImage.h"
#include "WebNotification.h"
#include "WebNotificationIdentifier.h"
#include "WebNotificationManagerMessageHandler.h"
#include "WebPageGroup.h"
#include "WebProcessPool.h"
#include "WebScriptMessageHandler.h"
#include "WebUserContentControllerProxy.h"
// The website data store and its configuration, which Swift implements.
#include "WebsiteDataStore.h"
#include "WebsiteDataStoreConfiguration.h"
#include "WebsiteDataSwiftTypes.h"
#include <WebCore/AuthenticationChallenge.h>
#include <WebCore/MIMETypeRegistry.h>
#include <WebCore/ResourceRequest.h>

#if USE(GLIB) && OS(LINUX)
#include "glib/FlatpakLauncher.h"
#if ENABLE(BUBBLEWRAP_SANDBOX)
#include "glib/BubblewrapLauncher.h"
#include "glib/XDGDBusProxy.h"
#endif
#include <wtf/glib/Sandbox.h>
#endif

#if PLATFORM(GTK) || PLATFORM(WPE)
#include "NotificationService.h"
#endif

#if ENABLE(VIDEO) || ENABLE(WEB_AUDIO)
#include "RemoteMediaSessionClientProxy.h"
#include "RemoteMediaSessionManagerProxy.h"
#include "RemoteMediaSessionProxy.h"
#endif

#if ENABLE(GAMEPAD)
#include "GamepadData.h"
#include "UIGamepad.h"
#include "UIGamepadProvider.h"
#endif

#if ENABLE(SEC_ITEM_SHIM)
#include "SecItemShimProxy.h"
#endif

// The UI process's Swift sends to the web content process with these messages' C++ senders (CxxSenders).
#include "EventDispatcherMessages.h"
#include "WebFrameMessages.h"
#include "WebPageMessages.h"

// WebPageProxyMessageReceiver.swift implements the dispatch functions this header declares (SwiftDispatch::WebPageProxy).
#include "WebPageProxyMessages.h"
