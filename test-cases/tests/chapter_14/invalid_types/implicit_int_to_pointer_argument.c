// should fail: validate
/* Only a null pointer constant may be passed where a pointer is expected.
 * An arbitrary integer argument cannot be implicitly converted to a pointer.
 */
int read(int *ptr) {
    return *ptr;
}

int main(void) {
    return read(10);
}
