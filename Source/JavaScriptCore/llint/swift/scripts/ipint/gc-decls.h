/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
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

SwiftIPIntPair ipint_extern_struct_new(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_struct_new_default(SwiftIPIntPtr instance, uint32_t type);
SwiftIPIntPair ipint_extern_struct_get(SwiftIPIntPtr instance, uint64_t object, uint32_t field, SwiftIPIntPtr result);
SwiftIPIntPair ipint_extern_struct_get_s(SwiftIPIntPtr instance, uint64_t object, uint32_t field, SwiftIPIntPtr result);
SwiftIPIntPair ipint_extern_struct_set(SwiftIPIntPtr instance, uint64_t object, uint32_t field, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_array_new(SwiftIPIntPtr instance, uint32_t type, uint32_t size, SwiftIPIntPtr defaultValue);
SwiftIPIntPair ipint_extern_array_new_default(SwiftIPIntPtr instance, uint32_t type, uint32_t size);
SwiftIPIntPair ipint_extern_array_new_fixed(SwiftIPIntPtr instance, uint32_t type, uint32_t size, SwiftIPIntPtr args);
SwiftIPIntPair ipint_extern_array_new_data(SwiftIPIntPtr instance, SwiftIPIntPtr md, uint32_t offset, uint32_t size);
SwiftIPIntPair ipint_extern_array_new_elem(SwiftIPIntPtr instance, SwiftIPIntPtr md, uint32_t offset, uint32_t size);
SwiftIPIntPair ipint_extern_array_get(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_array_get_s(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_array_set(SwiftIPIntPtr instance, uint32_t type, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_array_fill(SwiftIPIntPtr instance, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_array_copy(SwiftIPIntPtr instance, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_array_init_data(SwiftIPIntPtr instance, uint32_t dataIndex, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_array_init_elem(SwiftIPIntPtr instance, uint32_t elemIndex, SwiftIPIntPtr sp);
SwiftIPIntPair ipint_extern_any_convert_extern(SwiftIPIntPtr instance, uint64_t value);
SwiftIPIntPair ipint_extern_ref_test(SwiftIPIntPtr instance, int32_t heapType, _Bool allowNull, uint64_t value);
SwiftIPIntPair ipint_extern_ref_cast(SwiftIPIntPtr instance, int32_t heapType, _Bool allowNull, uint64_t value);
