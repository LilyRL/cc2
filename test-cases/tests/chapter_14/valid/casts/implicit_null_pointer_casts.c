/* Verify that null pointer constants are implicitly converted to the
 * appropriate pointer type in initializers, assignments, returns, function
 * arguments, comparisons, and conditional expressions.
 */

int *global_ptr = 0U;

int is_null(int *ptr) {
    return ptr == 0L;
}

int *return_null(void) {
    return 0;
}

int main(void) {
    /* Global initializer. */
    if (global_ptr) {
        return 1;
    }

    /* Local initializer. */
    int *initialized = 0L;
    if (initialized) {
        return 2;
    }

    /* Assignment. */
    int value = 7;
    int *assigned = &value;
    assigned = 0UL;
    if (assigned) {
        return 3;
    }

    /* Return statement. */
    if (return_null()) {
        return 4;
    }

    /* Function arguments. */
    if (!is_null(0)) {
        return 5;
    }
    if (is_null(&value)) {
        return 6;
    }

    /* Binary comparison. */
    int *ptr = &value;
    if (ptr == 0) {
        return 7;
    }
    if (0 == ptr) {
        return 8;
    }

    /* Conditional arms. */
    int *picked_null = 1 ? 0 : ptr;
    if (picked_null) {
        return 9;
    }

    int *picked_ptr = 0 ? 0 : ptr;
    if (picked_ptr != ptr) {
        return 10;
    }

    return 0;
}
