#include <metal_stdlib>

enum class Kind : uchar { dark = 0, light = 1, glass = 2 };

struct anonymous {
    char tiny;
    bool on;
    packed_uchar2 pair;
};

struct Between {
    uint which;
    Kind kind;
    anonymous extra;
};

struct Placed {
    packed_float4 position;
    Between out;
};

struct Corner {
    packed_float2 position;
    float which;
};

struct anonymous_2 {
    packed_float3 at;
    float size;
};

enum class ShapeTag : uchar { ball = 0, box = 1, nothing = 2, plane = 3, far = 4, points = 5, tag = 6 };

struct Shape {
    ShapeTag tag;
    union {
        metal::array<ulong, 3> whole;
        anonymous_2 ball;
        packed_float3 box;
        float plane;
        ulong far;
        metal::array<packed_float2, 3> points;
        Kind tag_2;
    } as;
};

struct Hit {
    float distance;
    Kind kind;
};

enum class OptionalTag : uchar { some = 0, none = 1 };

struct Optional_Hit {
    OptionalTag tag;
    Hit some;
};

enum class OptionalTag_2 : uchar { some = 0, none = 1 };

struct Optional_float {
    OptionalTag_2 tag;
    float some;
};

enum class Level : short { half_ = -300, float_ = -299, sample = 7, constant_ = 1000 };

enum class OptionalTag_3 : uchar { some = 0, none = 1 };

struct Optional_Shape {
    OptionalTag_3 tag;
    Shape some;
};

struct anonymous_3 {
    uchar a;
    uint b;
};

struct anonymous_4 {
    uchar x;
    ushort y;
};

enum class anonymous_5Tag : uchar { one = 0, two = 1, three = 2 };

struct anonymous_5 {
    anonymous_5Tag tag;
    union {
        metal::array<ushort, 2> whole;
        metal::array<uchar, 3> one;
        anonymous_4 two;
    } as;
};

enum class PacketTag : uchar { bytes = 0, gap = 1, inner = 2, empty = 3 };

struct Packet {
    PacketTag tag;
    union {
        metal::array<uint, 2> whole;
        metal::array<uchar, 5> bytes;
        anonymous_3 gap;
        anonymous_5 inner;
    } as;
};

enum class OptionalTag_4 : uchar { some = 0, none = 1 };

struct Optional_Packet {
    OptionalTag_4 tag;
    Packet some;
};

enum class OptionalTag_5 : uchar { some = 0, none = 1 };

struct Optional_float3 {
    OptionalTag_5 tag;
    packed_float3 some;
};

enum class OptionalTag_6 : uchar { some = 0, none = 1 };

struct Optional_float4 {
    OptionalTag_6 tag;
    packed_float4 some;
};

enum class OnlyTag : uchar { all = 0, none_of_them = 1 };

struct Only {
    OnlyTag tag;
    packed_float4 all;
};

enum class OptionalTag_7 : uchar { some = 0, none = 1 };

struct Optional_uchar {
    OptionalTag_7 tag;
    uchar some;
};

struct Optional_Kind {
    OptionalTag tag;
    Kind some;
};

struct Light {
    Kind kind;
    Level level;
    Optional_float reach;
    Optional_float3 color;
    Optional_Shape shape;
};

constant metal::array<Shape, 5> known = metal::array<Shape, 5>{Shape{ShapeTag::plane, {.plane = 2.0f}}, Shape{ShapeTag::nothing, {}}, Shape{ShapeTag::box, {.box = packed_float3(1.0f, 2.0f, 3.0f)}}, Shape{ShapeTag::tag, {.tag_2 = Kind::light}}, Shape{ShapeTag::far, {.far = 21474836480ul}}};
constant metal::array<Optional_Kind, 3> known_2 = metal::array<Optional_Kind, 3>{Optional_Kind{OptionalTag::some, Kind::glass}, Optional_Kind{OptionalTag::none, {}}, Optional_Kind{OptionalTag::some, Kind::light}};

// An index that stays in its list.
static ulong inside(ulong index, ulong length) {
    return metal::min(index, metal::max(length, 1ul) - 1ul);
}

static uint divide(uint a, uint b) {
    return metal::select(uint(a / metal::max(b, uint(1))), uint(0), b == uint(0));
}

