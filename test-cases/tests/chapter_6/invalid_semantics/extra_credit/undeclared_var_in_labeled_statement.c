// should fail: validate
// extra credit: goto
#ifdef SUPPRESS_WARNINGS
#pragma GCC diagnostic ignored "-Wunused-label"
#endif

int main(void) {
lbl:
    return a;
    return 0;
}