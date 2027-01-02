#include <metal_stdlib>

struct Placed {
    packed_float4 position;
    uint out;
};

struct Corner {
    packed_float2 position;
    float which;
};

constant metal::array<float, 4> known = metal::array<float, 4>{1.0f, 2.0f, 3.0f, 4.0f};

static int divide(int a, int b) {
    const int by = metal::select(b, int(1), b == int(0) || b == int(-1));
    const int result = metal::select(int(a / by), int(uint(0) - uint(a)), b == int(-1));
    return metal::select(result, int(0), b == int(0));
}

static int remainder(int a, int b) {
    return int(a % metal::select(b, int(1), b == int(0) || b == int(-1)));
}

static uint divide(uint a, uint b) {
    return metal::select(uint(a / metal::max(b, uint(1))), uint(0), b == uint(0));
}

static uint remainder(uint a, uint b) {
    return uint(a % metal::max(b, uint(1)));
}

static int3 divide(int3 a, int3 b) {
    const int3 by = metal::select(b, int3(1), b == int3(0) || b == int3(-1));
    const int3 result = metal::select(int3(a / by), int3(uint3(0) - uint3(a)), b == int3(-1));
    return metal::select(result, int3(0), b == int3(0));
}

static int3 remainder(int3 a, int3 b) {
    return int3(a % metal::select(b, int3(1), b == int3(0) || b == int3(-1)));
}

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

static Placed place(Corner corner) {
    return Placed{join(float2(corner.position), float2(0.0f, 1.0f)), uint(corner.which)};
}

static float2 halves(uint x) {
    return float2(float(x & 65535u), float(uint(x >> uint(16ul))));
}

static float2 bits(int x) {
    return halves(uint(x));
}

static float4 two(float2 a, float2 b) {
    return join(a, b);
}

static float4 value(uint k) {
    const uint t1 = k - k;
    const int t2 = int(t1);
    const int t3 = int(uint(2147483647) + uint(t2));
    const int t5 = int(uint(int(uint(0) - uint(t3))) - uint(1));
    if (k == 0u) {
        const float2 t9 = bits(int(uint(t3) + uint(1)));
        return two(t9, bits(int(uint(t5) - uint(1))));
    }
    if (k == 1u) {
        const float2 t17 = bits(int(uint(t3) * uint(2)));
        return two(t17, halves(t1 - 1u));
    }
    if (k == 2u) {
        const float2 t25 = bits(divide(t3, t2));
        return two(t25, bits(remainder(t3, t2)));
    }
    if (k == 3u) {
        const float2 t34 = bits(divide(t5, int(uint(t2) - uint(1))));
        return two(t34, bits(remainder(t5, int(uint(t2) - uint(1)))));
    }
    if (k == 4u) {
        const float2 t43 = halves(divide(k, t1));
        return two(t43, halves(remainder(k, t1)));
    }
    if (k == 5u) {
        metal::array<float, 4> changed = metal::array<float, 4>{1.0f, 2.0f, 3.0f, 4.0f};
        changed[metal::min(ulong(k + 50u), 3ul)] = 9.0f;
        const float4 t67 = float4(known[metal::min(ulong(k + 100u), 3ul)], changed[3], float3(5.0f, 6.0f, 7.0f)[metal::min(ulong(k + 70u), 2ul)], changed[0]);
        return t67;
    }
    if (k == 6u) {
        const int3 t71 = int3(t5, 10, 7);
        const int3 t72 = int3((-1), t2, 2);
        const int3 t73 = divide(t71, t72);
        const int3 t74 = remainder(t71, t72);
        const int t85 = int(uint(int(uint(t74[0]) * uint(100))) + uint(int(uint(t74[1]) * uint(10))));
        return float4(float(t73[0]), float(t73[1]), float(t73[2]), float(int(uint(t85) + uint(t74[2]))));
    }
    if (k == 7u) {
        const float2 t95 = halves(uint(uint(1u) << (uint(t1 + 33u) & 31)));
        return two(t95, bits(int(t5 >> (uint(t1 + 31u) & 31))));
    }
    if (k == 8u) {
        const float2 t106 = halves(uint(uchar(k * 100u)));
        return two(t106, halves(uint(ushort(t3))));
    }
    if (k == 9u) {
        float rounds = 0.0f;
        ulong result = 0ul;
        if (k < t1) {
            result = ulong(t1 - k);
        }
        const ulong t126 = result;
        ulong i = 0ul;
        while (true) {
            const ulong t130 = i;
            if (t130 < t126) {
                i = t130 + 1ul;
                rounds = rounds + 1.0f;
                continue;
            }
            break;
        }
        const uint t142 = (t1 + 8u) - 1u;
        ulong result_2 = 0ul;
        if (k > t142) {
        } else {
            ulong result_3 = 0ul;
            if (k < t142) {
                result_3 = ulong(t142 - k);
            }
            result_2 = result_3 + 1ul;
        }
        const ulong t162 = result_2;
        ulong i_2 = 0ul;
        while (true) {
            const ulong t166 = i_2;
            if (t166 < t162) {
                i_2 = t166 + 1ul;
                rounds = rounds + 10.0f;
                continue;
            }
            break;
        }
        return float4(rounds, 0.0f, 0.0f, 0.0f);
    }
    return float4((-1.0f));
}

// What the graphics card starts.

struct Corner_2 {
    float2 position [[attribute(0)]];
    float which [[attribute(1)]];
};

struct Between {
    float4 position [[position]];
    uint k [[flat]];
};

vertex Between vertex_main(Corner_2 in [[stage_in]]) {
    const Placed placed = place(Corner{in.position, in.which});
    Between out;
    out.position = placed.position;
    out.k = placed.out;
    return out;
}

fragment float4 fragment_main(Between in [[stage_in]]) {
    return value(in.k);
}
