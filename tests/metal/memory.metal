#include <metal_stdlib>

struct Placed {
    packed_float4 position;
    uint out;
};

struct Corner {
    packed_float2 position;
    float which;
};

struct anonymous {
    packed_float2 a;
    metal::array<packed_float3, 3> b;
    char c;
};

struct Mixed {
    uchar small;
    packed_float3 way;
    bool yes;
    short middle;
    ulong large;
    uint flags;
    anonymous inside_;
    metal::array<float, 5> five;
    float last;
};

struct Scene2 {
    ulong first;
};

constant metal::array<float, 6> known = metal::array<float, 6>{1.0f, 2.0f, 4.0f, 8.0f, 16.0f, 32.0f};
constant metal::array<float, 2> known_2 = metal::array<float, 2>{5.0f, 6.0f};

// An index that stays in its list.
static ulong inside(ulong index, ulong length) {
    return metal::min(index, metal::max(length, 1ul) - 1ul);
}

static ulong divide(ulong a, ulong b) {
    return metal::select(ulong(a / metal::max(b, ulong(1))), ulong(0), b == ulong(0));
}

static float4 load_pixel(metal::texture2d<float> from, uint2 at, uint level) {
    const uint used = metal::min(level, from.get_num_mip_levels() - 1u);
    return from.read(metal::min(at, uint2(from.get_width(used), from.get_height(used)) - 1u), used);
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

static Placed place(constant int &offset, Corner corner) {
    const float4 t8 = join(float2(corner.position), float2(float(offset) * 0.0f, 1.0f));
    return Placed{t8, uint(corner.which)};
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

static float sum(constant Mixed &self) {
    return ((self.way[0] + (self.way[1] * 2.0f)) + (self.way[2] * 4.0f)) + self.last;
}

static float sum_2(device const Mixed &self) {
    return ((self.way[0] + (self.way[1] * 2.0f)) + (self.way[2] * 4.0f)) + self.last;
}

static float length_of(device const packed_float3 &way) {
    return ((way[0] * way[0]) + (way[1] * way[1])) + (way[2] * way[2]);
}

static float total(device const float *items, ulong items_length) {
    float sum_3 = 0.0f;
    ulong i = 0ul;
    while (true) {
        const ulong t7 = i;
        if (t7 < items_length) {
            i = t7 + 1ul;
            sum_3 = sum_3 + items[inside(t7, items_length)];
            continue;
        }
        break;
    }
    return sum_3;
}

static float total_2(constant float *items, ulong items_length) {
    float sum_3 = 0.0f;
    ulong i = 0ul;
    while (true) {
        const ulong t7 = i;
        if (t7 < items_length) {
            i = t7 + 1ul;
            sum_3 = sum_3 + items[inside(t7, items_length)];
            continue;
        }
        break;
    }
    return sum_3;
}

static void grow(thread Mixed &self, float by) {
    self.way = float3(self.way) * float3(by);
    ulong i = 0ul;
    while (true) {
        const ulong t14 = i;
        if (t14 < 3ul) {
            i = t14 + 1ul;
            thread packed_float3 &t19 = self.inside_.b[metal::min(t14, 2ul)];
            t19 = float3(t19) + float3(by);
            continue;
        }
        break;
    }
    self.inside_.b[1][1] = by;
    return;
}

static float sum_4(thread const Mixed &self) {
    return ((self.way[0] + (self.way[1] * 2.0f)) + (self.way[2] * 4.0f)) + self.last;
}

static void turn(thread float3 &way) {
    const float3 t1 = way;
    way = t1.zxy;
    way[0] = way[0] + 1.0f;
    return;
}

static void turn_2(thread packed_float3 &way) {
    const float3 t1 = way;
    way = t1.zxy;
    way[0] = way[0] + 1.0f;
    return;
}

static float length_of_2(thread const packed_float3 &way) {
    return ((way[0] * way[0]) + (way[1] * way[1])) + (way[2] * way[2]);
}

static void swap(thread float &a, thread float &b) {
    const float t2 = a;
    a = b;
    b = t2;
    return;
}

static void largest(thread float *items, ulong items_length) {
    const ulong t1 = items_length;
    ulong result = 0ul;
    if (1ul < t1) {
        result = t1 - 1ul;
    }
    const ulong t12 = result;
    ulong i = 0ul;
    while (true) {
        const ulong t16 = i;
        if (t16 < t12) {
            i = t16 + 1ul;
            const ulong t21 = 1ul + t16;
            if (items[inside(t21 - 1ul, items_length)] > items[inside(t21, items_length)]) {
                swap(items[inside(t21 - 1ul, items_length)], items[inside(t21, items_length)]);
            }
            continue;
        }
        break;
    }
    return;
}

static Scene2 halves(ulong numbers_length) {
    return Scene2{divide(numbers_length, 2ul)};
}

static float at(float scale, device const float *numbers, ulong numbers_length, device const packed_float3 *ways, ulong ways_length, ulong i) {
    return (numbers[inside(i, numbers_length)] * scale) + ways[inside(i, ways_length)][1];
}

static float rest(float scale, device const float *numbers, ulong numbers_length, device const packed_float3 *ways, ulong ways_length) {
    const ulong t5_end = metal::min(numbers_length, numbers_length);
    const ulong t5_start = metal::min(1ul, t5_end);
    device const float *t5 = &numbers[t5_start];
    return at(scale * 2.0f, t5, (t5_end - t5_start), ways, ways_length, 0ul);
}

static float sum_5(float3 v) {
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
    return sum_5(a * b);
}

static float4 first(metal::texture2d<float> other, metal::sampler other_sampler) {
    return other.sample(other_sampler, float2(0.75f, 0.25f), metal::level(0.0f));
}

static float4 value(uint k, constant Mixed &mixed, device const Mixed *all, ulong all_length, device const float *numbers, ulong numbers_length, constant int &offset, device const packed_float3 *ways, ulong ways_length, device const uchar *bytes, ulong bytes_length, metal::texture2d<float> picture, metal::sampler picture_sampler, constant metal::array<metal::array<float, 3>, 2> &grid, metal::texture2d<float> other, device const packed_float2 *after, ulong after_length) {
    if (k == 0u) {
        return float4(float(mixed.small), mixed.way[0], mixed.way[1], mixed.way[2]);
    }
    if (k == 1u) {
        float result;
        if (mixed.yes) {
            result = 1.0f;
        } else {
            result = 0.0f;
        }
        const float4 t39 = float4(result, float(mixed.middle), float(ulong(mixed.large >> ulong(32ul))), float(mixed.large & 4294967295ul));
        return t39;
    }
    if (k == 2u) {
        const float4 t62 = float4(float(uchar(mixed.flags)), float(ushort(uint(mixed.flags >> uint(8u)))), mixed.inside_.a[1], float(mixed.inside_.c));
        return t62;
    }
    if (k == 3u) {
        return join_2(float3(mixed.inside_.b[2]) + float3(mixed.inside_.b[0]), mixed.last);
    }
    if (k == 4u) {
        return float4(mixed.five[0], mixed.five[4], sum(mixed), 0.0f);
    }
    bool result_2;
    if (k >= 5u) {
        result_2 = k < 8u;
    } else {
        result_2 = false;
    }
    if (result_2) {
        device const Mixed &t101 = all[inside(ulong(k - 5u), all_length)];
        const float t102 = sum_2(t101);
        const float t104 = length_of(t101.way);
        return float4(t102, t104, length_of(t101.inside_.b[1]), t101.last);
    }
    if (k == 8u) {
        float4 result_3 = float4(0.0f, 0.0f, 0.0f, 0.0f);
        ulong i = 0ul;
        while (true) {
            const ulong t122 = i;
            if (t122 < all_length) {
                i = t122 + 1ul;
                const float4 t128 = result_3;
                const float4 t131 = join_2(float3(all[inside(t122, all_length)].way), all[inside(t122, all_length)].last);
                result_3 = t128 + (t131 * float4(float(t122 + 1ul)));
                continue;
            }
            break;
        }
        return result_3;
    }
    if (k == 9u) {
        float result_4 = 0.0f;
        ulong i_2 = 0ul;
        while (true) {
            const ulong t150 = i_2;
            if (t150 < all_length) {
                i_2 = t150 + 1ul;
                ulong i_3 = 0ul;
                while (true) {
                    const ulong t163 = i_3;
                    if (t163 < 3ul) {
                        i_3 = t163 + 1ul;
                        const float3 t168 = all[inside(t150, all_length)].inside_.b[metal::min(t163, 2ul)];
                        result_4 = result_4 + t168[1];
                        continue;
                    }
                    break;
                }
                continue;
            }
            break;
        }
        const float t175 = result_4;
        const float t177 = total(numbers, numbers_length);
        const ulong t180_end = metal::min(numbers_length, numbers_length);
        const ulong t180_start = metal::min(2ul, t180_end);
        device const float *t180 = &numbers[t180_start];
        const float t181 = total(t180, (t180_end - t180_start));
        const ulong t184_end = metal::min(4ul, numbers_length);
        const ulong t184_start = metal::min(1ul, t184_end);
        device const float *t184 = &numbers[t184_start];
        return float4(t175, t177, t181, total(t184, (t184_end - t184_start)));
    }
    if (k == 10u) {
        const float t190 = total_2(&known[0], 6ul);
        const float t191 = total_2((&known[2]), 2ul);
        return float4(t190, t191, total_2(&known_2[0], 2ul), 6.0f);
    }
    if (k == 11u) {
        Mixed copy = all[inside(1ul, all_length)];
        grow(copy, 3.0f);
        const float t202 = sum_4(copy);
        const float t207 = copy.inside_.b[0][0];
        const float t212 = copy.inside_.b[1][1];
        return float4(t202, t207, t212, sum_2(all[inside(1ul, all_length)]));
    }
    if (k == 12u) {
        float3 way = ways[inside(1ul, ways_length)];
        turn(way);
        anonymous inside_ = all[inside(0ul, all_length)].inside_;
        turn_2(inside_.b[2]);
        const float3 t234 = way;
        return join_2(t234, length_of_2(inside_.b[2]));
    }
    if (k == 13u) {
        metal::array<float, 4> items = metal::array<float, 4>{4.0f, 3.0f, 2.0f, 1.0f};
        largest(&items[0], 4ul);
        const ulong t248_end = metal::min(3ul, 4ul);
        const ulong t248_start = metal::min(1ul, t248_end);
        thread float *t248 = &items[t248_start];
        largest(t248, (t248_end - t248_start));
        return float4(items[0], items[1], items[2], items[3]);
    }
    if (k == 14u) {
        metal::array<float, 3> items_2 = metal::array<float, 3>{1.0f, 2.0f, 3.0f};
        const float t267 = items_2[1];
        const float t269 = items_2[2];
        items_2[1] = 20.0f;
        items_2[2] = 30.0f;
        return float4(t267, items_2[1], t269, items_2[2]);
    }
    if (k == 15u) {
        const ulong t284_end = metal::min(3ul, numbers_length);
        const ulong t284_start = metal::min(1ul, t284_end);
        const float4 t293 = float4(float(numbers_length), float((t284_end - t284_start)), float(halves(numbers_length).first), float(ways_length));
        return t293;
    }
    if (k == 16u) {
        const float t300 = at(10.0f, numbers, numbers_length, ways, ways_length, 1ul);
        return float4(t300, rest(10.0f, numbers, numbers_length, ways, ways_length), 0.0f, 0.0f);
    }
    if (k == 17u) {
        return float4(float(offset), grid[1][2], grid[0][1], float(bytes[inside(3ul, bytes_length)]));
    }
    if (k == 18u) {
        return float4(after[inside(0ul, after_length)][0], after[inside(1ul, after_length)][1], 0.0f, 0.0f);
    }
    if (k == 19u) {
        uint sum_3 = 0u;
        ulong i_4 = 0ul;
        while (true) {
            const ulong t343 = i_4;
            if (t343 < bytes_length) {
                i_4 = t343 + 1ul;
                sum_3 = sum_3 + uint(bytes[inside(t343, bytes_length)]);
                continue;
            }
            break;
        }
        return float4(float(sum_3), 0.0f, 0.0f, 0.0f);
    }
    if (k == 20u) {
        ulong i_5 = 0ul;
        while (true) {
            const ulong t365 = i_5;
            if (t365 < numbers_length) {
                i_5 = t365 + 1ul;
                if (numbers[inside(t365, numbers_length)] > 3.0f) {
                    return float4(numbers[inside(t365, numbers_length)], float(t365), 0.0f, 0.0f);
                }
                continue;
            }
            break;
        }
        return float4(0.0f, 0.0f, 0.0f, 0.0f);
    }
    if (k == 21u) {
        const float3 t384 = float3(ways[inside(0ul, ways_length)]) * float3(ways[inside(1ul, ways_length)]);
        const float4 t397 = join_2(t384 + float3(ways[inside(2ul, ways_length)]).zzz, dot(float3(ways[inside(0ul, ways_length)]), float3(ways[inside(2ul, ways_length)])));
        return t397;
    }
    if (k < 24u) {
        return float4(0.0f, 0.0f, 0.0f, 0.0f);
    }
    const uint t402 = k * 1000u;
    if (k == 24u) {
        const ulong t418_end = metal::min(ulong(t402), numbers_length);
        const ulong t418_start = metal::min(numbers_length - 1ul, t418_end);
        device const float *t418 = &numbers[t418_start];
        const float t419 = total(t418, (t418_end - t418_start));
        const ulong t422_end = metal::min(1ul, numbers_length);
        const float4 t424 = float4(numbers[inside(ulong(t402), numbers_length)], numbers[inside(numbers_length, numbers_length)], t419, total(numbers, t422_end));
        return t424;
    }
    if (k == 25u) {
        return float4(ways[inside(ulong(t402), ways_length)][2]);
    }
    if (k == 26u) {
        const ulong t442_end = metal::min(ulong(t402 + 1u), numbers_length);
        const ulong t442_start = metal::min(ulong(t402), t442_end);
        device const float *t442 = &numbers[t442_start];
        const float t443 = total(t442, (t442_end - t442_start));
        const ulong t448_end = metal::min(ulong(k - 24u), numbers_length);
        const ulong t448_start = metal::min(3ul, t448_end);
        device const float *t448 = &numbers[t448_start];
        const ulong t453_end = metal::min(ulong(t402), numbers_length);
        const ulong t453_start = metal::min(1ul, t453_end);
        return float4(t443, total(t448, (t448_end - t448_start)), 0.0f, float((t453_end - t453_start)));
    }
    if (k == 27u) {
        const ulong t463_end = metal::min(3ul, 6ul);
        const ulong t463_start = metal::min(ulong(t402 - 27000u), t463_end);
        constant float *t463 = &known[t463_start];
        return float4(total_2(t463, (t463_end - t463_start)) + 5.0f, 0.0f, 0.0f, 0.0f);
    }
    if (k == 28u) {
        return load_pixel(picture, uint2(0u, 0u), 0u);
    }
    if (k == 29u) {
        return load_pixel(picture, uint2(1u, 0u), 0u);
    }
    if (k == 30u) {
        return picture.sample(picture_sampler, float2(0.25f, 0.75f), metal::level(0.0f));
    }
    if (k == 31u) {
        return load_pixel(picture, uint2(t402, t402), 99u);
    }
    if (k == 32u) {
        const uint2 t488 = uint2(picture.get_width(), picture.get_height());
        const uint2 t491 = uint2(picture.get_width(), picture.get_height());
        return float4(float(t488[0]), float(t491[1]), float(uint2(other.get_width(), other.get_height())[0]), 1.0f);
    }
    if (k == 33u) {
        return load_pixel(other, uint2(0u, 0u), 0u);
    }
    if (k == 34u) {
        return picture.sample(picture_sampler, float2(0.25f, 0.25f));
    }
    return first(picture, picture_sampler);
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

struct Lengths {
    uint all;
    uint numbers;
    uint ways;
    uint bytes;
    uint unused;
    uint after;
};

// The program stores it like this too.
static_assert(sizeof(Mixed) == 112, "Mixed is stored in another way");

// The program stores it like this too.
static_assert(sizeof(metal::array<metal::array<float, 3>, 2>) == 24, "metal::array<metal::array<float, 3>, 2> is stored in another way");

vertex Between vertex_main(constant int &offset [[buffer(1)]], Corner_2 in [[stage_in]]) {
    const Placed placed = place(offset, Corner{in.position, in.which});
    Between out;
    out.position = placed.position;
    out.k = placed.out;
    return out;
}

fragment float4 fragment_main(Between in [[stage_in]], constant Lengths &lengths [[buffer(3)]], constant Mixed &mixed [[buffer(0)]], device const Mixed *all [[buffer(4)]], device const float *numbers [[buffer(5)]], constant int &offset [[buffer(1)]], device const packed_float3 *ways [[buffer(6)]], device const uchar *bytes [[buffer(7)]], metal::texture2d<float> picture [[texture(0)]], metal::sampler picture_sampler [[sampler(0)]], constant metal::array<metal::array<float, 3>, 2> &grid [[buffer(2)]], metal::texture2d<float> other [[texture(1)]], device const packed_float2 *after [[buffer(9)]]) {
    return value(in.k, mixed, all, lengths.all, numbers, lengths.numbers, offset, ways, lengths.ways, bytes, lengths.bytes, picture, picture_sampler, grid, other, after, lengths.after);
}
