// Copied to the top of every generated file.
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Where something is in the source: a file, a line and a column.
typedef uint64_t rt_at;
#define RT_AT(file, line, column) ((rt_at)(file) << 48 | (rt_at)(line) << 20 | (rt_at)(column))

// The name of a function in C, which some systems put a '_' in front of.
#define RT_TEXT_(x) #x
#define RT_TEXT(x) RT_TEXT_(x)
#define RT_SYMBOL(name) __asm__(RT_TEXT(__USER_LABEL_PREFIX__) name)

static _Noreturn void rt_panic(const char *message, rt_at at) {
    fflush(stdout);
    fprintf(stderr, "%s:%u:%u: panic: %s\n", rt_files[at >> 48], (uint32_t)(at >> 20 & 0xfffffff),
            (uint32_t)(at & 0xfffff), message);
    exit(1);
}

static inline uint64_t rt_index(uint64_t index, uint64_t length, rt_at at) {
    if (index >= length) {
        char message[96];
        snprintf(message, sizeof message, "there is no item %llu, since the length is %llu",
                 (unsigned long long)index, (unsigned long long)length);
        rt_panic(message, at);
    }
    return index;
}

static inline void rt_check_part(uint64_t start, uint64_t end, uint64_t length, rt_at at) {
    if (start > end || end > length) {
        char message[96];
        snprintf(message, sizeof message, "%llu..%llu is outside a length of %llu",
                 (unsigned long long)start, (unsigned long long)end, (unsigned long long)length);
        rt_panic(message, at);
    }
}

static inline uint64_t rt_range_length(bool in_order, uint64_t length, rt_at at) {
    if (!in_order) rt_panic("this range ends before it starts", at);
    return length;
}

static _Noreturn void rt_panic_text(const uint8_t *text, uint64_t length, rt_at at) {
    char message[1024];
    snprintf(message, sizeof message, "%.*s", (int)(length < 1000 ? length : 1000), (const char *)text);
    rt_panic(message, at);
}

static inline void *rt_aligned(const void *pointer, uint64_t alignment, rt_at at) {
    if ((uintptr_t)pointer % alignment != 0) rt_panic("this pointer isn't aligned for its new type", at);
    return (void *)pointer;
}

