//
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

internal import CxxStdlib
public import WebCore_Private.Core.SQLiteConnection
public import wtf.Core.text.WTFString
#if canImport(SQLite3)
internal import SQLite3
#else
internal import WebCore_Private.Core.SQLiteDatabase // Its <sqlite3.h> gives the SQLITE_ codes, off Apple not a module of its own.
#endif

// MARK: - Statement

/// A prepared statement.
///
/// A cached one is reset, with its bindings cleared, when this ends; any other is finalized.
@_spi(SQLite)
@_expose(!Cxx)
@frozen
public struct SQLiteStatement: ~Copyable {
    @usableFromInline
    let connection: WebCore.SQLiteConnection
    @usableFromInline
    let handle: WebCore.SQLiteStatementHandle

    @inlinable
    init(_ connection: WebCore.SQLiteConnection, _ handle: WebCore.SQLiteStatementHandle) {
        self.connection = connection
        self.handle = handle
    }

    deinit {
        connection.endUse(handle)
    }

    // MARK: Binding

    /// Binds an integer to the parameter at the index.
    public mutating func bind(_ value: Int32, at index: Int32) throws(SQLiteError) {
        try bind(Int64(value), at: index)
    }

    /// Binds an integer to the parameter at the index.
    public mutating func bind(_ value: Int64, at index: Int32) throws(SQLiteError) {
        try SQLiteError.check(connection.bindScalar(handle, index, .integer(value)), connection)
    }

    /// Binds a real number to the parameter at the index.
    public mutating func bind(_ value: Double, at index: Int32) throws(SQLiteError) {
        try SQLiteError.check(connection.bindScalar(handle, index, .real(value)), connection)
    }

    /// Binds NULL to the parameter at the index.
    public mutating func bindNull(at index: Int32) throws(SQLiteError) {
        try SQLiteError.check(connection.bindScalar(handle, index, .null), connection)
    }

    /// Binds the text, or NULL for nil, to the parameter at the index.
    public mutating func bind(_ text: Swift.String?, at index: Int32) throws(SQLiteError) {
        guard let text else {
            return try bindNull(at: index)
        }
        try SQLiteError.check(connection.bindText(handle, index, sqliteWTFString(text), .Text), connection)
    }

    /// Binds the text to the parameter at the index.
    @inlinable
    public mutating func bind(text: borrowing WTF.String, at index: Int32) throws(SQLiteError) {
        try SQLiteError.check(connection.bindText(handle, index, text, .Text), connection)
    }

    /// Binds the bytes as a blob to the parameter at the index.
    public mutating func bind(_ bytes: Span<UInt8>, at index: Int32) throws(SQLiteError) {
        try SQLiteError.check(connection.bindBlob(handle, index, bytes), connection)
    }

    /// Binds the bytes as a blob, or NULL for nil, to the parameter at the index.
    public mutating func bind(_ bytes: [UInt8]?, at index: Int32) throws(SQLiteError) {
        guard let bytes else {
            return try bindNull(at: index)
        }
        try bind(bytes.span, at: index)
    }

    /// Binds the string's UTF-16 code units, as a blob, to the parameter at the index.
    public mutating func bind(utf16Blob text: borrowing WTF.String, at index: Int32) throws(SQLiteError) {
        try SQLiteError.check(connection.bindText(handle, index, text, .UTF16Blob), connection)
    }

    /// Binds the values to consecutive parameters, starting at the index.
    public mutating func bind(_ values: [Int64], startingAt index: Int32) throws(SQLiteError) {
        for (offset, value) in values.enumerated() {
            try bind(value, at: index &+ Int32(truncatingIfNeeded: offset))
        }
    }

    /// Binds the values to consecutive parameters, starting at the index.
    public mutating func bind(_ values: [Swift.String], startingAt index: Int32) throws(SQLiteError) {
        for (offset, value) in values.enumerated() {
            try bind(value, at: index &+ Int32(truncatingIfNeeded: offset))
        }
    }

