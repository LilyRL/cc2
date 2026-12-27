// should fail: validate
/* A pointer and a non-null integer cannot be implicitly converted to a
 * common type for a conditional expression.
 */
int main(void) {
    int value = 0;
    int *ptr = &value;
    int *result = 1 ? ptr : 10;
    return result != ptr;
}