// Checked arithmetic for one integer type.
#define RT_INT(T, N, BITS, MIN, MAX)                                                               \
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
        if (__builtin_mul_overflow(a, b, &r)) rt_panic("integer overflow", at);                    \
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
    static inline T rt_shl_##N(T a, uint64_t n, rt_at at) {                                        \
        if (n >= BITS) rt_panic("shift by too many bits", at);                                     \
        return (T)((uint64_t)a << n);                                                              \
    }                                                                                              \
    static inline T rt_shr_##N(T a, uint64_t n, rt_at at) {                                        \
        if (n >= BITS) rt_panic("shift by too many bits", at);                                     \
        return (T)(a >> n);                                                                        \
    }                                                                                              \
    static inline T rt_from_signed_##N(int64_t a, rt_at at) {                                      \
        if (a < 0 ? a < (int64_t)MIN : (uint64_t)a > (uint64_t)MAX)                                \
            rt_panic("the number doesn't fit in " #N, at);                                         \
        return (T)a;                                                                               \
    }                                                                                              \
    static inline T rt_from_unsigned_##N(uint64_t a, rt_at at) {                                   \
        if (a > (uint64_t)MAX) rt_panic("the number doesn't fit in " #N, at);                      \
        return (T)a;                                                                               \
    }                                                                                              \
    static inline T rt_from_float_##N(double a, rt_at at) {                                        \
        /* MAX + 1 is a power of two, so it is exact as a double. NaN fails too. */                \
        double whole = __builtin_trunc(a);                                                         \
        if (!(whole >= (double)MIN && whole < (double)(MAX / 2 + 1) * 2.0))                        \
            rt_panic("the number doesn't fit in " #N, at);                                         \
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

// Writes as few digits as it takes to read back the same number. `to` needs room
// for 32 bytes. Returns how many were used.
static uint64_t rt_float_text(uint8_t *to, double value, bool is_f32) {
    char text[32], *out = (char *)to;
    if (!__builtin_isfinite(value)) {
        const char *name = value != value ? "nan" : value > 0 ? "inf" : "-inf";
        memcpy(to, name, strlen(name));
        return strlen(name);
    }
    for (int digits = 0; digits <= 16; digits++) {
        snprintf(text, sizeof text, "%.*e", digits, value);
        if (is_f32 ? strtof(text, NULL) == (float)value : strtod(text, NULL) == value) break;
    }
    // `text` is now like `-1.25e+03`. Take it apart.
    char digits[20];
    int count = 0;
    const char *next = text;
    if (*next == '-') *out++ = *next++;
    for (; *next != 'e'; next++) {
        if (*next != '.') digits[count++] = *next;
    }
    int exponent = atoi(next + 1);
    if (exponent < -5 || exponent > 20) {
        *out++ = digits[0];
        if (count > 1) *out++ = '.';
        for (int i = 1; i < count; i++) *out++ = digits[i];
        out += snprintf(out, 6, "e%d", exponent);
    } else {
        if (exponent < 0) *out++ = '0';
        for (int i = exponent < 0 ? exponent + 1 : 0; i < count || i <= exponent; i++) {
            if (i == exponent + 1) *out++ = '.';
            *out++ = i >= 0 && i < count ? digits[i] : '0';
        }
    }
    return (uint64_t)(out - (char *)to);
}
static void rt_print_float(double value, bool is_f32) {
    uint8_t text[32];
    rt_print_bytes(text, rt_float_text(text, value, is_f32));
}
static void rt_print_f64(double value) { rt_print_float(value, false); }
static void rt_print_f32(float value) { rt_print_float(value, true); }

// ---- Used by the standard library ----

// Every type is aligned to at most 8 bytes, which malloc always gives.
static inline uint32_t rt_bits_f32(float x) { uint32_t y; memcpy(&y, &x, 4); return y; }
static inline uint64_t rt_bits_f64(double x) { uint64_t y; memcpy(&y, &x, 8); return y; }
static inline float rt_f32_from_bits(uint32_t x) { float y; memcpy(&y, &x, 4); return y; }
static inline double rt_f64_from_bits(uint64_t x) { double y; memcpy(&y, &x, 8); return y; }

static uint8_t *rt_allocated(uint8_t *memory) {
    if (!memory) {
        fflush(stdout);
        fprintf(stderr, "out of memory\n");
        exit(1);
    }
    return memory;
}
// The alignment is a power of 2.
static uint8_t *rt_alloc(uint64_t size, uint64_t alignment) {
    uint8_t *memory = NULL;
    if (alignment <= _Alignof(max_align_t)) {
        memory = malloc(size ? size : 1);
    } else if (size <= UINT64_MAX - alignment) {
        // The size has to be a multiple of the alignment, and not 0.
        memory = aligned_alloc(alignment, (size ? size + alignment - 1 : alignment) / alignment * alignment);
    }
    return rt_allocated(memory);
}
// Only for memory that wasn't given a larger alignment than `malloc` has.
static uint8_t *rt_realloc(uint8_t *memory, uint64_t size) { return rt_allocated(realloc(memory, size ? size : 1)); }
static void rt_free(uint8_t *memory) { free(memory); }

static void rt_write(bool to_stderr, const uint8_t *bytes, uint64_t length) {
    // Keep what the two print in order.
    if (to_stderr) fflush(stdout);
    if (length) fwrite(bytes, 1, length, to_stderr ? stderr : stdout);
}

// The text has to be a valid number already.
static const char *rt_c_string(const uint8_t *text, uint64_t length) {
    char *copy = (char *)rt_alloc(length + 1, 1);
    if (length) memcpy(copy, text, length);
    copy[length] = 0;
    return copy;
}
static double rt_parse_f64(const uint8_t *text, uint64_t length) {
    const char *copy = rt_c_string(text, length);
    double value = strtod(copy, NULL);
    free((void *)copy);
    return value;
}
static float rt_parse_f32(const uint8_t *text, uint64_t length) {
    const char *copy = rt_c_string(text, length);
    float value = strtof(copy, NULL);
    free((void *)copy);
    return value;
}
