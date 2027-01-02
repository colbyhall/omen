// ---- surface ----

#include <metal_stdlib>

struct anonymous {
    packed_float2 half_;
    int number;
};

struct Surface {
    packed_float3 position;
    anonymous inside_;
    float light;
};

struct Placed {
    packed_float4 position;
    Surface out;
};

struct Corner {
    packed_float2 constant_;
    int float3_;
    packed_uint4 own_INT_MAX_;
    float t5_;
};

struct VertexInfo {
    uint vertex_;
    uint instance;
};

static float4 join(float2 a, float2 b) {
    float4 result;
    ulong i = 0ul;
    while (true) {
        const ulong t8 = i;
        if (t8 < 2ul) {
            i = t8 + 1ul;
            result[metal::min(t8, 3ul)] = a[metal::min(t8, 1ul)];
            continue;
        }
        break;
    }
    ulong i_2 = 0ul;
    while (true) {
        const ulong t21 = i_2;
        if (t21 < 2ul) {
            i_2 = t21 + 1ul;
            result[metal::min(2ul + t21, 3ul)] = b[metal::min(t21, 1ul)];
            continue;
        }
        break;
    }
    return result;
}

static Placed place(Corner vertex_, VertexInfo info) {
    const float t8 = float(info.vertex_) + (float(info.instance) * vertex_.t5_);
    const float4 t11 = join(float2(vertex_.constant_), float2(0.0f, t8));
    const Surface t20 = Surface{float3(t8, 1.0f, 2.0f), anonymous{float2(vertex_.constant_).yx, vertex_.float3_}, metal::sin(t8)};
    return Placed{t11, t20};
}

static float4 join_2(float3 a) {
    float4 result;
    ulong i = 0ul;
    while (true) {
        const ulong t7 = i;
        if (t7 < 3ul) {
            i = t7 + 1ul;
            result[metal::min(t7, 3ul)] = a[metal::min(t7, 2ul)];
            continue;
        }
        break;
    }
    result[3] = 1.0f;
    return result;
}

static float4 color(float3 rgb) {
    return join_2(rgb);
}

static float4 shade(Surface out) {
    if (out.inside_.number == 0) {
        return color(float3(out.position));
    }
    return color(float3(out.light, metal::cos(float2(out.inside_.half_))[0], 0.0f));
}

// What the graphics card starts.

struct Corner_2 {
    float2 constant_ [[attribute(0)]];
    int float3_ [[attribute(1)]];
    uint4 own_INT_MAX_ [[attribute(2)]];
    float t5_ [[attribute(3)]];
};

struct Between {
    float4 position [[position]];
    float3 position_2;
    float2 inside_half;
    int inside_number [[flat]];
    float light;
};

vertex Between vertex_main(Corner_2 in [[stage_in]], uint vertex_id [[vertex_id]], uint instance_id [[instance_id]]) {
    const Placed placed = place(Corner{in.constant_, in.float3_, in.own_INT_MAX_, in.t5_}, VertexInfo{vertex_id, instance_id});
    Between out;
    out.position = placed.position;
    out.position_2 = placed.out.position;
    out.inside_half = placed.out.inside_.half_;
    out.inside_number = placed.out.inside_.number;
    out.light = placed.out.light;
    return out;
}

fragment float4 fragment_main(Between in [[stage_in]]) {
    return shade(Surface{in.position_2, anonymous{in.inside_half, in.inside_number}, in.light});
}

// ---- everything ----

#include <metal_stdlib>

struct Placed {
    packed_float4 position;
};

struct VertexInfo {
    uint vertex_;
    uint instance;
};

constant metal::array<packed_float2, 3> known = metal::array<packed_float2, 3>{packed_float2((-1.0f), (-1.0f)), packed_float2(3.0f, (-1.0f)), packed_float2((-1.0f), 3.0f)};

static float4 join(float2 a, float2 b) {
    float4 result;
    ulong i = 0ul;
    while (true) {
        const ulong t8 = i;
        if (t8 < 2ul) {
            i = t8 + 1ul;
            result[metal::min(t8, 3ul)] = a[metal::min(t8, 1ul)];
            continue;
        }
        break;
    }
    ulong i_2 = 0ul;
    while (true) {
        const ulong t21 = i_2;
        if (t21 < 2ul) {
            i_2 = t21 + 1ul;
            result[metal::min(2ul + t21, 3ul)] = b[metal::min(t21, 1ul)];
            continue;
        }
        break;
    }
    return result;
}

static Placed cover(VertexInfo info) {
    const float4 t5 = join(float2(known[metal::min(ulong(info.vertex_), 2ul)]), float2(0.0f, 1.0f));
    return Placed{t5};
}

