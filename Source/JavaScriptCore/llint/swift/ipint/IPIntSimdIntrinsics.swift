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

// Pure value-level SIMD vector operations and AArch64 NEON / LLVM intrinsic wrappers for SwiftIPInt.
// Compiled into SwiftIPIntViews so SwiftIPInt compiles without -enable-experimental-feature BuiltinModule.
// Only value-level vector operations taking/returning Swift SIMD* types are exposed here; no pointer,
// memory, or register builtins appear in this file.

import Builtin

public enum IPIntSimd {
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec16xInt8) -> SIMD16<UInt8> {
    var r = SIMD16<UInt8>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec8xInt16) -> SIMD8<UInt16> {
    var r = SIMD8<UInt16>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec4xInt32) -> SIMD4<UInt32> {
    var r = SIMD4<UInt32>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec2xInt64) -> SIMD2<UInt64> {
    var r = SIMD2<UInt64>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec4xFPIEEE32) -> SIMD4<Float> {
    var r = SIMD4<Float>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec2xFPIEEE64) -> SIMD2<Double> {
    var r = SIMD2<Double>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec8xInt8) -> SIMD8<UInt8> {
    var r = SIMD8<UInt8>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec4xInt16) -> SIMD4<UInt16> {
    var r = SIMD4<UInt16>(); r._storage._value = v; return r
  }
  @_alwaysEmitIntoClient @inline(always) internal static func wrap(_ v: Builtin.Vec2xInt32) -> SIMD2<UInt32> {
    var r = SIMD2<UInt32>(); r._storage._value = v; return r
  }

  // MARK: - Integer comparisons (returning all-ones / all-zeros lane masks)

  @_alwaysEmitIntoClient @inline(always) public static func cmpEq(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((a .== b)._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpNe(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((a .!= b)._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSlt(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((bitCast(a, to: SIMD16<Int8>.self) .< bitCast(b, to: SIMD16<Int8>.self))._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUlt(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((a .< b)._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSgt(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((bitCast(a, to: SIMD16<Int8>.self) .> bitCast(b, to: SIMD16<Int8>.self))._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUgt(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((a .> b)._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSle(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((bitCast(a, to: SIMD16<Int8>.self) .<= bitCast(b, to: SIMD16<Int8>.self))._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUle(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((a .<= b)._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSge(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((bitCast(a, to: SIMD16<Int8>.self) .>= bitCast(b, to: SIMD16<Int8>.self))._storage, to: SIMD16<UInt8>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUge(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    bitCast((a .>= b)._storage, to: SIMD16<UInt8>.self)
  }

  @_alwaysEmitIntoClient @inline(always) public static func cmpEq(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((a .== b)._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpNe(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((a .!= b)._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSlt(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((bitCast(a, to: SIMD8<Int16>.self) .< bitCast(b, to: SIMD8<Int16>.self))._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUlt(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((a .< b)._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSgt(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((bitCast(a, to: SIMD8<Int16>.self) .> bitCast(b, to: SIMD8<Int16>.self))._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUgt(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((a .> b)._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSle(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((bitCast(a, to: SIMD8<Int16>.self) .<= bitCast(b, to: SIMD8<Int16>.self))._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUle(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((a .<= b)._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSge(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((bitCast(a, to: SIMD8<Int16>.self) .>= bitCast(b, to: SIMD8<Int16>.self))._storage, to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUge(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    bitCast((a .>= b)._storage, to: SIMD8<UInt16>.self)
  }

  @_alwaysEmitIntoClient @inline(always) public static func cmpEq(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((a .== b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpNe(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((a .!= b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSlt(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((bitCast(a, to: SIMD4<Int32>.self) .< bitCast(b, to: SIMD4<Int32>.self))._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUlt(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((a .< b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSgt(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((bitCast(a, to: SIMD4<Int32>.self) .> bitCast(b, to: SIMD4<Int32>.self))._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUgt(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((a .> b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSle(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((bitCast(a, to: SIMD4<Int32>.self) .<= bitCast(b, to: SIMD4<Int32>.self))._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUle(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((a .<= b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSge(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((bitCast(a, to: SIMD4<Int32>.self) .>= bitCast(b, to: SIMD4<Int32>.self))._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpUge(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    bitCast((a .>= b)._storage, to: SIMD4<UInt32>.self)
  }

  @_alwaysEmitIntoClient @inline(always) public static func cmpEq(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    bitCast((a .== b)._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpNe(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    bitCast((a .!= b)._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSlt(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    bitCast((bitCast(a, to: SIMD2<Int64>.self) .< bitCast(b, to: SIMD2<Int64>.self))._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSgt(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    bitCast((bitCast(a, to: SIMD2<Int64>.self) .> bitCast(b, to: SIMD2<Int64>.self))._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSle(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    bitCast((bitCast(a, to: SIMD2<Int64>.self) .<= bitCast(b, to: SIMD2<Int64>.self))._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func cmpSge(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    bitCast((bitCast(a, to: SIMD2<Int64>.self) .>= bitCast(b, to: SIMD2<Int64>.self))._storage, to: SIMD2<UInt64>.self)
  }

  // MARK: - Floating-point comparisons (returning all-ones / all-zeros lane masks)

  @_alwaysEmitIntoClient @inline(always) public static func fcmpOeq(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<UInt32> {
    bitCast((a .== b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpUne(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<UInt32> {
    bitCast((a .!= b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOlt(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<UInt32> {
    bitCast((a .< b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOgt(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<UInt32> {
    bitCast((a .> b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOle(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<UInt32> {
    bitCast((a .<= b)._storage, to: SIMD4<UInt32>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOge(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<UInt32> {
    bitCast((a .>= b)._storage, to: SIMD4<UInt32>.self)
  }

  @_alwaysEmitIntoClient @inline(always) public static func fcmpOeq(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<UInt64> {
    bitCast((a .== b)._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpUne(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<UInt64> {
    bitCast((a .!= b)._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOlt(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<UInt64> {
    bitCast((a .< b)._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOgt(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<UInt64> {
    bitCast((a .> b)._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOle(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<UInt64> {
    bitCast((a .<= b)._storage, to: SIMD2<UInt64>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fcmpOge(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<UInt64> {
    bitCast((a .>= b)._storage, to: SIMD2<UInt64>.self)
  }

  // MARK: - Integer unary / binary / bitwise / shifts

  @_alwaysEmitIntoClient @inline(always) public static func abs(_ a: SIMD16<UInt8>) -> SIMD16<UInt8> {
    let z: Builtin.Int1 = Builtin.zeroInitializer()
    return wrap(Builtin.int_abs_Vec16xInt8(a._storage._value, z))
  }
  @_alwaysEmitIntoClient @inline(always) public static func abs(_ a: SIMD8<UInt16>) -> SIMD8<UInt16> {
    let z: Builtin.Int1 = Builtin.zeroInitializer()
    return wrap(Builtin.int_abs_Vec8xInt16(a._storage._value, z))
  }
  @_alwaysEmitIntoClient @inline(always) public static func abs(_ a: SIMD4<UInt32>) -> SIMD4<UInt32> {
    let z: Builtin.Int1 = Builtin.zeroInitializer()
    return wrap(Builtin.int_abs_Vec4xInt32(a._storage._value, z))
  }
  @_alwaysEmitIntoClient @inline(always) public static func abs(_ a: SIMD2<UInt64>) -> SIMD2<UInt64> {
    let z: Builtin.Int1 = Builtin.zeroInitializer()
    return wrap(Builtin.int_abs_Vec2xInt64(a._storage._value, z))
  }

  @_alwaysEmitIntoClient @inline(always) public static func neg(_ a: SIMD16<UInt8>) -> SIMD16<UInt8> {
    SIMD16<UInt8>.zero &- a
  }
  @_alwaysEmitIntoClient @inline(always) public static func neg(_ a: SIMD8<UInt16>) -> SIMD8<UInt16> {
    SIMD8<UInt16>.zero &- a
  }
  @_alwaysEmitIntoClient @inline(always) public static func neg(_ a: SIMD4<UInt32>) -> SIMD4<UInt32> {
    SIMD4<UInt32>.zero &- a
  }
  @_alwaysEmitIntoClient @inline(always) public static func neg(_ a: SIMD2<UInt64>) -> SIMD2<UInt64> {
    SIMD2<UInt64>.zero &- a
  }

  @_alwaysEmitIntoClient @inline(always) public static func add(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    a &+ b
  }
  @_alwaysEmitIntoClient @inline(always) public static func add(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    a &+ b
  }
  @_alwaysEmitIntoClient @inline(always) public static func add(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    a &+ b
  }
  @_alwaysEmitIntoClient @inline(always) public static func add(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    a &+ b
  }

  @_alwaysEmitIntoClient @inline(always) public static func sub(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    a &- b
  }
  @_alwaysEmitIntoClient @inline(always) public static func sub(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    a &- b
  }
  @_alwaysEmitIntoClient @inline(always) public static func sub(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    a &- b
  }
  @_alwaysEmitIntoClient @inline(always) public static func sub(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    a &- b
  }

  @_alwaysEmitIntoClient @inline(always) public static func mul(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    a &* b
  }
  @_alwaysEmitIntoClient @inline(always) public static func mul(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    a &* b
  }
  @_alwaysEmitIntoClient @inline(always) public static func mul(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    a &* b
  }
  @_alwaysEmitIntoClient @inline(always) public static func mul(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    a &* b
  }

  @_alwaysEmitIntoClient @inline(always) public static func and(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.and_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func or(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.or_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func xor(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.xor_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func and(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    wrap(Builtin.and_Vec2xInt64(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func or(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    wrap(Builtin.or_Vec2xInt64(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func xor(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    wrap(Builtin.xor_Vec2xInt64(a._storage._value, b._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func shl(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    a &<< b
  }
  @_alwaysEmitIntoClient @inline(always) public static func shl(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    a &<< b
  }
  @_alwaysEmitIntoClient @inline(always) public static func shl(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    a &<< b
  }
  @_alwaysEmitIntoClient @inline(always) public static func shl(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    a &<< b
  }

  @_alwaysEmitIntoClient @inline(always) public static func ashr(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.ashr_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func ashr(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.ashr_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func ashr(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.ashr_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func ashr(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    wrap(Builtin.ashr_Vec2xInt64(a._storage._value, b._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func lshr(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.lshr_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func lshr(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.lshr_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func lshr(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.lshr_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func lshr(_ a: SIMD2<UInt64>, _ b: SIMD2<UInt64>) -> SIMD2<UInt64> {
    wrap(Builtin.lshr_Vec2xInt64(a._storage._value, b._storage._value))
  }

  // MARK: - Saturating arithmetic, min / max, popcnt, rounding average, table lookup, reductions

  @_alwaysEmitIntoClient @inline(always) public static func saddSat(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_sadd_sat_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uaddSat(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_uadd_sat_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func ssubSat(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_ssub_sat_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func usubSat(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_usub_sat_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func saddSat(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_sadd_sat_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uaddSat(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_uadd_sat_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func ssubSat(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_ssub_sat_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func usubSat(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_usub_sat_Vec8xInt16(a._storage._value, b._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func smin(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_smin_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func umin(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_umin_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func smax(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_smax_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func umax(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_umax_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func smin(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_smin_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func umin(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_umin_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func smax(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_smax_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func umax(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_umax_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func smin(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.int_smin_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func umin(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.int_umin_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func smax(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.int_smax_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func umax(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.int_umax_Vec4xInt32(a._storage._value, b._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func ctpop(_ a: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_ctpop_Vec16xInt8(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func urhadd(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_aarch64_neon_urhadd_Vec16xInt8(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func urhadd(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_aarch64_neon_urhadd_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sqrdmulh(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_aarch64_neon_sqrdmulh_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func tbl1(_ a: SIMD16<UInt8>, _ idx: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_aarch64_neon_tbl1_Vec16xInt8(a._storage._value, idx._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func tbl2(_ a: SIMD16<UInt8>, _ b: SIMD16<UInt8>, _ idx: SIMD16<UInt8>) -> SIMD16<UInt8> {
    wrap(Builtin.int_aarch64_neon_tbl2_Vec16xInt8(a._storage._value, b._storage._value, idx._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func uminv(_ a: SIMD16<UInt8>) -> UInt32 {
    UInt32(Builtin.int_aarch64_neon_uminv_Int32_Vec16xInt8(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uminv(_ a: SIMD8<UInt16>) -> UInt32 {
    UInt32(Builtin.int_aarch64_neon_uminv_Int32_Vec8xInt16(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uminv(_ a: SIMD4<UInt32>) -> UInt32 {
    UInt32(Builtin.int_aarch64_neon_uminv_Int32_Vec4xInt32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uaddv(_ a: SIMD8<UInt8>) -> UInt32 {
    UInt32(Builtin.int_aarch64_neon_uaddv_Int32_Vec8xInt8(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uaddv(_ a: SIMD8<UInt16>) -> UInt32 {
    UInt32(Builtin.int_aarch64_neon_uaddv_Int32_Vec8xInt16(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uaddv(_ a: SIMD4<UInt32>) -> UInt32 {
    UInt32(Builtin.int_aarch64_neon_uaddv_Int32_Vec4xInt32(a._storage._value))
  }

  // MARK: - Narrowing, widening, pairwise add, dot products

  @_alwaysEmitIntoClient @inline(always) public static func sqxtn(_ a: SIMD8<UInt16>) -> SIMD8<UInt8> {
    wrap(Builtin.int_aarch64_neon_sqxtn_Vec8xInt8(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sqxtun(_ a: SIMD8<UInt16>) -> SIMD8<UInt8> {
    wrap(Builtin.int_aarch64_neon_sqxtun_Vec8xInt8(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sqxtn(_ a: SIMD4<UInt32>) -> SIMD4<UInt16> {
    wrap(Builtin.int_aarch64_neon_sqxtn_Vec4xInt16(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sqxtun(_ a: SIMD4<UInt32>) -> SIMD4<UInt16> {
    wrap(Builtin.int_aarch64_neon_sqxtun_Vec4xInt16(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sqxtn(_ a: SIMD2<UInt64>) -> SIMD2<UInt32> {
    wrap(Builtin.int_aarch64_neon_sqxtn_Vec2xInt32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uqxtn(_ a: SIMD2<UInt64>) -> SIMD2<UInt32> {
    wrap(Builtin.int_aarch64_neon_uqxtn_Vec2xInt32(a._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func sext(_ a: SIMD8<UInt8>) -> SIMD8<UInt16> {
    bitCast(SIMD8<Int16>(truncatingIfNeeded: bitCast(a, to: SIMD8<Int8>.self)), to: SIMD8<UInt16>.self)
  }
  @_alwaysEmitIntoClient @inline(always) public static func zext(_ a: SIMD8<UInt8>) -> SIMD8<UInt16> {
    SIMD8<UInt16>(truncatingIfNeeded: a)
  }
  @_alwaysEmitIntoClient @inline(always) public static func sext(_ a: SIMD4<UInt16>) -> SIMD4<UInt32> {
    wrap(Builtin.sext_Vec4xInt16_Vec4xInt32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func zext(_ a: SIMD4<UInt16>) -> SIMD4<UInt32> {
    wrap(Builtin.zext_Vec4xInt16_Vec4xInt32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sext(_ a: SIMD2<UInt32>) -> SIMD2<UInt64> {
    wrap(Builtin.sext_Vec2xInt32_Vec2xInt64(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func zext(_ a: SIMD2<UInt32>) -> SIMD2<UInt64> {
    wrap(Builtin.zext_Vec2xInt32_Vec2xInt64(a._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func saddlp(_ a: SIMD16<UInt8>) -> SIMD8<UInt16> {
    wrap(Builtin.int_aarch64_neon_saddlp_Vec8xInt16_Vec16xInt8(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uaddlp(_ a: SIMD16<UInt8>) -> SIMD8<UInt16> {
    wrap(Builtin.int_aarch64_neon_uaddlp_Vec8xInt16_Vec16xInt8(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func saddlp(_ a: SIMD8<UInt16>) -> SIMD4<UInt32> {
    wrap(Builtin.int_aarch64_neon_saddlp_Vec4xInt32_Vec8xInt16(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uaddlp(_ a: SIMD8<UInt16>) -> SIMD4<UInt32> {
    wrap(Builtin.int_aarch64_neon_uaddlp_Vec4xInt32_Vec8xInt16(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func smull(_ a: SIMD8<UInt8>, _ b: SIMD8<UInt8>) -> SIMD8<UInt16> {
    wrap(Builtin.int_aarch64_neon_smull_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func smull(_ a: SIMD4<UInt16>, _ b: SIMD4<UInt16>) -> SIMD4<UInt32> {
    wrap(Builtin.int_aarch64_neon_smull_Vec4xInt32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func addp(_ a: SIMD8<UInt16>, _ b: SIMD8<UInt16>) -> SIMD8<UInt16> {
    wrap(Builtin.int_aarch64_neon_addp_Vec8xInt16(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func addp(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
    wrap(Builtin.int_aarch64_neon_addp_Vec4xInt32(a._storage._value, b._storage._value))
  }

  // MARK: - Floating-point unary / binary / min / max / FMA

  @_alwaysEmitIntoClient @inline(always) public static func fneg(_ a: SIMD4<Float>) -> SIMD4<Float> {
    -a
  }
  @_alwaysEmitIntoClient @inline(always) public static func fneg(_ a: SIMD2<Double>) -> SIMD2<Double> {
    -a
  }
  @_alwaysEmitIntoClient @inline(always) public static func fabs(_ a: SIMD4<Float>) -> SIMD4<Float> {
    wrap(Builtin.int_fabs_Vec4xFPIEEE32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func fabs(_ a: SIMD2<Double>) -> SIMD2<Double> {
    wrap(Builtin.int_fabs_Vec2xFPIEEE64(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sqrt(_ a: SIMD4<Float>) -> SIMD4<Float> {
    a.squareRoot()
  }
  @_alwaysEmitIntoClient @inline(always) public static func sqrt(_ a: SIMD2<Double>) -> SIMD2<Double> {
    a.squareRoot()
  }
  @_alwaysEmitIntoClient @inline(always) public static func ceil(_ a: SIMD4<Float>) -> SIMD4<Float> {
    a.rounded(.up)
  }
  @_alwaysEmitIntoClient @inline(always) public static func ceil(_ a: SIMD2<Double>) -> SIMD2<Double> {
    a.rounded(.up)
  }
  @_alwaysEmitIntoClient @inline(always) public static func floor(_ a: SIMD4<Float>) -> SIMD4<Float> {
    a.rounded(.down)
  }
  @_alwaysEmitIntoClient @inline(always) public static func floor(_ a: SIMD2<Double>) -> SIMD2<Double> {
    a.rounded(.down)
  }
  @_alwaysEmitIntoClient @inline(always) public static func trunc(_ a: SIMD4<Float>) -> SIMD4<Float> {
    a.rounded(.towardZero)
  }
  @_alwaysEmitIntoClient @inline(always) public static func trunc(_ a: SIMD2<Double>) -> SIMD2<Double> {
    a.rounded(.towardZero)
  }
  @_alwaysEmitIntoClient @inline(always) public static func roundeven(_ a: SIMD4<Float>) -> SIMD4<Float> {
    wrap(Builtin.int_roundeven_Vec4xFPIEEE32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func roundeven(_ a: SIMD2<Double>) -> SIMD2<Double> {
    wrap(Builtin.int_roundeven_Vec2xFPIEEE64(a._storage._value))
  }

  @_alwaysEmitIntoClient @inline(always) public static func fadd(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    a + b
  }
  @_alwaysEmitIntoClient @inline(always) public static func fadd(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
    a + b
  }
  @_alwaysEmitIntoClient @inline(always) public static func fsub(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    a - b
  }
  @_alwaysEmitIntoClient @inline(always) public static func fsub(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
    a - b
  }
  @_alwaysEmitIntoClient @inline(always) public static func fmul(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    a * b
  }
  @_alwaysEmitIntoClient @inline(always) public static func fmul(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
    a * b
  }
  @_alwaysEmitIntoClient @inline(always) public static func fdiv(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    a / b
  }
  @_alwaysEmitIntoClient @inline(always) public static func fdiv(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
    a / b
  }
  @_alwaysEmitIntoClient @inline(always) public static func minimum(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    wrap(Builtin.int_minimum_Vec4xFPIEEE32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func minimum(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
    wrap(Builtin.int_minimum_Vec2xFPIEEE64(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func maximum(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    wrap(Builtin.int_maximum_Vec4xFPIEEE32(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func maximum(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
    wrap(Builtin.int_maximum_Vec2xFPIEEE64(a._storage._value, b._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func fma(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>) -> SIMD4<Float> {
    c.addingProduct(a, b)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fma(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> SIMD2<Double> {
    c.addingProduct(a, b)
  }

  // MARK: - Float <-> Int and f32 <-> f64 conversions

  @_alwaysEmitIntoClient @inline(always) public static func fptrunc(_ a: SIMD2<Double>) -> SIMD2<Float> {
    SIMD2<Float>(a)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fpext(_ a: SIMD2<Float>) -> SIMD2<Double> {
    SIMD2<Double>(a)
  }
  @_alwaysEmitIntoClient @inline(always) public static func fptosiSat(_ a: SIMD4<Float>) -> SIMD4<UInt32> {
    wrap(Builtin.int_fptosi_sat_Vec4xInt32_Vec4xFPIEEE32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func fptouiSat(_ a: SIMD4<Float>) -> SIMD4<UInt32> {
    wrap(Builtin.int_fptoui_sat_Vec4xInt32_Vec4xFPIEEE32(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func fptosiSat(_ a: SIMD2<Double>) -> SIMD2<UInt64> {
    wrap(Builtin.int_fptosi_sat_Vec2xInt64_Vec2xFPIEEE64(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func fptouiSat(_ a: SIMD2<Double>) -> SIMD2<UInt64> {
    wrap(Builtin.int_fptoui_sat_Vec2xInt64_Vec2xFPIEEE64(a._storage._value))
  }
  @_alwaysEmitIntoClient @inline(always) public static func sitofp(_ a: SIMD4<UInt32>) -> SIMD4<Float> {
    SIMD4<Float>(bitCast(a, to: SIMD4<Int32>.self))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uitofp(_ a: SIMD4<UInt32>) -> SIMD4<Float> {
    SIMD4<Float>(a)
  }
  @_alwaysEmitIntoClient @inline(always) public static func sitofp(_ a: SIMD2<UInt64>) -> SIMD2<Double> {
    SIMD2<Double>(bitCast(a, to: SIMD2<Int64>.self))
  }
  @_alwaysEmitIntoClient @inline(always) public static func uitofp(_ a: SIMD2<UInt64>) -> SIMD2<Double> {
    wrap(Builtin.uitofp_Vec2xInt64_Vec2xFPIEEE64(a._storage._value))
  }
}
