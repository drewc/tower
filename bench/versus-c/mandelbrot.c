/* How many points of a grid stay near the origin for 200 rounds of z = z^2 + c? */
#include <stdbool.h>
#include <stdio.h>

static bool stays(double cx, double cy)
{
    double x = 0, y = 0;
    for (int k = 0; k < 200; k++) {
        double xx = x * x, yy = y * y;
        if (xx + yy > 4) return false;
        y = 2 * x * y + cy;
        x = xx - yy + cx;
    }
    return true;
}

int main(void)
{
    int n = 700, total = 0;
    double step = 3.0 / n;
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++) total += stays(step * j - 2, step * i - 1.5);
    printf("%d\n", total);
}
