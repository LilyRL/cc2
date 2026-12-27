/* Constant references can have byte offsets added or subtracted from them. */
int x;

long x_addr = (long)&x;
int *x_plus_4 = (int *)((long)&x + 4);
int *x_minus_4 = (int *)((long)&x - 4);
int *x_plus_8 = (int *)(8 + (long)&x);
int *x_plus_4_minus_4 = (int *)(((long)&x + 4) - 4);

int main(void) {
    if ((long)x_plus_4 != x_addr + 4)
        return 1;
    if ((long)x_minus_4 != x_addr - 4)
        return 2;
    if ((long)x_plus_8 != x_addr + 8)
        return 3;
    if ((long)x_plus_4_minus_4 != x_addr)
        return 4;
    return 0;
}
