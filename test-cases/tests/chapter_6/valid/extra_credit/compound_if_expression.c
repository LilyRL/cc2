// expected result: 1
// extra credit: compound
int main(void) {
    int a = 0;
    if (a += 1)
        return a;
    return 10;
}