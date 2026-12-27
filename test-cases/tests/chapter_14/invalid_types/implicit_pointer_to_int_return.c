// should fail: validate
/* A pointer cannot be implicitly converted to int in a return statement. */
int return_pointer_as_int(void) {
    int value = 0;
    int *ptr = &value;
    return ptr;
}

int main(void) {
    return 0;
}
