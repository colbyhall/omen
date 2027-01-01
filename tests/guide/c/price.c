#include <stdio.h>

void show_price(const char *name, double price) {
    printf("%s: %.2f\n", name, price);
    fflush(stdout);
}
