// ---- surface ----

#include <metal_stdlib>

struct anonymous {
    packed_float2 half_;
    int number;
};

struct Surface {
    packed_float3 position;
    anonymous inside;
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
    if (out.inside.number == 0) {
        return color(float3(out.position));
    }
    return color(float3(out.light, metal::cos(float2(out.inside.half_))[0], 0.0f));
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
    out.inside_half = placed.out.inside.half_;
    out.inside_number = placed.out.inside.number;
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

constant metal::array<packed_float2, 3> known = metal::array<packed_float2, 3>{float2((-1.0f), (-1.0f)), float2(3.0f, (-1.0f)), float2((-1.0f), 3.0f)};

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
    const float4 t5 = join(known[metal::min(ulong(info.vertex_), 2ul)], float2(0.0f, 1.0f));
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
