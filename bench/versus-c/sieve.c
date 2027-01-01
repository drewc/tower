/* The primes below n: cross out all multiples. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static long primes(long n)
{
    unsigned char *prime = malloc(n);
    long count = 0;
    memset(prime, 1, n);
    for (long p = 2; p * p <= n; p++)
        if (prime[p])
            for (long k = p * p; k < n; k += p) prime[k] = 0;
    for (long k = 2; k < n; k++) count += prime[k];
    free(prime);
    return count;
}

int main(void)
{
    long same = 0;
    for (int k = 0; k < 100; k++) same += primes(200000);
    printf("%ld\n", same ? primes(10000000) : 0);
}
