/* Seven bodies that attract each other. */
#include <math.h>
#include <stdio.h>

typedef struct { double x, y, z, u, v, w, mass; } Body;
enum { N = 7 };

static void step(Body *bodies, double dt)
{
    for (int i = 0; i < N; i++)
        for (int j = i + 1; j < N; j++) {
            Body *a = &bodies[i], *b = &bodies[j];
            double dx = a->x - b->x, dy = a->y - b->y, dz = a->z - b->z;
            double d2 = dx * dx + dy * dy + dz * dz;
            double pull = dt / (d2 * sqrt(d2));
            double pa = pull * a->mass, pb = pull * b->mass;
            a->u -= dx * pb, a->v -= dy * pb, a->w -= dz * pb;
            b->u += dx * pa, b->v += dy * pa, b->w += dz * pa;
        }
    for (int i = 0; i < N; i++) {
        Body *b = &bodies[i];
        b->x += dt * b->u, b->y += dt * b->v, b->z += dt * b->w;
    }
}

int main(void)
{
    Body bodies[N];
    for (int k = 0; k < N; k++) {        /* the first one is the sun */
        double r = k * k;
        bodies[k] = (Body){r, 0.1 * r, 0.01 * r, 0, k == 0 ? 0 : 6.0 / k, 0, k == 0 ? 40 : 0.001};
    }
    for (int k = 0; k < 400000; k++) step(bodies, 0.001);
    for (int k = 0; k < N; k++) printf("%.0f.0\n", round(1e6 * bodies[k].x));
}
