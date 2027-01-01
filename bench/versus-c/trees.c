/* Make many binary trees, and count their nodes, while a large one stays alive. */
#include <stdio.h>
#include <stdlib.h>

typedef struct Tree { struct Tree *left, *right; } Tree;

static Tree *tree(int depth)
{
    Tree *t = malloc(sizeof *t);
    t->left = depth == 0 ? NULL : tree(depth - 1);
    t->right = depth == 0 ? NULL : tree(depth - 1);
    return t;
}

static long nodes(const Tree *t) { return t->left ? 1 + nodes(t->left) + nodes(t->right) : 1; }

static void drop(Tree *t)
{
    if (t->left) drop(t->left), drop(t->right);
    free(t);
}

int main(void)
{
    Tree *long_lived = tree(16);
    long sum = 0;
    for (int k = 0; k < 4000; k++) {
        Tree *t = tree(10);
        sum += nodes(t);
        drop(t);
    }
    printf("%ld\n%ld\n", sum, nodes(long_lived));
}