    /// Binds the keys, as the text of a JSON array of strings, to the parameter at the index.
    public mutating func bind(jsonArray keys: [WTF.String], at index: Int32) throws(SQLiteError) {
        var builder = SQLiteJSONArrayBuilder()
        for (position, key) in keys.enumerated() {
            try builder.append(key, isFirst: position == 0)
        }
        let units = try builder.finish()
        try SQLiteError.check(connection.bindText(handle, index, WTF.String(units.span), .Text), connection)
    }

    // MARK: Inspecting

    /// The statement's SQL with its bound values in place, or empty when SQLite has none.
    public var expandedSQL: Swift.String {
        sqliteSwiftString(connection.expandedSQL(handle))
    }

    // MARK: Stepping

    /// True for a row, false when done.
    @inlinable
    public mutating func step() throws(SQLiteError) -> Bool {
        let result = connection.step(handle)
        if result == SQLiteError.row {
            return true
        }
        if result == SQLiteError.done {
            return false
        }
        throw SQLiteError(result, connection)
    }

    /// Resets the statement to run again, which keeps its bindings.
    public mutating func reset() throws(SQLiteError) {
        try SQLiteError.check(connection.reset(handle), connection)
    }

    /// Steps once, and fails unless the statement is then done.
    public mutating func execute() throws(SQLiteError) {
        let result = connection.step(handle)
        if result != SQLiteError.done {
            throw SQLiteError(result, connection)
        }
    }

    /// Calls the body with each row.
    @inlinable
    public mutating func forEachRow(_ body: (borrowing SQLiteRow) throws(SQLiteError) -> Void) throws(SQLiteError) {
        while try step() {
            try body(SQLiteRow(self))
        }
    }

    /// The body's result for the first row, or nil when there is no row.
    @inlinable
    public mutating func firstRow<Value>(_ body: (borrowing SQLiteRow) throws(SQLiteError) -> Value) throws(SQLiteError) -> Value? {
        guard try step() else {
            return nil
        }
        return try body(SQLiteRow(self))
    }

    /// The body's result for the only row, or nil when there is no row; fails unless the statement is then done.
    public mutating func onlyRow<Value>(_ body: (borrowing SQLiteRow) throws(SQLiteError) -> Value) throws(SQLiteError) -> Value? {
        guard let value = try firstRow(body) else {
            return nil
        }
        try execute()
        return value
    }
}

@available(*, unavailable)
extension SQLiteStatement: Sendable {}

extension WebCore.SQLiteScalar {
    fileprivate static func integer(_ value: Int64) -> WebCore.SQLiteScalar {
        WebCore.SQLiteScalar(kind: .Integer, integer: value, real: 0)
    }

    fileprivate static func real(_ value: Double) -> WebCore.SQLiteScalar {
        WebCore.SQLiteScalar(kind: .Real, integer: 0, real: value)
    }

    fileprivate static var null: WebCore.SQLiteScalar {
        WebCore.SQLiteScalar(kind: .Null, integer: 0, real: 0)
    }
}

private struct SQLiteJSONArrayBuilder {
    private static let maximumUnitCount = 2_147_483_635
    private static let maximumByteCount = 2_147_483_645
    private static let quote = UInt16(UInt8(ascii: "\""))
    private static let comma = UInt16(UInt8(ascii: ","))
    private static let backslash = UInt16(UInt8(ascii: "\\"))
    private static let lowercaseU = UInt16(UInt8(ascii: "u"))
    private static let zero = UInt16(UInt8(ascii: "0"))
    private static let lowercaseA = UInt16(UInt8(ascii: "a"))

    private var units: [UInt16] = [UInt16(UInt8(ascii: "["))]
    private var extraBytes = 0

    mutating func append(_ key: WTF.String, isFirst: Bool) throws(SQLiteError) {
        if !isFirst {
            units.append(Self.comma)
        }
        units.append(Self.quote)
        if key.is8Bit() {
            let characters: Span<WTF.Latin1Character> = key.span8()
            for i in characters.indices {
                try appendEscaped(UInt16(characters[i].value))
            }
        } else {
            let characters: Span<UInt16> = key.checkedSpan16()
            for i in characters.indices {
                try appendEscaped(characters[i])
            }
        }
        units.append(Self.quote)
    }

