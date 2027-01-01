/* One merge sort for any order: points by x, by y, and by their distance from the origin. */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { long x, y; } Point;
typedef bool Less(const void *, const void *);

static long min(long a, long b) { return a < b ? a : b; }

static void merge(void **from, void **to, long low, long middle, long high, Less *less)
{
    long i = low, j = middle;
    for (long k = low; k < high; k++)
        to[k] = i < middle && (j == high || !less(from[j], from[i])) ? from[i++] : from[j++];
}

static void **merge_sort(void **v, long n, Less *less)
{
    void **from = malloc(n * sizeof *from), **to = malloc(n * sizeof *to);
    memcpy(from, v, n * sizeof *v);
    for (long width = 1; width < n; width *= 2) {
        for (long low = 0; low < n; low += 2 * width)
            merge(from, to, low, min(n, low + width), min(n, low + 2 * width), less);
        void **other = from;
        from = to, to = other;
    }
    free(to);
    return from;
}

static bool by_x(const void *a, const void *b) { return ((const Point *)a)->x < ((const Point *)b)->x; }
static bool by_y(const void *a, const void *b) { return ((const Point *)a)->y < ((const Point *)b)->y; }
static long distance(const Point *p) { return p->x * p->x + p->y * p->y; }
static bool by_distance(const void *a, const void *b) { return distance(a) < distance(b); }

static long seed = 42;
static long next(void) { seed = seed * 16807 % 2147483647; return seed % 20001 - 10000; }

int main(void)
{
    long n = 200000;
    void **points = malloc(n * sizeof *points);
    for (long i = 0; i < n; i++) {
        Point *p = malloc(sizeof *p);
        p->x = next();
        p->y = next();
        points[i] = p;
    }
    Less *orders[] = {by_x, by_y, by_distance};
    for (int k = 0; k < 3; k++) {
        void **sorted = merge_sort(points, n, orders[k]);
        long sum = 0;
        for (long i = 0; i < n; i++) {
            Point *p = sorted[i];
            sum = (sum * 31 + 3 * p->x + p->y + 100000) % 1000000007;
        }
        printf("%ld\n", sum);
        free(sorted);
    }
}
