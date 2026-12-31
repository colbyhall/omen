#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Everything here is also declared in main.omen.

typedef struct { uint8_t kind; double x; float y; } Point;
typedef struct { int64_t a, b, c, d; } Big;
typedef enum { RED, GREEN = 5, BLUE } Color;
typedef struct Counter Counter;
struct Counter { int32_t count; void (*changed)(void *user, int32_t count); void *user; };

Point point_flip(Point p) { return (Point){ (uint8_t)(p.kind + 1), -p.x, p.y * 2 }; }
void point_move(Point *p, double by) { p->x += by; }
Big big_reverse(Big b) { return (Big){ b.d, b.c, b.b, b.a }; }
Color color_next(Color c) { return c == RED ? GREEN : c == GREEN ? BLUE : RED; }

typedef struct { Color main; struct { int64_t size; Color color; } edge; } Style;
Style style_swap(Style s) {
    Color c = s.main;
    s.main = s.edge.color;
    s.edge.color = c;
    return s;
}

int8_t mixed(int8_t a, uint16_t b, float c, double d, bool e, uint64_t f) {
    return a == -1 && b == 65535 && c == 0.5f && d == 0.1 && e && f == UINT64_MAX ? -7 : 0;
}

Counter *counter_open(void (*changed)(void *, int32_t), void *user) {
    Counter *counter = malloc(sizeof *counter);
    *counter = (Counter){ 0, changed, user };
    return counter;
}
void counter_add(Counter *counter, int32_t n) {
    counter->count += n;
    if (counter->changed) counter->changed(counter->user, counter->count);
}
void counter_close(Counter *counter) { free(counter); }

const char *find(const char *text, char c) { return strchr(text, c); }

typedef int32_t (*Operation)(int32_t, int32_t);
static int32_t add(int32_t a, int32_t b) { return a + b; }
Operation operation(char name) { return name == '+' ? add : NULL; }

// Bits 0, 1 and 8 to 15 mean something to the caller, and bit 31 doesn't.
uint32_t options_next(uint32_t options) { return (options ^ 3) + 0x100 | 0x80000000; }
uint32_t options_call(uint32_t (*change)(uint32_t), uint32_t options) { return change(options); }

void say(const char *text) {
    puts(text);
    fflush(stdout);
}

// These are in main.omen.
int64_t add_score(uint8_t player, int32_t points);
int64_t omen_big_sum(Big b);
Point point_make(uint8_t kind, double x);
const char *color_name(Color color);
bool inside_a_type(const int32_t *value);

// One bit for each that is right.
int32_t call_back(void) {
    int32_t some = 1;
    Point p = point_make(200, 2.5);
    return (add_score(3, -2) == 14) << 0
        | (omen_big_sum((Big){ 1, 2, 3, -10 }) == -4) << 1
        | (p.kind == 200 && p.x == 2.5 && p.y == 0.5f) << 2
        | (strcmp(color_name(BLUE), "blue") == 0) << 3
        | inside_a_type(NULL) << 4
        | !inside_a_type(&some) << 5;
}
