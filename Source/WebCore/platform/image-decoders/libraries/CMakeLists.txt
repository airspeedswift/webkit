# WebCoreImageCodecLibraries, the owners of the image codec libraries' handles (zlib, libjpeg, libpng, libwebp, libavif,
# libjxl and lcms2) for WebCore's image decoders in Swift: a static library linked into WebCore, which WebCore's Swift imports
# and which alone imports the libraries' Clang modules. It is in a directory of its own so that its .swiftmodule
# doesn't sit beside WebCore's. CLAIMS.md lists what its unsafe code relies on.
set(_image_codec_library_sources
    ${CMAKE_CURRENT_SOURCE_DIR}/Inflater.swift
    ${CMAKE_CURRENT_SOURCE_DIR}/WebP.swift
)
if ("CJPEGReader" IN_LIST WEBKIT_SWIFT_IMAGE_LIBRARY_MODULES)
    list(APPEND _image_codec_library_sources ${CMAKE_CURRENT_SOURCE_DIR}/JPEGReader.swift ${CMAKE_CURRENT_SOURCE_DIR}/ImageCodecJPEG.c)
endif ()
if ("CPNGReader" IN_LIST WEBKIT_SWIFT_IMAGE_LIBRARY_MODULES)
    list(APPEND _image_codec_library_sources ${CMAKE_CURRENT_SOURCE_DIR}/PNGReader.swift ${CMAKE_CURRENT_SOURCE_DIR}/ImageCodecPNG.c)
endif ()
# With clang-cl, swiftc archives the library with lib.exe, which cannot read the LLVM bitcode that LTO makes of the C
# readers ("LNK1107: invalid or corrupt file"), so there they are compiled to object code.
if (MSVC AND LTO_MODE)
    set_source_files_properties(${CMAKE_CURRENT_SOURCE_DIR}/ImageCodecJPEG.c ${CMAKE_CURRENT_SOURCE_DIR}/ImageCodecPNG.c
        PROPERTIES COMPILE_OPTIONS -fno-lto)
endif ()
if ("CAVIF" IN_LIST WEBKIT_SWIFT_IMAGE_LIBRARY_MODULES)
    list(APPEND _image_codec_library_sources ${CMAKE_CURRENT_SOURCE_DIR}/AVIFDecoder.swift)
endif ()
if ("CJXL" IN_LIST WEBKIT_SWIFT_IMAGE_LIBRARY_MODULES)
    list(APPEND _image_codec_library_sources ${CMAKE_CURRENT_SOURCE_DIR}/JXLDecoder.swift)
endif ()
if ("CLCMS2" IN_LIST WEBKIT_SWIFT_IMAGE_LIBRARY_MODULES)
    list(APPEND _image_codec_library_sources ${CMAKE_CURRENT_SOURCE_DIR}/ColorTransform.swift)
endif ()

add_library(WebCoreImageCodecLibraries STATIC ${_image_codec_library_sources})
set_target_properties(WebCoreImageCodecLibraries PROPERTIES Swift_MODULE_NAME WebCoreImageCodecLibraries)
# On Windows, a Swift object auto-links a static library's module as lib<name>.lib, so the archive takes that name.
if (WIN32)
    set_target_properties(WebCoreImageCodecLibraries PROPERTIES PREFIX "lib")
endif ()
# The Swift objects that import the module auto-link it by name (-lWebCoreImageCodecLibraries, which
# WEBKIT_LINK_SWIFT_RUNTIME extracts off the Apple ports), so every image that links them searches the archive's
# directory.
target_link_directories(WebCoreImageCodecLibraries INTERFACE "$<TARGET_LINKER_FILE_DIR:WebCoreImageCodecLibraries>")
foreach (_library IN ITEMS ZLIB::ZLIB JPEG::JPEG PNG::PNG WebP::demux AVIF::AVIF JPEGXL::jxl LCMS2::LCMS2)
    if (TARGET ${_library})
        target_link_libraries(WebCoreImageCodecLibraries PRIVATE ${_library})
    endif ()
endforeach ()

# No C++ includes the generated header; the macro below needs the target anyway.
set(WebCoreImageCodecLibraries_SWIFT_INTEROP_SOURCES "")
add_custom_target(WebCoreImageCodecLibraries_SwiftInterop)
set(WebCoreImageCodecLibraries_SWIFT_NO_UNDERLYING_MODULE TRUE)

WEBKIT_SETUP_SWIFT_AND_GENERATE_SWIFT_CPP_INTEROP_HEADER(WebCoreImageCodecLibraries WebCoreImageCodecLibraries
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "WebCoreImageCodecLibrariesSwift-Generated.h")

webkit_target_add_swift_options(WebCoreImageCodecLibraries
    ${WEBKIT_SWIFT_EXPERIMENTAL_FEATURE_FLAGS}
    ${WEBKIT_SWIFT_MEMORY_SAFETY_FLAGS}
    "-Werror DeprecatedDeclaration"
    -warnings-as-errors
)

# For the Swift that imports the module.
set(WebCoreImageCodecLibraries_SWIFT_MODULE_DIR "${CMAKE_CURRENT_BINARY_DIR}" CACHE INTERNAL "Where WebCoreImageCodecLibraries.swiftmodule is built")
