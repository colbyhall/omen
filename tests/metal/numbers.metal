#include <metal_stdlib>

struct Placed {
    packed_float4 position;
    uint out;
};

struct Corner {
    packed_float2 position;
    float which;
};

struct Matrix {
    metal::array<packed_float4, 4> columns;
};

struct Inner {
    packed_float3 at;
    int count;
};

struct Outer {
    Inner first;
    metal::array<packed_float2, 3> list;
    bool flag;
    Inner second;
};

constant metal::array<packed_float3, 3> known = metal::array<packed_float3, 3>{packed_float3(1.0f, 2.0f, 3.0f), packed_float3(4.0f, 5.0f, 6.0f), packed_float3(7.0f, 8.0f, 9.0f)};
constant metal::array<float, 5> known_2 = metal::array<float, 5>{1.5f, (-2.0f), 3.25f, 10000000000.0f, 0.1f};

static uint remainder(uint a, uint b) {
    return uint(a % metal::max(b, uint(1)));
}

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

static long divide(long a, long b) {
    const long by = metal::select(b, long(1), b == long(0) || b == long(-1));
    const long result = metal::select(long(a / by), long(ulong(0) - ulong(a)), b == long(-1));
    return metal::select(result, long(0), b == long(0));
}

static ulong remainder(ulong a, ulong b) {
    return ulong(a % metal::max(b, ulong(1)));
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

static int3 select(bool3 mask, int3 a, int3 b) {
    int3 result = b;
    ulong i = 0ul;
    while (true) {
        const ulong t9 = i;
        if (t9 < 3ul) {
            i = t9 + 1ul;
            int result_2;
            if (mask[metal::min(t9, 2ul)]) {
                result_2 = a[metal::min(t9, 2ul)];
            } else {
                result_2 = b[metal::min(t9, 2ul)];
            }
            result[metal::min(t9, 2ul)] = result_2;
            continue;
        }
        break;
    }
    return result;
}

static float3 cross(float3 a, float3 b) {
    return (a.yzx * b.zxy) - (a.zxy * b.yzx);
}

static float sum(float3 v) {
    float result = v[0];
    ulong i = 0ul;
    while (true) {
        const ulong t8 = i;
        if (t8 < 2ul) {
            i = t8 + 1ul;
            result = result + v[metal::min(1ul + t8, 2ul)];
            continue;
        }
        break;
    }
    return result;
}

static float dot(float3 a, float3 b) {
    return sum(a * b);
}

static float4 join_2(float3 a, float b) {
    float4 result;
    ulong i = 0ul;
    while (true) {
        const ulong t8 = i;
        if (t8 < 3ul) {
            i = t8 + 1ul;
            result[metal::min(t8, 3ul)] = a[metal::min(t8, 2ul)];
            continue;
        }
        break;
    }
    result[3] = b;
    return result;
}

static float3 select_2(bool3 mask, float3 a, float3 b) {
    float3 result = b;
    ulong i = 0ul;
    while (true) {
        const ulong t9 = i;
        if (t9 < 3ul) {
            i = t9 + 1ul;
            float result_2;
            if (mask[metal::min(t9, 2ul)]) {
                result_2 = a[metal::min(t9, 2ul)];
            } else {
                result_2 = b[metal::min(t9, 2ul)];
            }
            result[metal::min(t9, 2ul)] = result_2;
            continue;
        }
        break;
    }
    return result;
}

static float3 min(float3 a, float3 b) {
    return select_2(a < b, a, b);
}

static float4 join_3(float3 a) {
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

static float2 halves(uint x) {
    return float2(float(x & 65535u), float(uint(x >> uint(16ul))));
}

static float2 bits(int x) {
    return halves(uint(x));
}

static float4 two(float2 a, float2 b) {
    return join(a, b);
}

static float2 pair(int wanted) {
    bool done = false;
    bool again = false;
    float2 found = float2((-1.0f), (-1.0f));
    ulong i = 0ul;
    while (true) {
        const ulong t7 = i;
        if (t7 < 18ul) {
            i = t7 + 1ul;
            const int t13 = int(uint(2) + uint(int(t7)));
            ulong i_2 = 0ul;
            while (true) {
                const ulong t18 = i_2;
                if (t18 < 18ul) {
                    i_2 = t18 + 1ul;
                    const int t24 = int(uint(2) + uint(int(t18)));
                    if (int(uint(t13) * uint(t24)) == wanted) {
                        found = float2(float(t13), float(t24));
                        done = true;
                        break;
                    }
                    if (int(uint(t13) * uint(t24)) > wanted) {
                        again = true;
                        break;
                    }
                    continue;
                }
                break;
            }
            if (done) {
                done = false;
                break;
            }
            if (again) {
                again = false;
                continue;
            }
            continue;
        }
        break;
    }
    return found;
}

static float early(float x) {
    if (x < 1.0f) {
        return 10.0f;
    }
    int i = 0;
    while (true) {
        if (i < 10) {
            bool result;
            if (i == 4) {
                result = x > 2.0f;
            } else {
                result = false;
            }
            if (result) {
                const int t19 = i;
                i = int(uint(i) + uint(2));
                return float(t19) + x;
            }
            if (i == 2) {
                i = int(uint(i) + uint(2));
                continue;
            }
            i = int(uint(i) + uint(2));
            continue;
        }
        break;
    }
    float result_2;
    if (x > 1.5f) {
        result_2 = 20.0f;
    } else {
        float result_3;
        if (x > 1.25f) {
            result_3 = 30.0f;
        } else {
            result_3 = 40.0f;
        }
        result_2 = result_3;
    }
    return result_2;
}

static float labeled(uint n) {
    bool done = false;
    float result;
    do {
        if (remainder(n, 2u) == 0u) {
            result = 1.0f;
            break;
        }
        ulong i = 0ul;
        while (true) {
            const ulong t12 = i;
            if (t12 < 5ul) {
                i = t12 + 1ul;
                if ((t12 * t12) == ulong(n)) {
                    result = 2.0f;
                    done = true;
                    break;
                }
                continue;
            }
            break;
        }
        if (done) {
            done = false;
            break;
        }
        result = 3.0f;
    } while (false);
    return result;
}

static uint gcd(uint first, uint second) {
    uint a = first;
    uint b = second;
    while (true) {
        if (b != 0u) {
            const uint t10 = a;
            const uint t11 = b;
            a = b;
            b = remainder(t10, t11);
            continue;
        }
        break;
    }
    return a;
}

static float sum_2(metal::array<float, 5> v) {
    float result = v[0];
    ulong i = 0ul;
    while (true) {
        const ulong t8 = i;
        if (t8 < 4ul) {
            i = t8 + 1ul;
            result = result + v[metal::min(1ul + t8, 4ul)];
            continue;
        }
        break;
    }
    return result;
}

static float4 one(float x) {
    return float4(x, 0.0f, 0.0f, 0.0f);
}

static Matrix translation(float3 by) {
    Matrix result = Matrix{metal::array<packed_float4, 4>{packed_float4(1.0f, 0.0f, 0.0f, 0.0f), packed_float4(0.0f, 1.0f, 0.0f, 0.0f), packed_float4(0.0f, 0.0f, 1.0f, 0.0f), packed_float4(0.0f, 0.0f, 0.0f, 1.0f)}};
    ulong i = 0ul;
    while (true) {
        const ulong t7 = i;
        if (t7 < 3ul) {
            i = t7 + 1ul;
            result.columns[3][metal::min(t7, 3ul)] = by[metal::min(t7, 2ul)];
            continue;
        }
        break;
    }
    return result;
}

static float4 apply(Matrix self, float4 v) {
    Matrix self_2 = self;
    float4 result = float4(self_2.columns[0]) * float4(v[0]);
    ulong i = 0ul;
    while (true) {
        const ulong t16 = i;
        if (t16 < 3ul) {
            i = t16 + 1ul;
            const ulong t21 = 1ul + t16;
            const float4 t28 = float4(self_2.columns[metal::min(t21, 3ul)]) * float4(v[metal::min(t21, 3ul)]);
            result = result + t28;
            continue;
        }
        break;
    }
    return result;
}

static bool all(bool3 mask) {
    ulong i = 0ul;
    while (true) {
        const ulong t5 = i;
        if (t5 < 3ul) {
            i = t5 + 1ul;
            if (!mask[metal::min(t5, 2ul)]) {
                return false;
            }
            continue;
        }
        break;
    }
    return true;
}

static float thread_(float half_, float uint_) {
    return half_ - uint_;
}

static float length_sq(float3 v) {
    return dot(v, v);
}

static float length(float3 v) {
    return metal::sqrt(length_sq(v));
}

static float3 normalize(float3 v) {
    return v / float3(length(v));
}

static float min_2(float a, float b) {
    float result;
    if (a < b) {
        result = a;
    } else {
        result = b;
    }
    return result;
}

static float max(float a, float b) {
    float result;
    if (a > b) {
        result = a;
    } else {
        result = b;
    }
    return result;
}

static int min_3(int a, int b) {
    int result;
    if (a < b) {
        result = a;
    } else {
        result = b;
    }
    return result;
}

static uint max_2(uint a, uint b) {
    uint result;
    if (a > b) {
        result = a;
    } else {
        result = b;
    }
    return result;
}

static Matrix rotation(float3 around, float angle) {
    const float3 t2 = normalize(around);
    const float t3 = metal::sin(angle);
    const float t4 = metal::cos(angle);
    const float3 t7 = t2 * float3(1.0f - t4);
    const metal::array<packed_float3, 3> t38 = metal::array<packed_float3, 3>{(t2 * float3(t7[0])) + float3(t4, t2[2] * t3, (-t2[1]) * t3), (t2 * float3(t7[1])) + float3((-t2[2]) * t3, t4, t2[0] * t3), (t2 * float3(t7[2])) + float3(t2[1] * t3, (-t2[0]) * t3, t4)};
    metal::array<packed_float3, 3> turned_axes = t38;
    Matrix result = Matrix{metal::array<packed_float4, 4>{packed_float4(1.0f, 0.0f, 0.0f, 0.0f), packed_float4(0.0f, 1.0f, 0.0f, 0.0f), packed_float4(0.0f, 0.0f, 1.0f, 0.0f), packed_float4(0.0f, 0.0f, 0.0f, 1.0f)}};
    ulong i = 0ul;
    while (true) {
        const ulong t48 = i;
        if (t48 < 3ul) {
            i = t48 + 1ul;
            const float3 t53 = turned_axes[metal::min(t48, 2ul)];
            ulong i_2 = 0ul;
            while (true) {
                const ulong t58 = i_2;
                if (t58 < 3ul) {
                    i_2 = t58 + 1ul;
                    result.columns[metal::min(t48, 3ul)][metal::min(t58, 3ul)] = t53[metal::min(t58, 2ul)];
                    continue;
                }
                break;
            }
            continue;
        }
        break;
    }
    return result;
}

static Matrix perspective(float angle, float ratio, float near, float far) {
    const float t5 = metal::cos(angle / 2.0f);
    const float t7 = metal::sin(angle / 2.0f);
    const float t8 = t5 / t7;
    const float t10 = far / (near - far);
    const metal::array<packed_float4, 4> t17 = metal::array<packed_float4, 4>{float4(t8 / ratio, 0.0f, 0.0f, 0.0f), float4(0.0f, t8, 0.0f, 0.0f), float4(0.0f, 0.0f, t10, (-1.0f)), float4(0.0f, 0.0f, t10 * near, 0.0f)};
    return Matrix{t17};
}

static float4 long_(ulong x) {
    const float2 t2 = halves(uint(x));
    return two(t2, halves(uint(ulong(x >> ulong(32ul)))));
}

static float3 point_of(uint n) {
    float3 result;
    if (n > 100u) {
        result = float3(1.0f, 2.0f, 3.0f);
    } else {
        result = known[metal::min(ulong(remainder(n, 3u)), 2ul)];
    }
    return result;
}

static float4 join_4(float3 a) {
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
    result[3] = 0.0f;
    return result;
}

static float4 value(uint which) {
    const uint t1 = which + 1u;
    const float t3 = float(t1) / 8.0f;
    const int t5 = int(uint(int(t1)) - uint(20));
    const float t6 = t3 - 2.0f;
    const float t7 = 1.0f / t3;
    const float3 t8 = float3(t3, t6, t7);
    const int3 t12 = int3(t5, int(uint(0) - uint(t5)), int(uint(int(uint(t5) * uint(3))) + uint(1)));
    const uint t13 = remainder(which, 32u);
    if (which >= 32u) {
        const metal::array<float, 8> t18 = metal::array<float, 8>{t3, -t3, t3 * 3.0f, 1.0f, 2.0f, 3.0f, 4.0f, 5.0f};
        metal::array<float, 8> list = t18;
        const float3 t24 = known[metal::min(ulong(remainder(which, 3u)), 2ul)];
        const int3 t27 = select(t12 > int3(0), t12, int3(uint3(int3(0)) - uint3(t12)));
        if (t13 == 0u) {
            const float3 t30 = cross(t8, t24);
            return join_2(t30, dot(t8, t24));
        }
        if (t13 == 1u) {
            return join_3(min(t8, t24));
        }
        if (t13 == 2u) {
            const float4 t50 = float4(list[metal::min(ulong(remainder(which, 8u)), 7ul)], known_2[metal::min(ulong(remainder(which, 5u)), 4ul)], t24[2], 0.0f);
            return t50;
        }
        if (t13 == 3u) {
            const float2 t55 = bits(t27[0]);
            return two(t55, bits(t27[2]));
        }
        if (t13 == 4u) {
            const float2 t62 = pair(35);
            return two(t62, pair(37));
        }
        if (t13 == 5u) {
            const float t68 = early(0.5f);
            const float t69 = early(1.1f);
            const float t70 = early(1.3f);
            return float4(t68, t69, t70, early(1.75f));
        }
        if (t13 == 6u) {
            const float t76 = early(3.0f);
            const float t77 = labeled(4u);
            const float t78 = labeled(9u);
            return float4(t76, t77, t78, labeled(7u));
        }
        if (t13 == 7u) {
            const float2 t87 = halves(gcd(t1 * 12u, t1 * 18u));
            return two(t87, halves(gcd(17u, t1)));
        }
        if (t13 == 8u) {
            const metal::array<float, 5> t106 = metal::array<float, 5>{(t3 * t3) + 1.0f, (2.0f * 2.0f) + 1.0f, (3.0f * 3.0f) + 1.0f, (4.0f * 4.0f) + 1.0f, (t3 * t3) + 1.0f};
            return float4(sum_2(t106), t106[metal::min(ulong(remainder(which, 5u)), 4ul)], 5.0f, 0.0f);
        }
        if (t13 == 9u) {
            return one(metal::array<float, 1>{t3 + t3}[0]);
        }
        if (t13 == 10u) {
            const metal::array<packed_float2, 3> t127 = metal::array<packed_float2, 3>{float2(t3, t6), float2(t6, t7), float2(t7, t3)};
            Outer copy = Outer{Inner{t8, t5}, t127, t5 > 0, Inner{t24, 3}};
            copy.second.at[metal::min(ulong(remainder(which, 3u)), 2ul)] = 9.0f;
            copy.list[1][1] = copy.list[1][1] + 1.0f;
            const Inner t146 = copy.second;
            const float t156 = copy.list[1][1];
            const int t159 = copy.first.count;
            float result;
            if (copy.flag) {
                result = 1.0f;
            } else {
                result = 2.0f;
            }
            return float4(float3(t146.at)[0] + (float3(t146.at)[1] * 10.0f), t156, float(t159), result);
        }
        if (t13 == 11u) {
            const uint t178 = uint(uchar(t1)) | uint(uint(uint(remainder(t1, 2u) == 1u)) << uint(8u));
            const uint t184 = (t178 | uint(uint(uint(false)) << uint(9u))) | uint(uint(uint(true)) << uint(10u));
            const uint t190 = (t184 | uint(uint(uint(false)) << uint(11u))) | uint(uint(uint(true)) << uint(12u));
            const uint t196 = (t190 | uint(uint(uint(false)) << uint(13u))) | uint(uint(uint(true)) << uint(14u));
            const uint t203 = (t196 | uint(uint(uint(false)) << uint(15u))) | uint(uint(uint(ushort(short(-5)))) << uint(16u));
            uint flags = t203;
            const short t212 = short(uint(short(ushort(uint(flags >> uint(16u))))) + uint(short(3)));
            const uint t219 = (flags & 65535u) | uint(uint(uint(ushort(t212))) << uint(16u));
            flags = t219;
            const float2 t224 = halves(flags);
            const uint t225 = flags;
            float result_2;
            if ((uint(flags >> uint(8u)) & 1u) != 0u) {
                result_2 = 1.0f;
            } else {
                result_2 = 0.0f;
            }
            return two(t224, float2(float(uchar(t225)), result_2));
        }
        if (t13 == 12u) {
            const Matrix t245 = translation(float3(1.0f, t3, 3.0f));
            return apply(t245, join_3(t8));
        }
        if (t13 == 13u) {
            const bool3 t253 = (t8 > t24) || (t8 < float3(0.0f));
            float result_3;
            if (t253[0]) {
                result_3 = 1.0f;
            } else {
                result_3 = 0.0f;
            }
            const float t259 = result_3;
            float result_4;
            if (t253[1]) {
                result_4 = 1.0f;
            } else {
                result_4 = 0.0f;
            }
            const float t265 = result_4;
            float result_5;
            if (t253[2]) {
                result_5 = 1.0f;
            } else {
                result_5 = 0.0f;
            }
            const float t271 = result_5;
            float result_6;
            if (all(!t253)) {
                result_6 = 1.0f;
            } else {
                result_6 = 0.0f;
            }
            return float4(t259, t265, t271, result_6);
        }
        if (t13 == 14u) {
            return float4(1e-30f, 3.4e38f, (-0.0f), 16777216.0f);
        }
        if (t13 == 15u) {
            uint total = 0u;
            ulong result_7 = 0ul;
            if (3ul > 9ul) {
            } else {
                result_7 = 6ul + 1ul;
            }
            const ulong t298 = result_7;
            ulong i = 0ul;
            while (true) {
                const ulong t302 = i;
                if (t302 < t298) {
                    i = t302 + 1ul;
                    total = total + (uint(3ul + t302) * uint(t302));
                    continue;
                }
                break;
            }
            const uint t315 = remainder(t1, 7u);
            ulong result_8 = 0ul;
            if (0u < t315) {
                result_8 = ulong(t315 - 0u);
            }
            const ulong t326 = result_8;
            ulong i_2 = 0ul;
            while (true) {
                const ulong t330 = i_2;
                if (t330 < t326) {
                    i_2 = t330 + 1ul;
                    total = total + (uint(t330) + 1u);
                    continue;
                }
                break;
            }
            return two(halves(total), float2(0.0f, 0.0f));
        }
        if (t13 == 16u) {
            float constant_ = 1.0f;
            const float t349 = constant_;
            constant_ = t349 + thread_(t3, 2.0f);
            return one(constant_);
        }
        if (t13 == 17u) {
            return join_2(float3(t12), metal::fmod(t3, 0.3f));
        }
        if (t13 == 18u) {
            const float2 t367 = bits(int((-t3) * 10.0f));
            return two(t367, halves(uint(t3 * 100.0f)));
        }
        if (t13 == 19u) {
            const float t375 = metal::sin(t3);
            const float t376 = metal::cos(t3);
            const float2 t378 = metal::sin(float2(t3, t6));
            return float4(t375, t376, t378[1], length(normalize(t8)));
        }
        if (t13 == 20u) {
            const float t386 = min_2(t3, 3.0f);
            const float t387 = max(t3, 3.0f);
            const int t388 = min_3(t5, (-5));
            return float4(t386, t387, float(t388), float(max_2(t1, 7u)));
        }
        if (t13 == 21u) {
            const Matrix t397 = rotation(float3(1.0f, t3, 3.0f), t3);
            return apply(t397, join_3(t8));
        }
        if (t13 == 22u) {
            const Matrix t403 = perspective(1.0f, t3, 1.0f, 100.0f);
            return apply(t403, join_3(t8));
        }
        return one(0.0f);
    }
    if (t13 == 0u) {
        const float2 t412 = bits(int(uint(t5) * uint(1000)));
        return two(t412, bits(int(uint(0) - uint(t5))));
    }
    if (t13 == 1u) {
        const float2 t420 = bits(divide(t5, 3));
        return two(t420, bits(remainder(t5, 3)));
    }
    if (t13 == 2u) {
        const float2 t428 = halves(divide(t1, 3u));
        return two(t428, halves(remainder(t1, 5u)));
    }
    if (t13 == 3u) {
        const float2 t436 = bits(int(t5 >> uint(2ul)));
        return two(t436, bits(int(uint(t5) << uint(5ul))));
    }
    if (t13 == 4u) {
        const float2 t444 = halves(t1 * 2654435769u);
        return two(t444, halves(t1 - 100u));
    }
    if (t13 == 5u) {
        const float2 t452 = bits(int(uint(t5) * uint(124076833)));
        return two(t452, bits(int(uint(2147483647) + uint(t5))));
    }
    if (t13 == 6u) {
        const float2 t460 = halves(t1 ^ 16711935u);
        return two(t460, halves((uint(~t1) & 4095u) | 3u));
    }
    if (t13 == 7u) {
        const uchar t470 = uchar(t1 * 30u);
        const float2 t473 = halves(uint(uchar(uint(t470) + uint(uchar(200)))));
        return two(t473, halves(uint(uchar(uint(t470) * uint(uchar(7)))) + uint(uchar(t470 >> uint(3ul)))));
    }
    if (t13 == 8u) {
        const char t484 = char(t5);
        const float2 t487 = bits(int(char(uint(t484) - uint(char(120)))));
        return two(t487, bits(int(char(~t484))));
    }
    if (t13 == 9u) {
        const ushort t496 = ushort(t1 * 6000u);
        const float2 t499 = halves(uint(ushort(uint(t496) * uint(t496))));
        return two(t499, halves(uint(metal::addsat(t496, ushort(60000)))));
    }
    if (t13 == 10u) {
        return long_(ulong(t1) * 4886718345ul);
    }
    if (t13 == 11u) {
        const long t516 = long(ulong(long(int(uint(0) - uint(int(t1))))) * ulong(4886718345l));
        return long_(ulong(divide(t516, 7l)));
    }
    if (t13 == 12u) {
        return long_(ulong(ulong(remainder(ulong(t1) * 81985529216486895ul, 1000000007ul)) << ulong(20ul)));
    }
    if (t13 == 13u) {
        const float2 t533 = bits(divide(t12, int3(2))[0]);
        return two(t533, bits(remainder(t12, int3(2, 3, 4))[2]));
    }
    if (t13 == 14u) {
        const float2 t543 = bits(int3(uint3(t12) << (uint3(ulong3(3ul)) & 31))[1]);
        return two(t543, bits(int3(t12 >> int3(uint3(ulong3(1ul)) & 31))[0]));
    }
    if (t13 == 15u) {
        const float2 t553 = bits(int3(uint3(t12) * uint3(int3(124076833)))[2]);
        return two(t553, bits(int3(uint3(int3(0)) - uint3(t12))[0]));
    }
    if (t13 == 16u) {
        const float2 t562 = halves(metal::subsat(0u, t1));
        return two(t562, halves(metal::addsat(4294967290u, t1)));
    }
    if (t13 == 17u) {
        const float2 t571 = bits(metal::addsat(2147483640, int(uint(t5) * uint((-100)))));
        return two(t571, bits(metal::subsat((-2147483640), int(uint(t5) * uint(100)))));
    }
    if (t13 == 18u) {
        const float2 t580 = halves(as_type<uint>(t3));
        return two(t580, halves(as_type<uint>(-t3)));
    }
    if (t13 == 19u) {
        return one(as_type<float>(1065353216u + t1));
    }
    if (t13 == 20u) {
        uint result_9;
        if ((t5 < 0) == (t1 > 3u)) {
            result_9 = t1;
        } else {
            result_9 = 7u;
        }
        const float2 t602 = halves(result_9);
        uint result_10;
        if ((t5 > 0) != (t3 > 1.0f)) {
            result_10 = 1u;
        } else {
            result_10 = 2u;
        }
        return two(t602, halves(result_10));
    }
    if (t13 == 21u) {
        const uchar4 t618 = uchar4(uchar(250), uchar(3), uchar(100), uchar(t1)) + uchar4(uchar(10));
        return float4(t618 * uchar4(uchar(2), uchar(2), uchar(1), uchar(1)));
    }
    if (t13 == 22u) {
        return float4(t3 + 1.0f, t3 - 1.0f, t3 * 3.0f, -t3);
    }
    if (t13 == 23u) {
        return float4(t3 / 3.0f, 0.33333334f, metal::sqrt(t3), 0.0f);
    }
    if (t13 == 24u) {
        return join_4((t8 * float3(2.0f)) - point_of(t1));
    }
    return one(1.0f);
}

// What the graphics card starts.

struct Corner_2 {
    float2 position [[attribute(0)]];
    float which [[attribute(1)]];
};

struct Between {
    float4 position [[position]];
    uint which [[flat]];
};

vertex Between vertex_main(Corner_2 in [[stage_in]]) {
    const Placed placed = place(Corner{in.position, in.which});
    Between out;
    out.position = placed.position;
    out.which = placed.out;
    return out;
}

fragment float4 fragment_main(Between in [[stage_in]]) {
    return value(in.which);
}
