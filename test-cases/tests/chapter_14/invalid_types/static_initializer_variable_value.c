// should fail: validate
/* The value of another variable is not a constant expression for a static initializer. */
int x = 10;
int y = x;

int main(void) {
    return y;
}
