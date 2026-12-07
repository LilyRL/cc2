// expected result: 5
// extra credit: goto
int main(void) {
    if (0)
    label:
        return 5;
    goto label;
    return 0;
}