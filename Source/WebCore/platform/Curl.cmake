list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES
    "${WEBCORE_DIR}/platform/network/curl"
)

list(APPEND WebCore_SOURCES
    platform/network/curl/AuthenticationChallengeCurl.cpp
    platform/network/curl/CertificateInfoCurl.cpp
    platform/network/curl/CookieJarDB.cpp
    platform/network/curl/CookieUtil.cpp
    platform/network/curl/CurlContext.cpp
    platform/network/curl/CurlMultipartHandle.cpp
    platform/network/curl/CurlProxySettings.cpp
    platform/network/curl/CurlRequest.cpp
    platform/network/curl/CurlSSLHandle.cpp
    platform/network/curl/CurlStreamScheduler.cpp
    platform/network/curl/CurlStreamSwiftBoundary.cpp
    platform/network/curl/CurlSwiftBoundary.cpp
    platform/network/curl/DNSResolveQueueCurl.cpp
    platform/network/curl/OpenSSLHelper.cpp
    platform/network/curl/OpenSSLSwiftBoundary.cpp
    platform/network/curl/ProtectionSpaceCurl.cpp
    platform/network/curl/PublicSuffixStoreCurl.cpp
    platform/network/curl/ResourceErrorCurl.cpp
    platform/network/curl/ResourceRequestCurl.cpp
    platform/network/curl/ResourceResponseCurl.cpp
)

list(APPEND WebCore_PRIVATE_FRAMEWORK_HEADERS
    platform/network/curl/AuthenticationChallenge.h
    platform/network/curl/CertificateInfo.h
    platform/network/curl/CookieJarDB.h
    platform/network/curl/CookieJarDBSwiftTypes.h
    platform/network/curl/CookieUtil.h
    platform/network/curl/CurlContext.h
    platform/network/curl/CurlMultipartHandle.h
    platform/network/curl/CurlMultipartHandleClient.h
    platform/network/curl/CurlParsersSwiftTypes.h
    platform/network/curl/CurlProxySettings.h
    platform/network/curl/CurlRequest.h
    platform/network/curl/CurlResponse.h
    platform/network/curl/CurlSSLHandle.h
    platform/network/curl/CurlStream.h
    platform/network/curl/CurlStreamScheduler.h
    platform/network/curl/CurlStreamSwiftBoundary.h
    platform/network/curl/CurlSwiftBoundary.h
    platform/network/curl/CurlSwiftBoundaryTypes.h
    platform/network/curl/DNSResolveQueueCurl.h
    platform/network/curl/OpenSSLHelper.h
    platform/network/curl/OpenSSLSwiftBoundary.h
    platform/network/curl/ProtectionSpaceCurl.h
    platform/network/curl/ResourceError.h
    platform/network/curl/ResourceRequest.h
    platform/network/curl/ResourceResponse.h
)

list(APPEND WebCore_LIBRARIES
    CURL::libcurl
    LibPSL::LibPSL
    OpenSSL::SSL
)
