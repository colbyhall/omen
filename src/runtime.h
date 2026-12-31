// Copied to the top of every generated file.
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef __int128 rt_i128;
typedef unsigned __int128 rt_u128;
#define RT_U128(high, low) ((rt_u128)UINT64_C(high) << 64 | UINT64_C(low))
#define RT_U128_MAX (~(rt_u128)0)
#define RT_I128_MAX ((rt_i128)(RT_U128_MAX >> 1))
#define RT_I128_MIN (-RT_I128_MAX - 1)

// Where something is in the source: a file, a line and a column.
typedef uint64_t rt_at;
#define RT_AT(file, line, column) ((rt_at)(file) << 48 | (rt_at)(line) << 20 | (rt_at)(column))

// The name of a function in C, which some systems put a '_' in front of.
#define RT_TEXT_(x) #x
#define RT_TEXT(x) RT_TEXT_(x)
#define RT_SYMBOL(name) __asm__(RT_TEXT(__USER_LABEL_PREFIX__) name)

// These call the functions in std/panic.omen.
static _Noreturn void rt_panic_text(const uint8_t *text, uint64_t length, rt_at at);
static _Noreturn void rt_panic_index(uint64_t index, uint64_t length, rt_at at);
static _Noreturn void rt_panic_part(uint64_t start, uint64_t end, uint64_t length, rt_at at);
#define RT_PLACE(at)                                                                               \
    (const uint8_t *)rt_files[at >> 48], (uint32_t)(at >> 20 & 0xfffffff), (uint32_t)(at & 0xfffff)
// Only for text that is written out.
#define rt_panic(message, at) rt_panic_text((const uint8_t *)message, sizeof message - 1, at)

static inline uint64_t rt_index(uint64_t index, uint64_t length, rt_at at) {
    if (index >= length) rt_panic_index(index, length, at);
    return index;
}

static inline void rt_check_part(uint64_t start, uint64_t end, uint64_t length, rt_at at) {
    if (start > end || end > length) rt_panic_part(start, end, length, at);
}

static inline uint64_t rt_range_length(bool in_order, uint64_t length, rt_at at) {
    if (!in_order) rt_panic("this range ends before it starts", at);
    return length;
}

static inline uint64_t rt_range_length_128(bool in_order, rt_u128 length, rt_at at) {
    if (!in_order) rt_panic("this range ends before it starts", at);
    if (length > UINT64_MAX) rt_panic("this range is too long", at);
    return (uint64_t)length;
}

static inline void *rt_aligned(const void *pointer, uint64_t alignment, rt_at at) {
    if ((uintptr_t)pointer % alignment != 0) rt_panic("this pointer isn't aligned for its new type", at);
    return (void *)pointer;
}

#define RT_MUL(a, b, r) __builtin_mul_overflow(a, b, r)

// The builtin needs a function that gcc's library doesn't have.
static inline bool rt_mul_overflow_i128(rt_i128 a, rt_i128 b, rt_i128 *r) {
    bool is_negative = (a < 0) != (b < 0);
    rt_u128 size;
    bool overflow = __builtin_mul_overflow(a < 0 ? -(rt_u128)a : (rt_u128)a, b < 0 ? -(rt_u128)b : (rt_u128)b, &size);
    *r = (rt_i128)(is_negative ? -size : size);
    return overflow || size > (rt_u128)RT_I128_MAX + is_negative;
}

