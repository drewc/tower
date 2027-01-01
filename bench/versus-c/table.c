/* A hash table with numbers as keys, open addressing: how often does each number occur? */
#include <stdio.h>
#include <stdlib.h>

enum { SIZE = 262144 };                  /* a power of 2 */

static void count(long *keys, long *counts, long key)
{
    for (long i = key * 40503 % SIZE;; i = (i + 1) % SIZE) {
        if (keys[i] == key) { counts[i]++; return; }
        if (keys[i] < 0) { keys[i] = key; counts[i] = 1; return; }
    }
}

int main(void)
{
    long *keys = malloc(SIZE * sizeof *keys), *counts = calloc(SIZE, sizeof *counts), x = 42, different = 0, most = 0;
    for (long i = 0; i < SIZE; i++) keys[i] = -1;
    for (long k = 0; k < 5000000; k++, x = x * 16807 % 2147483647) count(keys, counts, x % 150001);
    for (long i = 0; i < SIZE; i++) {
        if (keys[i] >= 0) different++;
        if (counts[i] > most) most = counts[i];
    }
    printf("(%ld %ld)\n", different, most);
}
