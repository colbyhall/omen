// A library that needs the C library, for static.omen.
#include <ctype.h>
#include <stdlib.h>

// The system has a function with this name too, but this one comes first.
int ffs(int number) { return number * 100; }

int shout(int letter) { return getenv("there is no such name") ? 0 : toupper(letter); }

int own_ffs(int number) { return ffs(number); }
