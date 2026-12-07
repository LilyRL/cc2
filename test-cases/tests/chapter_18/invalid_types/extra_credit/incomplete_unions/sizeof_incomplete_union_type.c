// should fail: validate
// extra credit: union
// Can't apply sizeof to an incomplete union type

int main(void) {
    union u;
    return sizeof(union u);  // invalid - union u type is incomplete
}