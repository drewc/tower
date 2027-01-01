/* Sort an array of long in place. */
#include <stdio.h>
#include <stdlib.h>

static void sort(long *v, long low, long high)
{
    if (low >= high) return;
    long pivot = v[(low + high) / 2], i = low, j = high;
    for (;;) {
        while (v[i] < pivot) i++;
        while (v[j] > pivot) j--;
        if (i >= j) break;
        long x = v[i];
        v[i++] = v[j];
        v[j--] = x;
    }
    sort(v, low, i == j ? i - 1 : j);
    sort(v, i == j ? i + 1 : i, high);
}

int main(void)
{
    long n = 1500000, x = 42, sum = 0, *v = malloc(n * sizeof *v);
    for (long i = 0; i < n; i++, x = x * 16807 % 2147483647) v[i] = x;
    sort(v, 0, n - 1);
    for (long i = 0; i < n; i++) sum = (sum * 31 + v[i]) % 1000000007;   /* depends on the order */
    printf("%ld\n", sum);
}
