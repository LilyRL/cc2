// should fail: validate
int *x = 0.0;
int main(void) {
  // only integers can be null pointer constants
  int *y = 0.0;
  return 0;
}