static float4 join_2(float3 a) {
    float4 result;
    ulong i = 0ul;
    while (true) {
        const ulong t7 = i;
        if (t7 < 3ul) {
            i = t7 + 1ul;
            result[metal::min(t7, 3ul)] = a[metal::min(t7, 2ul)];
            continue;
        }
        break;
    }
    result[3] = 1.0f;
    return result;
}

static float4 color(float3 rgb) {
    return join_2(rgb);
}

static float4 white() {
    return color(float3(1.0f, 1.0f, 1.0f));
}

// What the graphics card starts.

struct Between {
    float4 position [[position]];
};

vertex Between vertex_main(uint vertex_id [[vertex_id]], uint instance_id [[instance_id]]) {
    const Placed placed = cover(VertexInfo{vertex_id, instance_id});
    Between out;
    out.position = placed.position;
    return out;
}

fragment float4 fragment_main() {
    return white();
}

// ---- names ----

#include <metal_stdlib>

struct Placed {
    packed_float4 position;
    packed_float3 out;
};

struct VertexInfo {
    uint vertex_;
    uint instance;
};

// An index that stays in its list.
static ulong inside(ulong index, ulong length) {
    return metal::min(index, metal::max(length, 1ul) - 1ul);
}

static float4 load_pixel(metal::texture2d<float> from, uint2 at, uint level) {
    const uint used = metal::min(level, from.get_num_mip_levels() - 1u);
    return from.read(metal::min(at, uint2(from.get_width(used), from.get_height(used)) - 1u), used);
}

static Placed put(VertexInfo info, constant packed_float4 &in, device const packed_float4 *out, ulong out_length, constant float &lengths) {
    const float4 t8 = float4(out[inside(ulong(info.vertex_), out_length)]) + float4(in);
    return Placed{t8, float3(lengths)};
}

static float4 join_2(float3 a) {
    float4 result;
    ulong i = 0ul;
    while (true) {
        const ulong t7 = i;
        if (t7 < 3ul) {
            i = t7 + 1ul;
            result[metal::min(t7, 3ul)] = a[metal::min(t7, 2ul)];
            continue;
        }
        break;
    }
    result[3] = 1.0f;
    return result;
}

static float4 color_2(float3 rgb) {
    return join_2(rgb);
}

static float4 paint(float3 from, constant packed_float4 &in, device const packed_float4 *out, ulong out_length, device const float *placed, ulong placed_length, constant float &lengths, metal::texture2d<float> vertex_id, device const float *join, ulong join_length, constant packed_float4 &color, device const float *color_length, ulong color_length_length) {
    const float4 t9 = float4(out[inside(1ul, out_length)]) * float4(placed[inside(0ul, placed_length)]);
    const float4 t16 = load_pixel(vertex_id, uint2(0u, 0u), 0u);
    const float4 t21 = (((float4(in) + t9) + float4(lengths)) + t16) + float4(join[inside(2ul, join_length)]);
    return ((t21 + color_2(from)) + float4(color)) + float4(color_length[inside(0ul, color_length_length)]);
}

// What the graphics card starts.

struct Between {
    float4 position [[position]];
    float3 from;
};

struct Lengths {
    uint out_2;
    uint placed_2;
    uint join;
    uint color_length;
};

vertex Between vertex_main(uint vertex_id [[vertex_id]], uint instance_id [[instance_id]], constant Lengths &lengths [[buffer(3)]], constant packed_float4 &in_2 [[buffer(0)]], device const packed_float4 *out_2 [[buffer(4)]], constant float &lengths_2 [[buffer(1)]]) {
    const Placed placed = put(VertexInfo{vertex_id, instance_id}, in_2, out_2, lengths.out_2, lengths_2);
    Between out;
    out.position = placed.position;
    out.from = placed.out;
    return out;
}

fragment float4 fragment_main(Between in [[stage_in]], constant Lengths &lengths [[buffer(3)]], constant packed_float4 &in_2 [[buffer(0)]], device const packed_float4 *out_2 [[buffer(4)]], device const float *placed_2 [[buffer(5)]], constant float &lengths_2 [[buffer(1)]], metal::texture2d<float> vertex_id_2 [[texture(0)]], device const float *join [[buffer(6)]], constant packed_float4 &color [[buffer(2)]], device const float *color_length [[buffer(7)]]) {
    return paint(in.from, in_2, out_2, lengths.out_2, placed_2, lengths.placed_2, lengths_2, vertex_id_2, join, lengths.join, color, color_length, lengths.color_length);
}
