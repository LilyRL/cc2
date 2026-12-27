// should fail: validate
/* A static initializer cannot take the address of an automatic local variable. */
int main(void) {
    int local = 1;
    static int *p = &local;
    return p != 0;
}
