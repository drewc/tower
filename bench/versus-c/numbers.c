/* Read all numbers in a text: how many are there, and what is their sum? */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

static bool is_digit(unsigned char c) { return '0' <= c && c <= '9'; }

static long numbers(const unsigned char *text, long end, long *sum)
{
    long count = 0;
    *sum = 0;
    for (long i = 0; i < end;) {
        if (is_digit(text[i])) {
            long n = 0;
            while (i < end && is_digit(text[i])) n = 10 * n + (text[i++] - '0');
            count++;
            *sum += n;
        } else {
            i++;
        }
    }
    return count;
}

int main(void)
{
    long n = 100000, x = 42, end = 0, sum;
    unsigned char *text = malloc(n * 12);
    for (long k = 0; k < n; k++, x = x * 16807 % 2147483647)
        end += sprintf((char *)text + end, "%ld%c", x / (k % 2 == 0 ? 1 : 100000), k % 10 == 9 ? '\n' : ' ');
    long count = 0;
    for (int k = 0; k < 101; k++) count += numbers(text, end, &sum);
    printf("(%ld %ld)\n", count / 101, sum);
}
