// expected result: 1
// extra credit: goto
int main(void) {
    goto label;
    return 0;
label:
    return 1;
}