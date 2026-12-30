// Copied to the top of every generated file.
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static _Noreturn void rt_panic(const char *message, uint32_t line, uint32_t column) {
    fflush(stdout);
    fprintf(stderr, "%s:%u:%u: panic: %s\n", rt_file, line, column, message);
    exit(1);
}

static inline uint64_t rt_index(uint64_t index, uint64_t length, uint32_t line, uint32_t column) {
    if (index >= length) {
        char message[96];
        snprintf(message, sizeof message, "there is no item %llu, since the length is %llu",
                 (unsigned long long)index, (unsigned long long)length);
        rt_panic(message, line, column);
    }
    return index;
}

static inline void rt_check_part(uint64_t start, uint64_t end, uint64_t length, uint32_t line, uint32_t column) {
    if (start > end || end > length) {
        char message[96];
        snprintf(message, sizeof message, "%llu..%llu is outside a length of %llu",
                 (unsigned long long)start, (unsigned long long)end, (unsigned long long)length);
        rt_panic(message, line, column);
    }
}

static inline uint64_t rt_range_length(bool in_order, uint64_t length, uint32_t line, uint32_t column) {
    if (!in_order) rt_panic("this range ends before it starts", line, column);
    return length;
}

// Checked arithmetic for one integer type. `at` stands for a line and a column.
#define RT_INT(T, N, BITS, MIN, MAX)                                                               \
    static inline T rt_add_##N(T a, T b, uint32_t line, uint32_t column) {                         \
        T r;                                                                                       \
        if (__builtin_add_overflow(a, b, &r)) rt_panic("integer overflow", line, column);          \
        return r;                                                                                  \
    }                                                                                              \
    static inline T rt_sub_##N(T a, T b, uint32_t line, uint32_t column) {                         \
        T r;                                                                                       \
        if (__builtin_sub_overflow(a, b, &r)) rt_panic("integer overflow", line, column);          \
        return r;                                                                                  \
    }                                                                                              \
    static inline T rt_mul_##N(T a, T b, uint32_t line, uint32_t column) {                         \
        T r;                                                                                       \
        if (__builtin_mul_overflow(a, b, &r)) rt_panic("integer overflow", line, column);          \
        return r;                                                                                  \
    }                                                                                              \
    static inline T rt_div_##N(T a, T b, uint32_t line, uint32_t column) {                         \
        if (b == 0) rt_panic("division by zero", line, column);                                    \
        if (MIN != 0 && a == MIN && b == (T)-1) rt_panic("integer overflow", line, column);        \
        return (T)(a / b);                                                                         \
    }                                                                                              \
    static inline T rt_rem_##N(T a, T b, uint32_t line, uint32_t column) {                         \
        if (b == 0) rt_panic("division by zero", line, column);                                    \
        if (MIN != 0 && b == (T)-1) return 0;                                                      \
        return (T)(a % b);                                                                         \
    }                                                                                              \
    static inline T rt_addwrap_##N(T a, T b) { T r; (void)__builtin_add_overflow(a, b, &r); return r; } \
    static inline T rt_subwrap_##N(T a, T b) { T r; (void)__builtin_sub_overflow(a, b, &r); return r; } \
    static inline T rt_mulwrap_##N(T a, T b) { T r; (void)__builtin_mul_overflow(a, b, &r); return r; } \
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
        return !__builtin_mul_overflow(a, b, &r) ? r : (a < 0) != (b < 0) ? MIN : MAX;             \
    }                                                                                              \
    static inline T rt_shl_##N(T a, uint64_t n, uint32_t line, uint32_t column) {                  \
        if (n >= BITS) rt_panic("shift by too many bits", line, column);                           \
        return (T)((uint64_t)a << n);                                                              \
    }                                                                                              \
    static inline T rt_shr_##N(T a, uint64_t n, uint32_t line, uint32_t column) {                  \
        if (n >= BITS) rt_panic("shift by too many bits", line, column);                           \
        return (T)(a >> n);                                                                        \
    }                                                                                              \
    static inline T rt_from_signed_##N(int64_t a, uint32_t line, uint32_t column) {                \
        if (a < 0 ? a < (int64_t)MIN : (uint64_t)a > (uint64_t)MAX)                                \
            rt_panic("the number doesn't fit in " #N, line, column);                               \
        return (T)a;                                                                               \
    }                                                                                              \
    static inline T rt_from_unsigned_##N(uint64_t a, uint32_t line, uint32_t column) {             \
        if (a > (uint64_t)MAX) rt_panic("the number doesn't fit in " #N, line, column);            \
        return (T)a;                                                                               \
    }                                                                                              \
    static inline T rt_from_float_##N(double a, uint32_t line, uint32_t column) {                  \
        /* MAX + 1 is a power of two, so it is exact as a double. NaN fails too. */                \
        double whole = __builtin_trunc(a);                                                         \
        if (!(whole >= (double)MIN && whole < (double)(MAX / 2 + 1) * 2.0))                        \
            rt_panic("the number doesn't fit in " #N, line, column);                               \
        return (T)whole;                                                                           \
    }

RT_INT(int8_t, i8, 8, INT8_MIN, INT8_MAX)
RT_INT(int16_t, i16, 16, INT16_MIN, INT16_MAX)
RT_INT(int32_t, i32, 32, INT32_MIN, INT32_MAX)
RT_INT(int64_t, i64, 64, INT64_MIN, INT64_MAX)
RT_INT(int64_t, isize, 64, INT64_MIN, INT64_MAX)
RT_INT(uint8_t, u8, 8, 0, UINT8_MAX)
RT_INT(uint16_t, u16, 16, 0, UINT16_MAX)
RT_INT(uint32_t, u32, 32, 0, UINT32_MAX)
RT_INT(uint64_t, u64, 64, 0, UINT64_MAX)
RT_INT(uint64_t, usize, 64, 0, UINT64_MAX)

static void rt_print_signed(int64_t value) { printf("%lld\n", (long long)value); }
static void rt_print_unsigned(uint64_t value) { printf("%llu\n", (unsigned long long)value); }
static void rt_print_bytes(const uint8_t *bytes, uint64_t length) {
    fwrite(bytes, 1, length, stdout);
    putchar('\n');
}
static void rt_print_bool(bool value) { puts(value ? "true" : "false"); }

// Prints as few digits as it takes to read back the same number.
static void rt_print_f64(double value) {
    char text[64];
    for (int digits = 1; digits <= 17; digits++) {
        snprintf(text, sizeof text, "%.*g", digits, value);
        if (strtod(text, NULL) == value) break;
    }
    puts(text);
}
static void rt_print_f32(float value) {
    char text[64];
    for (int digits = 1; digits <= 9; digits++) {
        snprintf(text, sizeof text, "%.*g", digits, (double)value);
        if (strtof(text, NULL) == value) break;
    }
    puts(text);
}
