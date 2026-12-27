/* Static pointers can be initialized with addresses of global and static objects,
 * including pointers to other static pointer objects and converted addresses.
 */
int x = 10;
int *px = &x;
int **ppx = &px;
long x_addr = (long)&x;
long *x_addr_ptr = (long *)&x;

static int y = 20;
int *py = &y;

int local_static_pointers(void) {
    static int z = 30;
    static int *pz = &z;
    static int **ppz = &pz;

    if (*pz != 30)
        return 1;
    *pz = 31;
    if (z != 31)
        return 2;
    if (**ppz != 31)
        return 3;
    return 0;
}

int main(void) {
    if (*px != 10)
        return 1;
    if (*ppx != px)
        return 2;
    if (**ppx != 10)
        return 3;
    if (ppx != &px)
        return 4;

    *px = 11;
    if (x != 11)
        return 5;
    if (**ppx != 11)
        return 6;

    if (*py != 20)
        return 7;
    *py = 21;
    if (y != 21)
        return 8;

    if (x_addr != (long)&x)
        return 9;
    if ((long)x_addr_ptr != (long)&x)
        return 10;

    if (local_static_pointers())
        return 11;

    return 0;
}