    mutating func finish() throws(SQLiteError) -> [UInt16] {
        units.append(UInt16(UInt8(ascii: "]")))
        guard units.count <= Self.maximumUnitCount, units.count + extraBytes <= Self.maximumByteCount else {
            throw SQLiteError(SQLITE_TOOBIG)
        }
        return units
    }

    private mutating func appendEscaped(_ unit: UInt16) throws(SQLiteError) {
        switch unit {
        case 0x00...0x1F:
            let low = unit & 0xF
            units.append(Self.backslash)
            units.append(Self.lowercaseU)
            units.append(Self.zero)
            units.append(Self.zero)
            units.append(Self.zero + (unit >> 4))
            units.append(low < 10 ? Self.zero + low : Self.lowercaseA - 10 + low)
        case Self.quote, Self.backslash:
            units.append(Self.backslash)
            units.append(unit)
        case 0x80...0x7FF:
            extraBytes += 1
            units.append(unit)
        case 0xDC00...0xDFFF where (0xD800...0xDBFF).contains(units.last ?? 0):
            units.append(unit)
        case 0x800...:
            extraBytes += 2
            units.append(unit)
        default:
            units.append(unit)
        }
        if units.count + extraBytes > Self.maximumByteCount {
            throw SQLiteError(SQLITE_TOOBIG)
        }
    }
}

// MARK: - Row

/// The current row of a statement, for the closure it is passed to.
///
/// A column outside the row reads as NULL.
@_spi(SQLite)
@_expose(!Cxx)
@frozen
public struct SQLiteRow: ~Copyable, ~Escapable {
    @usableFromInline
    internal let connection: WebCore.SQLiteConnection
    @usableFromInline
    internal let handle: WebCore.SQLiteStatementHandle

    @_lifetime(borrow statement)
    @inlinable
    init(_ statement: borrowing SQLiteStatement) {
        connection = statement.connection
        handle = statement.handle
    }

    /// The column as an integer, truncated to 32 bits.
    public func int32(_ column: Int32) -> Int32 {
        Int32(truncatingIfNeeded: int64(column))
    }

    /// The column as an integer.
    public func int64(_ column: Int32) -> Int64 {
        connection.columnScalar(handle, column, .Integer).integer
    }

    /// The column as a real number.
    public func double(_ column: Int32) -> Double {
        connection.columnScalar(handle, column, .Real).real
    }

    /// The column as text; null for NULL and for invalid UTF-8.
    @inlinable
    public func text(_ column: Int32) -> WTF.String {
        connection.columnText(handle, column)
    }

    /// Whether the column is NULL.
    public func isNull(_ column: Int32) -> Bool {
        connection.isColumnNull(handle, column)
    }

    /// The column's blob, copied.
    public func bytes(_ column: Int32) -> [UInt8] {
        withBlob(column) { bytes in
            var array: [UInt8] = []
            array.reserveCapacity(bytes.count)
            for index in bytes.indices {
                array.append(bytes[index])
            }
            return array
        }
    }

    /// The column's blob read as UTF-16 code units.
    public func utf16String(_ column: Int32) -> WTF.String {
        connection.columnBlobAsUTF16String(handle, column)
    }

    /// The column's bytes, valid only inside the body.
    ///
    /// Until the body returns, every use of the connection traps, except lending another blob.
    public func withBlob<Result, Failure: Error>(_ column: Int32, _ body: (Span<UInt8>) throws(Failure) -> Result) throws(Failure) -> Result
    {
        let loan = connection.lendColumnBlob(handle, column)
        return try body(loan.span())
    }

    // The row's blobs, by column, valid only inside the body. Until it returns, every use of the connection traps, except lending another blob.
    func withBlobs<Result, Failure: Error>(_ body: (borrowing WebCore.SQLiteBlobLoan) throws(Failure) -> Result) throws(Failure) -> Result {
        let loan = connection.lendRowBlobs(handle)
        return try body(loan)
    }
}
