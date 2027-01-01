/* r = a x + b y for whole vectors, and the dot product of r and x; again and again. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static void combine(double *restrict r, double a, const double *restrict x, double b, const double *restrict y, long n)
{
    for (long i = 0; i < n; i++) r[i] = a * x[i] + b * y[i];
}

static double dot(const double *x, const double *y, long n)
{
    double sum = 0;
    for (long i = 0; i < n; i++) sum += x[i] * y[i];
    return sum;
}

static double *ramp(long n, double step)
{
    double *v = malloc(n * sizeof *v);
    for (long i = 0; i < n; i++) v[i] = step * i;
    return v;
}

int main(void)
{
    long n = 1000;
    double *x = ramp(n, 0.001), *y = ramp(n, -0.0005), *r = malloc(n * sizeof *r), a = 0.5;
    for (int k = 0; k < 60000; k++) {
        combine(r, a, x, 0.25, y, n);
        a = dot(r, x, n) / dot(x, x, n);
    }
    printf("%.0f.0\n", round(1e6 * a));
}
