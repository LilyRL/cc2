/* Verify that expressions which already contain an explicit cast are still
 * wrapped correctly when the surrounding context requires an implicit cast.
 */

int take_int(int value) {
    return value;
}

int main(void) {
    /* Explicit long cast, followed by an implicit long -> int conversion
     * for the initializer.
     */
    int initialized = (long) 4294967297L;
    if (initialized != 1) {
        return 1;
    }

    /* Explicit int cast, followed by an implicit int -> long conversion in
     * a binary expression.
     */
    long sum = (int) 3.9 + 1L;
    if (sum != 4L) {
        return 2;
    }

    /* Explicit unsigned cast, followed by an implicit conversion for a
     * function argument.
     */
    if (take_int((unsigned int) 4294967295U) != -1) {
        return 3;
    }

    /* Explicit pointer cast producing a null pointer. */
    int *null_ptr = (int *) 0;
    if (null_ptr) {
        return 4;
    }

    /* Explicit pointer -> integer -> pointer round trip still behaves like
     * a regular pointer.
     */
    int value = 11;
    int *ptr = &value;
    unsigned long address = (unsigned long) ptr;
    int *round_tripped = (int *) address;
    if (round_tripped != ptr) {
        return 5;
    }
    if (*round_tripped != 11) {
        return 6;
    }

    return 0;
}
