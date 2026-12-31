// For structs.omen.
#include <stdint.h>

typedef struct { float x, y, z; } Three;
typedef struct { double a, b, c, d; } Four;
typedef struct { float x; int32_t n; double y; } Mixed;
typedef struct { uint8_t a; int16_t b; } Small;
typedef struct { int64_t a; uint8_t b; } Long;
typedef struct { int64_t a; Three inner; int8_t b; } Large;
typedef struct { unsigned __int128 n; } Wide;

Three three(Three t, float by) { return (Three){ t.z * by, t.y * by, t.x * by }; }
Four four(int32_t by, Four f) { return (Four){ f.d * by, f.c * by, f.b * by, f.a * by }; }
Mixed mixed(Mixed a, Mixed b) { return (Mixed){ a.x + b.x, a.n + b.n, a.y + b.y }; }
Small small(Small a, Small b) { return (Small){ a.a + b.a, a.b + b.b }; }
Long long_two(Long l) { return (Long){ l.b, (uint8_t)-l.a }; }

Large large(uint8_t more, Large l, double half) {
    return (Large){ l.a + more, { l.inner.z, l.inner.y + half, l.inner.x }, -l.b };
}

Wide wide(int32_t one, Wide w, unsigned __int128 other) { return (Wide){ w.n + one + (other >> 70) }; }

int64_t many(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, Long f, int64_t g, int64_t h, Long i, int8_t j, int16_t k, float l) {
    return a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f.a + 7 * f.b + 8 * g + 9 * h + 10 * i.a + 11 * i.b + 12 * j + 13 * k + 14 * l;
}

double many_floats(double a, double b, double c, double d, double e, double f, double g, Three h, double i, Four j, float k) {
    return a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h.x + 9 * h.y + 10 * h.z + 11 * i + 12 * j.a + 13 * j.b + 14 * j.c + 15 * j.d + 16 * k;
}

Large call_back(Large (*f)(Large), Large l) { return f(l); }

extern Long from_c(int32_t, Three, Large, Long, Mixed, Small);
Long call_omen(void) {
    return from_c(1, (Three){ 2, 3, 4 }, (Large){ 5, { 6, 7, 8 }, 9 }, (Long){ 10, 11 }, (Mixed){ 12, 13, 14 }, (Small){ 15, 16 });
}