static int saturating(int a, int b) {
    const int low = int(uint(a) * uint(b));
    const int closest = metal::select(int(2147483647), int((-2147483647 - 1)), (a < int(0)) != (b < int(0)));
    return metal::select(low, closest, metal::mulhi(a, b) != int(low >> int(31)));
}

static uint saturating(uint a, uint b) {
    const uint low = uint(uint(a) * uint(b));
    return metal::select(low, uint(4294967295u), metal::mulhi(a, b) != uint(0));
}

static char saturating(char a, char b) {
    const char low = char(uint(a) * uint(b));
    const char closest = metal::select(char(char(127)), char(char(-128)), (a < char(0)) != (b < char(0)));
    return metal::select(low, closest, metal::mulhi(a, b) != char(low >> char(7)));
}

static uchar saturating(uchar a, uchar b) {
    const uchar low = uchar(uint(a) * uint(b));
    return metal::select(low, uchar(uchar(255)), metal::mulhi(a, b) != uchar(0));
}

static int4 saturating(int4 a, int4 b) {
    const int4 low = int4(uint4(a) * uint4(b));
    const int4 closest = metal::select(int4(2147483647), int4((-2147483647 - 1)), (a < int4(0)) != (b < int4(0)));
    return metal::select(low, closest, metal::mulhi(a, b) != int4(low >> int4(31)));
}

static long saturating(long a, long b) {
    const long low = long(ulong(a) * ulong(b));
    const long closest = metal::select(long(9223372036854775807l), long((-9223372036854775807l - 1)), (a < long(0)) != (b < long(0)));
    return metal::select(low, closest, metal::mulhi(a, b) != long(low >> long(63)));
}

