/* Verify that implicit arithmetic conversions are wrapped around expressions
 * in every context that applies the assignment conversion rules.
 */

int take_int(int value) {
    return value;
}

int return_int_from_long(void) {
    /* long -> int conversion in a return statement */
    return 4294967297L; // truncated to 1
}

int main(void) {
    /* Local initializer. */
    int initialized = 4294967298L;
    if (initialized != 2) {
        return 1;
    }

    /* Plain assignment. */
    int assigned = 0;
    assigned = 4294967299L;
    if (assigned != 3) {
        return 2;
    }

    /* Return statement. */
    if (return_int_from_long() != 1) {
        return 3;
    }

    /* Function argument. */
    if (take_int(4294967300L) != 4) {
        return 4;
    }

    /* Binary operands are converted to their common type before the
     * operation, so this does not overflow a 32-bit int.
     */
    int int_max = 2147483647;
    long sum = int_max + 1L;
    if (sum != 2147483648L) {
        return 5;
    }

    /* Comparison operands use the same common-type conversion. */
    if (int_max >= 2147483648L) {
        return 6;
    }

    /* Both arms of a conditional are converted to the common type. */
    long chosen_true = 1 ? int_max : 0L;
    if (chosen_true != 2147483647L) {
        return 7;
    }

    long chosen_false = 0 ? int_max : 2147483648L;
    if (chosen_false != 2147483648L) {
        return 8;
    }

    /* Compound assignment computes in the common type and then converts
     * the result back to the left-hand side's type.
     */
    int compound = 10;
    compound += 4294967295U; // 10 + UINT_MAX == 9 modulo 2^32
    if (compound != 9) {
        return 9;
    }

    return 0;
}
