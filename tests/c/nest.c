#include <stdint.h>
#include <stdlib.h>

typedef struct { float x, y; } Place;
typedef struct { Place place; int32_t eggs; } Nest;

// This one is written in Omen.
void egg_laid(int32_t eggs);

Nest *nest_open(Place place) {
    Nest *nest = malloc(sizeof *nest);
    if (nest) *nest = (Nest){ place, 0 };
    return nest;
}
void nest_lay(Nest *nest) { egg_laid(++nest->eggs); }
Place nest_place(const Nest *nest) { return nest->place; }
void nest_close(Nest *nest) { free(nest); }
