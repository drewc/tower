/* The product of two square matrices, stored row by row. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static double *matmul(const double *a, const double *b, long n)
{
    double *restrict c = calloc(n * n, sizeof *c);
    for (long i = 0; i < n; i++)
        for (long k = 0; k < n; k++) {
            double x = a[i * n + k];
            for (long j = 0; j < n; j++) c[i * n + j] += x * b[k * n + j];
        }
    return c;
}

int main(void)
{
    long n = 500;
    double *a = malloc(n * n * sizeof *a), *b = malloc(n * n * sizeof *b), trace = 0;
    for (long i = 0; i < n; i++)
        for (long j = 0; j < n; j++) {
            a[i * n + j] = 1.0 / (i + j + 1);
            b[i * n + j] = i - j;
        }
    double *c = matmul(a, b, n);
    for (long i = 0; i < n; i++) trace += c[i * (n + 1)];
    printf("%.0f.0\n", round(1e6 * trace));
}
