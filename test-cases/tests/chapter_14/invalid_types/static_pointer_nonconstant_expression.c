// should fail: validate
/* A reference multiplied by a constant cannot be represented as a reference offset. */
int x;

long bad = (long)&x * 2;

int main(void) {
    return 0;
}
