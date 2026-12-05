// Translated from libjpeg-turbo 3.1.4.1's jstdhuff.c.
//
// Copyright (C) 1991-1998, Thomas G. Lane.
// Modified 2002-2009 by Guido Vollbeding.
// libjpeg-turbo Modifications:
// Copyright (C) 2009-2011, 2014-2016, 2018-2024, D. R. Commander.
// Copyright (C) 2009, 2015, Pierre Ossman for Cendio AB.
// Copyright (C) 2013, MIPS Technologies, Inc., California.
// Copyright (C) 2015, Google, Inc.
//
// libjpeg-turbo is covered by two compatible BSD-style open source licenses: the IJG (Independent JPEG Group)
// License, listed in libjpeg-turbo's README.ijg, which applies to the libjpeg API library, including any code
// inherited from libjpeg and any modifications to that code; and the Modified (3-clause) BSD License below.
// The IJG License follows the BSD License, verbatim from the LEGAL ISSUES section of libjpeg-turbo's README.ijg.
//
// Copyright (C) 2009-2026 D. R. Commander.  All Rights Reserved.
// Copyright (C) 2015 Viktor Szathmáry.  All Rights Reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// - Redistributions of source code must retain the above copyright notice,
//   this list of conditions and the following disclaimer.
// - Redistributions in binary form must reproduce the above copyright notice,
//   this list of conditions and the following disclaimer in the documentation
//   and/or other materials provided with the distribution.
// - Neither the name of the libjpeg-turbo Project nor the names of its
//   contributors may be used to endorse or promote products derived from this
//   software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS",
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.
//
// In plain English:
//
// 1. We don't promise that this software works.  (But if you find any bugs,
//    please let us know!)
// 2. You can use this software for whatever you want.  You don't have to pay us.
// 3. You may not pretend that you wrote this software.  If you use it in a
//    program, you must acknowledge somewhere in your documentation that
//    you've used the IJG code.
//
// In legalese:
//
// The authors make NO WARRANTY or representation, either express or implied,
// with respect to this software, its quality, accuracy, merchantability, or
// fitness for a particular purpose.  This software is provided "AS IS", and you,
// its user, assume the entire risk as to its quality and accuracy.
//
// This software is copyright (C) 1991-2020, Thomas G. Lane, Guido Vollbeding.
// All Rights Reserved except as specified below.
//
// Permission is hereby granted to use, copy, modify, and distribute this
// software (or portions thereof) for any purpose, without fee, subject to these
// conditions:
// (1) If any part of the source code for this software is distributed, then this
// README file must be included, with this copyright and no-warranty notice
// unaltered; and any additions, deletions, or changes to the original files
// must be clearly indicated in accompanying documentation.
// (2) If only executable code is distributed, then the accompanying
// documentation must state that "this software is based in part on the work of
// the Independent JPEG Group".
// (3) Permission for use of this software is granted only if the user accepts
// full responsibility for any undesirable consequences; the authors accept
// NO LIABILITY for damages of any kind.
//
// These conditions apply to any software derived from or based on the IJG code,
// not just to the unmodified library.  If you use our work, you ought to
// acknowledge us.
//
// Permission is NOT granted for the use of any IJG author's name or company name
// in advertising or publicity relating to this software or products derived from
// it.  This software may be referred to only as "the Independent JPEG Group's
// software".
//
// We specifically permit and encourage the use of this software as the basis of
// commercial products, provided that all warranty or liability claims are
// assumed by the product vendor.
//
// The standard Huffman tables (jstdhuff.c).

