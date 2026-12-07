// expected result: 1
/* Test linking against a double defined in another file */
extern double d;

int main(void) {
    return d == 1e20;
}