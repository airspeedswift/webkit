list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES
    "${WEBCORE_DIR}/platform/image-decoders"
)

list(APPEND WebCore_SOURCES
    platform/image-decoders/SwiftImageDecoder.cpp
)

if (USE_CAIRO)
    list(APPEND WebCore_SOURCES
        platform/image-decoders/cairo/ImageBackingStoreCairo.cpp
    )
elseif (USE_SKIA)
    list(APPEND WebCore_SOURCES
        platform/image-decoders/skia/ImageBackingStoreSkia.cpp
    )
endif ()
