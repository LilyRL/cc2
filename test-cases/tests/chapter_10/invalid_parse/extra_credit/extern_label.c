// should fail: parse
// extra credit: goto
// The extern specifier cannot be applied to labels

int main(void) {
    extern a:
    return 1;
}