static ulong saturating(ulong a, ulong b) {
    const ulong low = ulong(ulong(a) * ulong(b));
    return metal::select(low, ulong(18446744073709551615ul), metal::mulhi(a, b) != ulong(0));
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

static Placed place(Corner corner, constant Kind &kind) {
    Kind result;
    switch (kind) {
    case Kind::dark:
    {
        result = Kind::glass;
        break;
    }
    case Kind::light:
    {
        result = Kind::dark;
        break;
    }
    case Kind::glass:
    default:
    {
        result = Kind::light;
        break;
    }
    }
    const Kind t9 = result;
    const anonymous t15 = anonymous{char(-3), t9 == Kind::light, uchar2(uchar(3), uchar(250))};
    return Placed{join(float2(corner.position), float2(0.0f, 1.0f)), Between{uint(corner.which), t9, t15}};
}

static float area(Shape shape) {
    float result;
    switch (shape.tag) {
    case ShapeTag::ball:
    {
        const anonymous_2 t4 = shape.as.ball;
        result = (t4.size * t4.size) + float3(t4.at)[1];
        break;
    }
    case ShapeTag::box:
    {
        const float3 t12 = shape.as.box;
        result = (t12[0] * t12[1]) * t12[2];
        break;
    }
    case ShapeTag::nothing:
    {
        result = (-1.0f);
        break;
    }
    case ShapeTag::plane:
    {
        result = shape.as.plane;
        break;
    }
    case ShapeTag::far:
    {
        result = float(ulong(shape.as.far >> ulong(32ul)));
        break;
    }
    case ShapeTag::points:
    {
        metal::array<packed_float2, 3> points = shape.as.points;
        result = points[1][0] + points[2][1];
        break;
    }
    case ShapeTag::tag:
    default:
    {
        result = float(uint(shape.as.tag_2)) + 0.5f;
        break;
    }
    }
    return result;
}

static Optional_Hit hit(device const Shape &shape, float limit) {
    const float t3 = area(shape);
    if (t3 < limit) {
        return Optional_Hit{OptionalTag::none, {}};
    }
    Kind result;
    if (shape.tag == ShapeTag::ball) {
        result = Kind::glass;
    } else {
        result = Kind::light;
    }
    return Optional_Hit{OptionalTag::some, Hit{t3, result}};
}

static Optional_Hit nearest(device const Shape *shapes, ulong shapes_length, float limit) {
    Optional_Hit best = Optional_Hit{OptionalTag::none, {}};
    ulong i = 0ul;
    while (true) {
        const ulong t8 = i;
        if (t8 < shapes_length) {
            i = t8 + 1ul;
            const Optional_Hit t14 = hit(shapes[inside(t8, shapes_length)], limit);
            if (!(t14.tag == OptionalTag::some)) {
                continue;
            }
            const Hit t20 = t14.some;
            if (best.tag == OptionalTag::some) {
                if (best.some.distance <= t20.distance) {
                    continue;
                }
            }
            best = Optional_Hit{OptionalTag::some, t20};
            continue;
        }
        break;
    }
    return best;
}

static Optional_float distance(device const Shape *shapes, ulong shapes_length, float limit) {
    const Optional_Hit t2 = nearest(shapes, shapes_length, limit);
    Hit result;
    switch (t2.tag) {
    case OptionalTag::some:
    {
        result = t2.some;
        break;
    }
    case OptionalTag::none:
    default:
    {
        return Optional_float{OptionalTag_2::none, {}};
    }
    }
    return Optional_float{OptionalTag_2::some, result.distance};
}

static void grow(thread Shape &shape) {
    switch (shape.tag) {
    case ShapeTag::ball:
    {
        shape.as.ball.size = shape.as.ball.size + 1.0f;
        shape.as.ball.at[1] = 10.0f;
        break;
    }
    case ShapeTag::box:
    {
        shape.as.box = float3(shape.as.box) * float3(2.0f);
        break;
    }
    case ShapeTag::points:
    {
        ulong i = 0ul;
        while (true) {
            const ulong t21 = i;
            if (t21 < 3ul) {
                i = t21 + 1ul;
                thread packed_float2 &t26 = shape.as.points[metal::min(t21, 2ul)];
                t26 = float2(t26) + float2(1.0f);
                continue;
            }
            break;
        }
        break;
    }
    default:
    {
        shape = Shape{ShapeTag::plane, {.plane = 77.0f}};
        break;
    }
    }
    return;
}

static uint steps(uint start) {
    uint count_ = 0u;
    uint left = start;
    uint result = start;
    while (true) {
        switch (result) {
        case 0u:
        {
            return count_;
        }
        case 1u:
        {
            count_ = count_ + 100u;
            result = 0u;
            continue;
        }
        case 2u ... 4u:
        {
            count_ = count_ + 10u;
            result = 1u;
            continue;
        }
        default:
        {
            count_ = count_ + 1u;
            left = divide(left, 3u);
            result = left;
            continue;
        }
        }
    }
}

static uint jumps(uint n) {
    bool done = false;
    bool again = false;
    bool done_2 = false;
    uint sum = 0u;
    ulong result = 0ul;
    if (0u < n) {
        result = ulong(n - 0u);
    }
    const ulong t13 = result;
    ulong i = 0ul;
    while (true) {
        const ulong t17 = i;
        if (t17 < t13) {
            i = t17 + 1ul;
            const uint t22 = uint(t17);
            ulong result_2 = 0ul;
            if (0u < n) {
                result_2 = ulong(n - 0u);
            }
            const ulong t33 = result_2;
            ulong i_2 = 0ul;
            while (true) {
                const ulong t37 = i_2;
                if (t37 < t33) {
                    i_2 = t37 + 1ul;
                    const uint t42 = uint(t37);
                    switch (t42) {
                    case 3u:
                    {
                        done = true;
                        break;
                    }
                    case 5u:
                    {
                        again = true;
                        break;
                    }
                    default:
                    {
                        switch ((t22 * 10u) + t42) {
                        case 42u:
                        {
                            done_2 = true;
                            break;
                        }
                        case 20u ... 21u:
                        {
                            continue;
                        }
                        default:
                        {
                            sum = sum + 1u;
                            break;
                        }
                        }
                        if (done_2) {
                            break;
                        }
                        break;
                    }
                    }
                    if (done) {
                        done = false;
                        break;
                    }
                    if (again) {
                        break;
                    }
                    if (done_2) {
                        break;
                    }
                    switch (t22) {
                    case 1u:
                    {
                        continue;
                    }
                    case 6u:
                    {
                        return sum * 1000u;
                    }
                    default:
                    {
                        break;
                    }
                    }
                    sum = sum + 10u;
                    continue;
                }
                break;
            }
            if (again) {
                again = false;
                continue;
            }
            if (done_2) {
                done_2 = false;
                break;
            }
            sum = sum + 100u;
            continue;
        }
        break;
    }
    return sum;
}

static float signed_(int n) {
    float result;
    switch (n) {
    case (-2147483647 - 1) ... (-100):
    {
        result = 1.0f;
        break;
    }
    case (-99) ... (-1):
    {
        result = 2.0f;
        break;
    }
    case 0:
    {
        result = 3.0f;
        break;
    }
    case 1:
    case 3:
    case 5:
    {
        result = 4.0f;
        break;
    }
    case 2147483647:
    {
        result = 5.0f;
        break;
    }
    default:
    {
        result = 6.0f;
        break;
    }
    }
    return result;
}

static float small(uchar n) {
    float result;
    switch (n) {
    case uchar(97) ... uchar(122):
    {
        result = 1.0f;
        break;
    }
    case uchar(65):
    case uchar(66):
    {
        result = 2.0f;
        break;
    }
    case uchar(200) ... uchar(255):
    {
        result = 3.0f;
        break;
    }
    default:
    {
        result = 4.0f;
        break;
    }
    }
    return result;
}

static float wide(ulong n) {
    float result;
    switch (n) {
    case 1099511627776ul:
    {
        result = 1.0f;
        break;
    }
    case 1099511627777ul ... 1125899906842624ul:
    {
        result = 2.0f;
        break;
    }
    case 18446744073709551615ul:
    {
        result = 3.0f;
        break;
    }
    default:
    {
        result = 4.0f;
        break;
    }
    }
    return result;
}

static float both(bool a, bool b) {
    float result;
    switch (uint(a)) {
    case true:
    {
        float result_2;
        if (b) {
            result_2 = 1.0f;
        } else {
            result_2 = 2.0f;
        }
        result = result_2;
        break;
    }
    case false:
    default:
    {
        float result_3;
        switch (uint(b)) {
        case true:
        {
            result_3 = 3.0f;
            break;
        }
        case false:
        default:
        {
            result_3 = 4.0f;
            break;
        }
        }
        result = result_3;
        break;
    }
    }
    return result;
}

static float level(Level l) {
    float result;
    switch (l) {
    case Level::half_:
    case Level::sample:
    {
        result = 1.0f;
        break;
    }
    case Level::float_:
    {
        result = 2.0f;
        break;
    }
    case Level::constant_:
    default:
    {
        result = 3.0f;
        break;
    }
    }
    return result;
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

static float inside_(Optional_Shape shape) {
    bool done = false;
    float result;
    do {
        float3 size;
        {
            do {
                if (!(shape.tag == OptionalTag_3::some)) {
                    break;
                }
                if (!(shape.some.tag == ShapeTag::box)) {
                    break;
                }
                size = shape.some.as.box;
                result = size[2];
                done = true;
                break;
            } while (false);
            if (done) {
                done = false;
                break;
            }
        }
        {
            do {
                if (!(shape.tag == OptionalTag_3::some)) {
                    break;
                }
                const Shape t31 = shape.some;
                if (!(t31.tag == ShapeTag::tag)) {
                    break;
                }
                if (!(t31.as.tag_2 == Kind::glass)) {
                    break;
                }
                result = 50.0f;
                done = true;
                break;
            } while (false);
            if (done) {
                done = false;
                break;
            }
        }
        if (shape.tag == OptionalTag_3::some) {
            result = 60.0f;
            break;
        }
        if (shape.tag == OptionalTag_3::none) {
            result = 70.0f;
            break;
        }
    } while (false);
    return result;
}

static float4 weigh(Packet packet) {
    bool done = false;
    float4 result;
    do {
        if (packet.tag == PacketTag::bytes) {
            metal::array<uchar, 5> bytes = packet.as.bytes;
            result = float4(float(bytes[0]), float(bytes[1]), float(bytes[3]), float(bytes[4]));
            break;
        }
        if (packet.tag == PacketTag::gap) {
            const anonymous_3 t27 = packet.as.gap;
            result = float4(float(t27.a), float(t27.b), 0.0f, 0.0f);
            break;
        }
        metal::array<uchar, 3> one;
        {
            do {
                if (!(packet.tag == PacketTag::inner)) {
                    break;
                }
                if (!(packet.as.inner.tag == anonymous_5Tag::one)) {
                    break;
                }
                one = packet.as.inner.as.one;
                result = float4(float(one[0]), float(one[1]), float(one[2]), 1.0f);
                done = true;
                break;
            } while (false);
            if (done) {
                done = false;
                break;
            }
        }
        anonymous_4 two;
        {
            do {
                if (!(packet.tag == PacketTag::inner)) {
                    break;
                }
                if (!(packet.as.inner.tag == anonymous_5Tag::two)) {
                    break;
                }
                two = packet.as.inner.as.two;
                result = float4(float(two.x), float(two.y), 0.0f, 2.0f);
                done = true;
                break;
            } while (false);
            if (done) {
                done = false;
                break;
            }
        }
        {
            do {
                if (!(packet.tag == PacketTag::inner)) {
                    break;
                }
                if (!(packet.as.inner.tag == anonymous_5Tag::three)) {
                    break;
                }
                result = float4(3.0f);
                done = true;
                break;
            } while (false);
            if (done) {
                done = false;
                break;
            }
        }
        if (packet.tag == PacketTag::empty) {
            result = float4(4.0f);
            break;
        }
    } while (false);
    return result;
}

static Optional_Packet same(Optional_Packet packet) {
    return packet;
}

static Optional_float4 value(uint k, Kind kind, device const Shape *shapes, ulong shapes_length, device const Light *lights, ulong lights_length, constant Kind &kind_2, constant Optional_float4 &maybe, constant Only &only, device const Optional_uchar *numbers, ulong numbers_length, device const Packet *packets, ulong packets_length) {
    bool done = false;
    bool done_2 = false;
    float4 result;
    switch (k) {
    case 0u ... 6u:
    {
        const float t9 = area(shapes[inside(ulong(k), shapes_length)]);
        result = float4(t9, area(shapes[inside(ulong(6u - k), shapes_length)]), 0.0f, 1.0f);
        break;
    }
    case 7u:
    {
        const float t16 = area(Shape{ShapeTag::plane, {.plane = 2.0f}});
        const float t21 = area(known[metal::min(ulong(k - 5u), 4ul)]);
        const float t22 = area(Shape{ShapeTag::tag, {.tag_2 = Kind::light}});
        result = float4(t16, t21, t22, area(Shape{ShapeTag::far, {.far = 21474836480ul}}));
        break;
    }
    case 8u:
    {
        float result_2;
        if (kind == kind_2) {
            result_2 = 1.0f;
        } else {
            result_2 = 0.0f;
        }
        result = float4(float(uint(kind)), float(uint(kind_2)), result_2, 1.0f);
        break;
    }
    case 9u:
    {
        float4 result_3;
        const Optional_Hit t43 = nearest(shapes, shapes_length, 3.0f);
        if (t43.tag == OptionalTag::some) {
            const Hit t47 = t43.some;
            result_3 = float4(t47.distance, float(uint(t47.kind)), 0.0f, 0.0f);
        } else {
            result_3 = float4((-1.0f));
        }
        result = result_3;
        break;
    }
    case 10u:
    {
        float4 result_4;
        if (nearest(shapes, shapes_length, 1000000.0f).tag == OptionalTag::none) {
            result_4 = float4(3.0f);
        } else {
            result_4 = float4(4.0f);
        }
        result = result_4;
        break;
    }
    case 11u:
    {
        float result_5;
        const Optional_float t67 = distance(shapes, shapes_length, 1.0f);
        if (t67.tag == OptionalTag_2::some) {
            result_5 = t67.some;
        } else {
            result_5 = (-5.0f);
        }
        const float t74 = result_5;
        float result_6;
        const Optional_float t76 = distance(shapes, shapes_length, 1000000.0f);
        if (t76.tag == OptionalTag_2::some) {
            result_6 = t76.some;
        } else {
            result_6 = (-5.0f);
        }
        result = float4(t74, result_6, 0.0f, 0.0f);
        break;
    }
    case 12u:
    {
        Shape ball = shapes[inside(0ul, shapes_length)];
        Shape box = shapes[inside(1ul, shapes_length)];
        Shape points = shapes[inside(5ul, shapes_length)];
        Shape other = shapes[inside(2ul, shapes_length)];
        grow(ball);
        grow(box);
        grow(points);
        grow(other);
        const float t103 = area(ball);
        const float t105 = area(box);
        const float t107 = area(points);
        result = float4(t103, t105, t107, area(other));
        break;
    }
    case 13u:
    {
        const uint t112 = steps(0u);
        const uint t114 = steps(3u);
        const uint t117 = steps(k * 100u);
        result = float4(float(t112), float(t114), float(t117), float(steps(1u)));
        break;
    }
    case 14u:
    {
        const uint t123 = jumps(3u);
        const uint t125 = jumps(4u);
        const uint t128 = jumps(k - 8u);
        result = float4(float(t123), float(t125), float(t128), float(jumps(2u)));
        break;
    }
    case 15u:
    {
        const float t136 = signed_(int(uint(int(k)) - uint(115)));
        const float t137 = signed_((-100));
        const float t138 = signed_((-2147483647 - 1));
        result = float4(t136, t137, t138, signed_((-1)));
        break;
    }
    case 16u:
    {
        const float t142 = signed_(0);
        const float t145 = signed_(int(uint(int(k)) - uint(11)));
        const float t146 = signed_(2147483647);
        result = float4(t142, t145, t146, signed_(4));
        break;
    }
    case 17u:
    {
        const float t150 = small(uchar(113));
        const float t151 = small(uchar(66));
        const float t154 = small(uchar(uint(uchar(k)) + uint(uchar(200))));
        result = float4(t150, t151, t154, small(uchar(7)));
        break;
    }
    case 18u:
    {
        const float t158 = wide(1099511627776ul);
        const float t161 = wide(ulong(ulong(ulong(k)) << ulong(45ul)));
        const float t162 = wide(18446744073709551615ul);
        result = float4(t158, t161, t162, wide(2251799813685248ul));
        break;
    }
    case 19u:
    {
        const float t167 = both(true, k > 3u);
        const float t168 = both(true, false);
        const float t170 = both(k > 30u, true);
        result = float4(t167, t168, t170, both(false, false));
        break;
    }
    case 20u:
    {
        const float t177 = level(lights[inside(0ul, lights_length)].level);
        const float t181 = level(lights[inside(1ul, lights_length)].level);
        const float t182 = level(Level::constant_);
        result = float4(t177, t181, t182, level(Level::sample));
        break;
    }
    case 21u:
    {
        const float4 t196 = float4(float(short(lights[inside(0ul, lights_length)].level)), float(short(lights[inside(1ul, lights_length)].level)), 0.0f, 0.0f);
        result = t196;
        break;
    }
    case 22u:
    {
        float result_7;
        device const Optional_float &t200 = lights[inside(0ul, lights_length)].reach;
        if (t200.tag == OptionalTag_2::some) {
            result_7 = t200.some;
        } else {
            result_7 = 9.0f;
        }
        const float t208 = result_7;
        float result_8;
        device const Optional_float &t211 = lights[inside(1ul, lights_length)].reach;
        if (t211.tag == OptionalTag_2::some) {
            result_8 = t211.some;
        } else {
            result_8 = 9.0f;
        }
        result = float4(t208, result_8, 0.0f, 0.0f);
        break;
    }
    case 23u:
    {
        float4 result_9;
        device const Optional_float3 &t224 = lights[inside(1ul, lights_length)].color;
        if (t224.tag == OptionalTag_5::some) {
            result_9 = join_2(float3(t224.some));
        } else {
            result_9 = float4(0.0f);
        }
        result = result_9;
        break;
    }
    case 24u:
    {
        const float t238 = inside_(lights[inside(0ul, lights_length)].shape);
        const float t242 = inside_(lights[inside(1ul, lights_length)].shape);
        const float t243 = inside_(Optional_Shape{OptionalTag_3::none, {}});
        const float t246 = inside_(Optional_Shape{OptionalTag_3::some, shapes[inside(1ul, shapes_length)]});
        result = float4(t238, t242, t243, t246);
        break;
    }
    case 25u:
    {
        float4 result_10;
        if (maybe.tag == OptionalTag_6::some) {
            result_10 = maybe.some;
        } else {
            result_10 = float4((-1.0f));
        }
        result = result_10;
        break;
    }
    case 26u:
    {
        float4 result_11;
        switch (only.tag) {
        case OnlyTag::all:
        {
            result_11 = float4(only.all) * float4(2.0f);
            break;
        }
        case OnlyTag::none_of_them:
        default:
        {
            result_11 = float4((-1.0f));
            break;
        }
        }
        result = result_11;
        break;
    }
    case 27u:
    {
        float4 sum = float4(0.0f);
        ulong i = 0ul;
        while (true) {
            const ulong t278 = i;
            if (t278 < numbers_length) {
                i = t278 + 1ul;
                do {
                    {
                        do {
                            const bool t288 = numbers[inside(t278, numbers_length)].tag == OptionalTag_7::some;
                            if (!t288) {
                                break;
                            }
                            if (!(numbers[inside(t278, numbers_length)].some == uchar(0))) {
                                break;
                            }
                            sum[0] = sum[0] + 1.0f;
                            done = true;
                            break;
                        } while (false);
                        if (done) {
                            done = false;
                            break;
                        }
                    }
                    if (numbers[inside(t278, numbers_length)].tag == OptionalTag_7::some) {
                        sum[1] = sum[1] + float(numbers[inside(t278, numbers_length)].some);
                        break;
                    }
                    if (numbers[inside(t278, numbers_length)].tag == OptionalTag_7::none) {
                        sum[2] = sum[2] + 1.0f;
                        break;
                    }
                } while (false);
                continue;
            }
            break;
        }
        result = sum;
        break;
    }
    case 28u:
    {
        float result_12;
        if (known_2[metal::min(ulong(k - 27u), 2ul)].tag == OptionalTag::none) {
            result_12 = 1.0f;
        } else {
            result_12 = 0.0f;
        }
        result = float4(1.0f, result_12, 1.0f, 0.0f);
        break;
    }
    case 29u:
    {
        float result_13;
        if (shapes[inside(1ul, shapes_length)].tag == ShapeTag::box) {
            result_13 = 1.0f;
        } else {
            result_13 = 0.0f;
        }
        const float t343 = result_13;
        float result_14;
        if (shapes[inside(2ul, shapes_length)].tag == ShapeTag::nothing) {
            result_14 = 1.0f;
        } else {
            result_14 = 0.0f;
        }
        result = float4(t343, result_14, 0.0f, 0.0f);
        break;
    }
    case 30u:
    {
        const float4 t366 = float4(float(saturating(int(uint(int(k)) * uint(100000)), 100000)), float(saturating(int(uint(0) - uint(int(k))), 2147483647)), float(saturating(k, 5u)), float(saturating(k, 4294967295u)));
        result = t366;
        break;
    }
    case 31u:
    {
        const float4 t380 = float4(float(saturating(char(k), char(5))), float(saturating(char(k), char(-5))), float(saturating(char(k), char(3))), float(saturating(uchar(k), uchar(9))));
        result = t380;
        break;
    }
    case 32u:
    {
        const int4 t385 = saturating(int4(100000, (-100000), 7, (-7)), int4(int(uint(int(k)) * uint(1000))));
        result = float4(float(t385[0]), float(t385[1]), float(t385[2]), float(t385[3]));
        break;
    }
    case 33u:
    {
        const long t400 = saturating(long(ulong(long(k)) << ulong(40ul)), long(ulong(long(k)) << ulong(40ul)));
        const long t407 = saturating(long(ulong(long(k)) << ulong(40ul)), long(ulong(0l) - ulong(long(ulong(long(k)) << ulong(40ul)))));
        result = float4(float(t400), float(t407), float(saturating(ulong(k), 3ul)), 0.0f);
        break;
    }
    case 34u:
    {
        result = float4(float(uint(Kind(k - 33u))), 0.0f, 0.0f, 0.0f);
        break;
    }
    case 35u ... 40u:
    {
        result = weigh(packets[inside(ulong(k - 35u), packets_length)]);
        break;
    }
    case 41u ... 46u:
    {
        float4 result_15;
        const Optional_Packet t432 = same(Optional_Packet{OptionalTag_4::some, packets[inside(ulong(k - 41u), packets_length)]});
        anonymous_5 inner;
        do {
            do {
                if (!(t432.tag == OptionalTag_4::some)) {
                    break;
                }
                if (!(t432.some.tag == PacketTag::inner)) {
                    break;
                }
                inner = t432.some.as.inner;
                result_15 = weigh(Packet{PacketTag::inner, {.inner = inner}});
                done_2 = true;
                break;
            } while (false);
            if (done_2) {
                done_2 = false;
                break;
            }
            result_15 = weigh(packets[inside(ulong(46u - k), packets_length)]);
        } while (false);
        result = result_15;
        break;
    }
    case 47u:
    {
        Packet packet = Packet{PacketTag::empty, {}};
        float4 sum_2 = float4(0.0f);
        ulong i_2 = 0ul;
        while (true) {
            const ulong t472 = i_2;
            if (t472 < packets_length) {
                i_2 = t472 + 1ul;
                packet = packets[inside(t472, packets_length)];
                const float4 t480 = sum_2;
                sum_2 = t480 + weigh(packet);
                continue;
            }
            break;
        }
        result = sum_2;
        break;
    }
    default:
    {
        return Optional_float4{OptionalTag_6::none, {}};
    }
    }
    return Optional_float4{OptionalTag_6::some, result};
}

static Optional_float4 color(Between between, device const Shape *shapes, ulong shapes_length, device const Light *lights, ulong lights_length, constant Kind &kind, constant Optional_float4 &maybe, constant Only &only, device const Optional_uchar *numbers, ulong numbers_length, device const Packet *packets, ulong packets_length) {
    bool result;
    if (between.extra.tiny != char(-3)) {
        result = true;
    } else {
        result = !between.extra.on;
    }
    bool result_2;
    if (result) {
        result_2 = true;
    } else {
        result_2 = uchar2(between.extra.pair)[0] != uchar(3);
    }
    bool result_3;
    if (result_2) {
        result_3 = true;
    } else {
        result_3 = uchar2(between.extra.pair)[1] != uchar(250);
    }
    if (result_3) {
        return Optional_float4{OptionalTag_6::some, packed_float4((-99.0f))};
    }
    const Optional_float4 t32 = value(between.which, between.kind, shapes, shapes_length, lights, lights_length, kind, maybe, only, numbers, numbers_length, packets, packets_length);
    return t32;
}

// What the graphics card starts.

struct Corner_2 {
    float2 position [[attribute(0)]];
    float which [[attribute(1)]];
};

struct Between_2 {
    float4 position [[position]];
    uint which [[flat]];
    uint kind [[flat]];
    uint extra_tiny [[flat]];
    uint extra_on [[flat]];
    uint2 extra_pair [[flat]];
};

struct Lengths {
    uint shapes;
    uint lights;
    uint numbers;
    uint packets;
};

// The program stores it like this too.
static_assert(sizeof(Shape) == 32, "Shape is stored in another way");

// The program stores it like this too.
static_assert(sizeof(Light) == 72, "Light is stored in another way");

// The program stores it like this too.
static_assert(sizeof(Optional_float4) == 20, "Optional_float4 is stored in another way");

// The program stores it like this too.
static_assert(sizeof(Only) == 20, "Only is stored in another way");

// The program stores it like this too.
static_assert(sizeof(Optional_uchar) == 2, "Optional_uchar is stored in another way");

// The program stores it like this too.
static_assert(sizeof(Packet) == 12, "Packet is stored in another way");

vertex Between_2 vertex_main(Corner_2 in [[stage_in]], constant Kind &kind [[buffer(0)]]) {
    const Placed placed = place(Corner{in.position, in.which}, kind);
    Between_2 out;
    out.position = placed.position;
    out.which = placed.out.which;
    out.kind = uint(placed.out.kind);
    out.extra_tiny = uint(placed.out.extra.tiny);
    out.extra_on = uint(placed.out.extra.on);
    out.extra_pair = uint2(placed.out.extra.pair);
    return out;
}

fragment float4 fragment_main(Between_2 in [[stage_in]], constant Lengths &lengths [[buffer(3)]], device const Shape *shapes [[buffer(4)]], device const Light *lights [[buffer(5)]], constant Kind &kind [[buffer(0)]], constant Optional_float4 &maybe [[buffer(1)]], constant Only &only [[buffer(2)]], device const Optional_uchar *numbers [[buffer(6)]], device const Packet *packets [[buffer(7)]]) {
    const Optional_float4 color_2 = color(Between{in.which, Kind(in.kind), anonymous{char(in.extra_tiny), bool(in.extra_on), uchar2(in.extra_pair)}}, shapes, lengths.shapes, lights, lengths.lights, kind, maybe, only, numbers, lengths.numbers, packets, lengths.packets);
    if (color_2.tag == OptionalTag_6::none) {
        // Nothing changes at this pixel.
        metal::discard_fragment();
    }
    return color_2.some;
}
