/* The longest of all Collatz sequences that start below n, on all cores: threads that take the next part until there is none. */
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <unistd.h>

enum { SIZE = 5000, N = 6000001 };

static atomic_long next = 1;
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static long longest;

static long steps(long n)
{
    long k = 0;
    for (; n != 1; k++) n = n % 2 == 0 ? n / 2 : 3 * n + 1;
    return k;
}

static void *work(void *unused)
{
    long most = 0, from;
    while ((from = atomic_fetch_add(&next, SIZE)) < N)
        for (long n = from; n < from + SIZE && n < N; n++) {
            long k = steps(n);
            if (k > most) most = k;
        }
    pthread_mutex_lock(&mutex);
    if (most > longest) longest = most;
    pthread_mutex_unlock(&mutex);
    return unused;
}

int main(void)
{
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    pthread_t threads[cores];
    for (long i = 0; i < cores; i++) pthread_create(&threads[i], NULL, work, NULL);
    for (long i = 0; i < cores; i++) pthread_join(threads[i], NULL);
    printf("%ld\n", longest);
}