/// jstdhuff.c: the standard Huffman tables (cf.
///
/// JPEG standard section K.3).
enum JPEGStandardHuffmanTables {
    static let bitsDcLuminance: [UInt8] = [
        0, 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0,
        0,
    ]
    static let valDcLuminance: [UInt8] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11,
    ]
    static let bitsAcLuminance: [UInt8] = [
        0, 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1,
        125,
    ]
    static let valAcLuminance: [UInt8] = [
        1, 2, 3, 0, 4, 17, 5, 18, 33, 49, 65, 6, 19, 81, 97, 7,
        34, 113, 20, 50, 129, 145, 161, 8, 35, 66, 177, 193, 21, 82, 209, 240,
        36, 51, 98, 114, 130, 9, 10, 22, 23, 24, 25, 26, 37, 38, 39, 40,
        41, 42, 52, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73,
        74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104, 105,
        106, 115, 116, 117, 118, 119, 120, 121, 122, 131, 132, 133, 134, 135, 136, 137,
        138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165, 166, 167,
        168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195, 196, 197,
        198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218, 225, 226,
        227, 228, 229, 230, 231, 232, 233, 234, 241, 242, 243, 244, 245, 246, 247, 248,
        249, 250,
    ]
    static let bitsDcChrominance: [UInt8] = [
        0, 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0,
        0,
    ]
    static let valDcChrominance: [UInt8] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11,
    ]
    static let bitsAcChrominance: [UInt8] = [
        0, 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2,
        119,
    ]
    static let valAcChrominance: [UInt8] = [
        0, 1, 2, 3, 17, 4, 5, 33, 49, 6, 18, 65, 81, 7, 97, 113,
        19, 34, 50, 129, 8, 20, 66, 145, 161, 177, 193, 9, 35, 51, 82, 240,
        21, 98, 114, 209, 10, 22, 36, 52, 225, 37, 241, 23, 24, 25, 26, 38,
        39, 40, 41, 42, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72,
        73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104,
        105, 106, 115, 116, 117, 118, 119, 120, 121, 122, 130, 131, 132, 133, 134, 135,
        136, 137, 138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165,
        166, 167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195,
        196, 197, 198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218,
        226, 227, 228, 229, 230, 231, 232, 233, 234, 242, 243, 244, 245, 246, 247, 248,
        249, 250,
    ]

    /// The four tables, in the order DC luminance, AC luminance, DC chrominance, AC chrominance.
    static let tables: [JPEGHuffmanTable] = [
        makeTable(bitsDcLuminance, valDcLuminance), makeTable(bitsAcLuminance, valAcLuminance),
        makeTable(bitsDcChrominance, valDcChrominance), makeTable(bitsAcChrominance, valAcChrominance),
    ]

    /// Their derived tables, built by the computation a table read from a DHT marker goes through.
    ///
    /// The standard tables are valid, so the computation does not throw; a table it rejected would be nil, and
    /// a decode would then compute and reject it itself.
    static let derivedTables: [JPEGDerivedHuffmanTable?] = {
        var derived: [JPEGDerivedHuffmanTable?] = []
        for (index, table) in tables.enumerated() {
            derived.append(try? JPEGDecompressor.deriveTable(table, isDC: index % 2 == 0, lossless: false))
        }
        return derived
    }()

    static func makeTable(_ bits: [UInt8], _ values: [UInt8]) -> JPEGHuffmanTable {
        var table = JPEGHuffmanTable()
        for (index, count) in bits.enumerated() {
            table.bits[index] = count
        }
        for (index, value) in values.enumerated() {
            table.values[index] = value
        }
        return table
    }

    /// The derived table of the standard DC or AC table with exactly the counts and symbols given, if there is one.
    static func derivedTable(
        matchingBits bits: Span<UInt8>,
        values: Span<UInt8>,
        isDC: Bool
    ) -> JPEGDerivedHuffmanTable? {
        let luminance = isDC ? 0 : 1
        if tables[luminance].hasBytes(bits, values) {
            return derivedTables[luminance]
        }
        if tables[luminance + 2].hasBytes(bits, values) {
            return derivedTables[luminance + 2]
        }
        return nil
    }
}

extension JPEGHuffmanTable {
    /// Whether the 17 code length counts and all 256 symbols given equal this table's.
    func hasBytes(_ otherBits: Span<UInt8>, _ otherValues: Span<UInt8>) -> Bool {
        precondition(otherBits.count >= 17 && otherValues.count >= 256)
        let ownBits = bits.span
        let ownValues = values.span
        var difference =
            ownBits.bytes.load(fromByteOffset: 0, as: SIMD16<UInt8>.self)
            ^ otherBits.bytes.load(fromByteOffset: 0, as: SIMD16<UInt8>.self)
        var offset = 0
        while offset < 256 {
            difference |=
                ownValues.bytes.load(fromByteOffset: offset, as: SIMD16<UInt8>.self)
                ^ otherValues.bytes.load(fromByteOffset: offset, as: SIMD16<UInt8>.self)
            offset &+= 16
        }
        return difference == .zero && ownBits[16] == otherBits[16]
    }
}
