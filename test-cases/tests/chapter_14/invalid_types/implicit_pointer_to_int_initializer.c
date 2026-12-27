// should fail: validate
/* A pointer cannot be implicitly converted to an integer in an initializer.
 * Unlike a null pointer constant, an integer variable cannot be implicitly
 * converted to a pointer either.
 */
int main(void) {
    int value = 0;
    int *ptr = &value;
    int result = ptr;
    return result;
}
