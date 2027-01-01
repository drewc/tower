/* Heat spreads over a plate: each point becomes the mean of itself and its four neighbours. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static void spread(double *restrict new, const double *restrict old, long n)
{
    for (long i = 1; i < n - 1; i++)
        for (long j = 1; j < n - 1; j++) {
            long at = i * n + j;
            new[at] = 0.2 * (old[at] + old[at - 1] + old[at + 1] + old[at - n] + old[at + n]);
        }
}

static double *plate(long n)             /* hot on one side */
{
    double *p = calloc(n * n, sizeof *p);
    for (long i = 0; i < n; i++) p[i] = 100;
    return p;
}

int main(void)
{
    long n = 256;
    double *a = plate(n), *b = plate(n);
    for (int k = 0; k < 800; k++) spread(b, a, n), spread(a, b, n);
    printf("%.0f.0\n", round(1e6 * a[10 * n + 100]));
}
