//
// Copyright (C) 2009 Google Inc. All rights reserved.
// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//     * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//     * Neither the name of Google Inc. nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

public import WebCore_Private.Core.SQLiteFileSystem
internal import wtf

private let databaseFileSuffixes = ["", "-shm", "-wal"]

/// Appends `suffix` to the path's own code units, so a path holding a lone surrogate keeps it.
private func databaseFilePath(_ filePath: borrowing WTF.String, suffix: Swift.String) -> WTF.String {
    if filePath.is8Bit() {
        let characters: Span<UInt8> = WTF.bytesOfLatin1Characters(filePath.span8())
        var bytes: [UInt8] = []
        bytes.reserveCapacity(characters.count + suffix.utf8.count)
        for index in characters.indices {
            bytes.append(characters[index])
        }
        bytes.append(contentsOf: suffix.utf8)
        return WTF.String(WTF.latin1CharactersOfBytes(bytes.span))
    }

    let characters: Span<UInt16> = filePath.checkedSpan16()
    var codeUnits: [UInt16] = []
    codeUnits.reserveCapacity(characters.count + suffix.utf16.count)
    for index in characters.indices {
        codeUnits.append(characters[index])
    }
    codeUnits.append(contentsOf: suffix.utf16)
    return WTF.String(codeUnits.span)
}

extension WebCore.SQLiteFileSystem {
    /// Makes the directory and its parents; false for an empty path.
    @cxx
    @implementation
    public static func ensureDatabaseDirectoryExists(_ path: WTF.String) -> Bool {
        guard !path.isEmpty() else {
            return false
        }
        return FileSystem.makeAllDirectories(path)
    }

    @cxx
    @implementation
    static func ensureDatabaseFileExists(_ fileName: WTF.String, _ checkPathOnly: Bool) -> Bool {
        guard !fileName.isEmpty() else {
            return false
        }

        if checkPathOnly {
            return ensureDatabaseDirectoryExists(FileSystem.parentPath(fileName))
        }

        return FileSystem.fileExists(fileName)
    }

    @cxx
    @implementation
    static func deleteEmptyDatabaseDirectory(_ path: WTF.String) -> Bool {
        FileSystem.deleteEmptyDirectory(path)
    }

    /// Deletes the database file and its -shm and -wal files; true when none of them is left.
    @cxx
    @implementation
    public static func deleteDatabaseFile(_ filePath: WTF.String) -> Bool {
        var fileExists = false
        for suffix in databaseFileSuffixes {
            let path = databaseFilePath(filePath, suffix: suffix)
            _ = FileSystem.deleteFile(path)
            if FileSystem.fileExists(path) {
                fileExists = true
            }
        }

        return !fileExists
    }

    /// Moves the database file and its -shm and -wal files; true when every move succeeds.
    @cxx
    @implementation
    public static func moveDatabaseFile(_ oldFilePath: WTF.String, _ newFilePath: WTF.String) -> Bool {
        var allMoved = true
        for suffix in databaseFileSuffixes {
            let moved = FileSystem.moveFile(databaseFilePath(oldFilePath, suffix: suffix), databaseFilePath(newFilePath, suffix: suffix))
            allMoved = moved && allMoved
        }

        return allMoved
    }

    /// The total size of the database file and its -shm and -wal files.
    @cxx
    @implementation
    public static func databaseFileSize(_ filePath: WTF.String) -> UInt64 {
        databaseFileSuffixes.reduce(0) { totalSize, suffix in
            // uint64_t is UInt64 on Darwin and UInt (unsigned long) on 64-bit Linux.
            totalSize &+ UInt64(fileSizeOrZero(databaseFilePath(filePath, suffix: suffix)))
        }
    }
}