// Checked arithmetic for one integer type.
#define RT_INT(T, N, BITS, MIN, MAX, MUL)                                                          \
    static inline T rt_add_##N(T a, T b, rt_at at) {                                               \
        T r;                                                                                       \
        if (__builtin_add_overflow(a, b, &r)) rt_panic("integer overflow", at);                    \
        return r;                                                                                  \
    }                                                                                              \
    static inline T rt_sub_##N(T a, T b, rt_at at) {                                               \
        T r;                                                                                       \
        if (__builtin_sub_overflow(a, b, &r)) rt_panic("integer overflow", at);                    \
        return r;                                                                                  \
    }                                                                                              \
    static inline T rt_mul_##N(T a, T b, rt_at at) {                                               \
        T r;                                                                                       \
        if (MUL(a, b, &r)) rt_panic("integer overflow", at);                    \
        return r;                                                                                  \
    }                                                                                              \
    static inline T rt_div_##N(T a, T b, rt_at at) {                                               \
        if (b == 0) rt_panic("division by zero", at);                                              \
        if (MIN != 0 && a == MIN && b == (T)-1) rt_panic("integer overflow", at);                  \
        return (T)(a / b);                                                                         \
    }                                                                                              \
    static inline T rt_rem_##N(T a, T b, rt_at at) {                                               \
        if (b == 0) rt_panic("division by zero", at);                                              \
        if (MIN != 0 && b == (T)-1) return 0;                                                      \
        return (T)(a % b);                                                                         \
    }                                                                                              \
    static inline T rt_addwrap_##N(T a, T b) { T r; (void)__builtin_add_overflow(a, b, &r); return r; } \
    static inline T rt_subwrap_##N(T a, T b) { T r; (void)__builtin_sub_overflow(a, b, &r); return r; } \
    static inline T rt_mulwrap_##N(T a, T b) { T r; (void)MUL(a, b, &r); return r; } \
    static inline T rt_addsat_##N(T a, T b) {                                                      \
        T r;                                                                                       \
        return !__builtin_add_overflow(a, b, &r) ? r : b < 0 ? MIN : MAX;                          \
    }                                                                                              \
    static inline T rt_subsat_##N(T a, T b) {                                                      \
        T r;                                                                                       \
        return !__builtin_sub_overflow(a, b, &r) ? r : b < 0 ? MAX : MIN;                          \
    }                                                                                              \
    static inline T rt_mulsat_##N(T a, T b) {                                                      \
        T r;                                                                                       \
        return !MUL(a, b, &r) ? r : (a < 0) != (b < 0) ? MIN : MAX;             \
    }                                                                                              \
    static inline T rt_shl_##N(T a, rt_u128 n, rt_at at) {                                         \
        if (n >= BITS) rt_panic("shift by too many bits", at);                                     \
        return (T)((rt_u128)a << n);                                                               \
    }                                                                                              \
    static inline T rt_shr_##N(T a, rt_u128 n, rt_at at) {                                         \
        if (n >= BITS) rt_panic("shift by too many bits", at);                                     \
        return (T)(a >> n);                                                                        \
    }                                                                                              \
    static inline T rt_from_signed_##N(rt_i128 a, rt_at at) {                                      \
        if (a < 0 ? a < (rt_i128)MIN : (rt_u128)a > (rt_u128)MAX)                                  \
            rt_panic("the number doesn't fit in " #N, at);                                         \
        return (T)a;                                                                               \
    }                                                                                              \
    static inline T rt_from_unsigned_##N(rt_u128 a, rt_at at) {                                    \
        if (a > (rt_u128)MAX) rt_panic("the number doesn't fit in " #N, at);                       \
        return (T)a;                                                                               \
    }                                                                                              \
    static inline T rt_from_float_##N(double a, rt_at at) {                                        \
        /* MAX + 1 is a power of two, so it is exact as a double. NaN fails too. */                \
        double whole = __builtin_trunc(a);                                                         \
        if (!(whole >= (double)MIN && whole < (double)(MAX / 2 + 1) * 2.0))                        \
            rt_panic("the number doesn't fit in " #N, at);                                         \
        return (T)whole;                                                                           \
    }

RT_INT(int8_t, i8, 8, INT8_MIN, INT8_MAX, RT_MUL)
RT_INT(int16_t, i16, 16, INT16_MIN, INT16_MAX, RT_MUL)
RT_INT(int32_t, i32, 32, INT32_MIN, INT32_MAX, RT_MUL)
RT_INT(int64_t, i64, 64, INT64_MIN, INT64_MAX, RT_MUL)
RT_INT(int64_t, isize, 64, INT64_MIN, INT64_MAX, RT_MUL)
RT_INT(uint8_t, u8, 8, 0, UINT8_MAX, RT_MUL)
RT_INT(uint16_t, u16, 16, 0, UINT16_MAX, RT_MUL)
RT_INT(uint32_t, u32, 32, 0, UINT32_MAX, RT_MUL)
RT_INT(uint64_t, u64, 64, 0, UINT64_MAX, RT_MUL)
RT_INT(uint64_t, usize, 64, 0, UINT64_MAX, RT_MUL)
RT_INT(rt_i128, i128, 128, RT_I128_MIN, RT_I128_MAX, rt_mul_overflow_i128)
RT_INT(rt_u128, u128, 128, 0, RT_U128_MAX, RT_MUL)

// Fills something that has no value yet, so that using it by mistake is easier to notice.
#define RT_UNDEFINED(place) __builtin_memset(&(place), 0xaa, sizeof(place))

// The same bits as another type, for '@bitCast'.
static inline uint32_t rt_bits_f32(float x) { uint32_t y; memcpy(&y, &x, 4); return y; }
static inline uint64_t rt_bits_f64(double x) { uint64_t y; memcpy(&y, &x, 8); return y; }
static inline float rt_f32_from_bits(uint32_t x) { float y; memcpy(&y, &x, 4); return y; }
static inline double rt_f64_from_bits(uint64_t x) { double y; memcpy(&y, &x, 8); return y; }
